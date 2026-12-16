#!/usr/bin/env bash
# 60-porte.sh — la porte d'entrée de la VM (point 2) : le SEUL chemin pour interroger un agent.
#   Appelé par : sudo sage deployer <appli> (après le lancement) et sudo sage retirer <appli>.
#   À la main (sans risque, idempotent) : sudo bash /opt/sage/lib/60-porte.sh
#
# Une porte par VM (conteneur « sage-porte », nginx sans root), régénérée à chaque appel à partir des fiches :
#   - pour chaque agent de APPLIS dont la fiche déclare un flux entrant, elle accepte
#       https://<VM>:<PORTE_PORT>/<agent>/<chemin>
#     seulement avec la clé d'accès de cet agent (en-tête « Authorization: Bearer <clé> »),
#     seulement pour les actions déclarées (méthode + chemin), et transmet au bac à sable (CAGE_IP:ENTRANT_PORT) ;
#   - tout le reste : 401 (sans clé ou mauvaise clé), 403 (méthode non déclarée), 404 (chemin non déclaré) ;
#   - la clé d'accès n'est jamais transmise à l'agent.
# La porte rejoint le réseau de chaque agent interrogé avec l'adresse .5 ; le pare-feu (étape 40) n'y laisse
# passer que porte → bac à sable sur le port déclaré. Sans agent interrogé, la porte est arrêtée et retirée.
#
# Fichiers : /etc/sage/porte/tls (certificat ; auto-signé si absent : en prod, « sudo sage certificat » avec celui de l'établissement),
#            /etc/sage/porte/cles/<agent> (clé d'accès, générée si absente : « sudo sage acces <agent> »),
#            /etc/sage/porte/nginx.conf (généré, contient les clés), /var/lib/sage/porte/docker-compose.yml (généré).

source "$(dirname "$0")/commun.sh"
exiger_root
charger_config

titre "60 — Porte d'entrée (interroger les agents)"

PROJET="sage-porte"
COMPOSE_PORTE="$PORTE_GENERE/docker-compose.yml"
CONF="$PORTE_DIR/nginx.conf"
U="$(uid_hote_de "$PORTE_UID")"

# --- Les agents interrogés : « nom|réseau|ip du bac à sable|ip de la porte|port|actions|en-tête vers l'agent »
# (en-tête vers l'agent : le mot de passe propre de l'agent, « secrets » de sa fiche avec « porte: basic|bearer »)
AGENTS=()
for a in ${APPLIS:-}; do
  ligne="$( ( charger_appli "$a" >/dev/null && [ -n "$ENTRANT_PORT" ] && \
             echo "$APP_NOM|$(reseau_cage)|$CAGE_IP|$PORTE_IP|$ENTRANT_PORT|$ENTRANT_ACTIONS|$(entete_vers_agent)" ) || true )"
  [ -z "$ligne" ] || AGENTS+=("$ligne")
done

if [ "${#AGENTS[@]}" -eq 0 ]; then
  if docker ps -a --format '{{.Names}}' | grep -qx sage-porte; then
    [ -f "$COMPOSE_PORTE" ] && docker compose -p "$PROJET" -f "$COMPOSE_PORTE" down >/dev/null 2>&1 || docker rm -f sage-porte >/dev/null 2>&1 || true
    ok "aucun agent interrogé : porte d'entrée arrêtée et retirée"
  else
    info "aucun agent interrogé : pas de porte d'entrée"
  fi
  rm -f "$CONF" "$COMPOSE_PORTE"
  exit 0
fi

install -d -m 711 -o root -g root "$PORTE_DIR"
install -d -m 700 -o root -g root "$PORTE_DIR/cles"
[ -s "$PORTE_DIR/jeton-controle" ] || ( umask 077; openssl rand -hex 24 > "$PORTE_DIR/jeton-controle" )
chmod 600 "$PORTE_DIR/jeton-controle"
install -d -m 755 "$PORTE_GENERE"
# Page de démonstration (https://<VM>:<PORTE_PORT>/_sage/tester), VM de test seulement : statique, sans clé ni
# donnée ; copiée hors du kit pour survivre à une mise à jour du kit (/opt/sage remplacé) sans redémarrer la porte
install -d -m 755 "$PORTE_GENERE/page"
if [ "$MODE" = "test" ]; then install -m 644 "$RACINE/page/porte-tester.html" "$PORTE_GENERE/page/tester.html"
else rm -f "$PORTE_GENERE/page/tester.html"; fi

# --- Certificat (auto-signé si absent ; en prod, déposer cert.pem et cle.pem fournis par l'autorité de certification)
install -d -m 500 -o "$U" -g "$U" "$PORTE_DIR/tls"
if [ ! -s "$PORTE_DIR/tls/cert.pem" ] || [ ! -s "$PORTE_DIR/tls/cle.pem" ]; then
  openssl req -x509 -newkey rsa:3072 -nodes -days 825 -subj "/CN=$(hostname -f 2>/dev/null || hostname)" \
    -keyout "$PORTE_DIR/tls/cle.pem" -out "$PORTE_DIR/tls/cert.pem" >/dev/null 2>&1 || erreur "création du certificat de la porte impossible (openssl)" "sudo apt-get install -y openssl ; puis relancer"
  avert "certificat AUTO-SIGNÉ créé ($PORTE_DIR/tls) : en prod, le remplacer par celui de l'établissement (sudo sage certificat)"
fi
if [ "$MODE" = "prod" ] && [ "$(openssl x509 -in "$PORTE_DIR/tls/cert.pem" -noout -subject)" = "subject=$(openssl x509 -in "$PORTE_DIR/tls/cert.pem" -noout -issuer | sed 's/^issuer=//')" ]; then
  avert "mode prod avec un certificat AUTO-SIGNÉ : installer celui de l'établissement (sudo sage certificat <cert> <clé>)"
fi
chown "$U:$U" "$PORTE_DIR/tls" "$PORTE_DIR/tls/cert.pem" "$PORTE_DIR/tls/cle.pem"
chmod 500 "$PORTE_DIR/tls"; chmod 400 "$PORTE_DIR/tls/cert.pem" "$PORTE_DIR/tls/cle.pem"

# chemin_regex </chemin> : un chemin d'action → expression nginx (* = un segment, ** = plusieurs)
chemin_regex() { printf '%s' "$1" | sed -e 's/[.]/\\./g' -e 's/\*\*/\x01/g' -e 's/\*/[^\/]*/g' -e 's/\x01/.*/g'; }

# --- Configuration nginx (générée ; contient les clés : lisible seulement par la porte)
TMP_CONF="$(mktemp)"
{
  cat <<'EOF'
# GÉNÉRÉ par lib/60-porte.sh — NE PAS MODIFIER À LA MAIN (régénéré à chaque déploiement d'agent)
worker_processes 1;
pid /tmp/nginx.pid;
error_log /dev/stderr warn;
events { worker_connections 512; }
http {
  client_body_temp_path /tmp/corps; proxy_temp_path /tmp/proxy;
  fastcgi_temp_path /tmp/fcgi; uwsgi_temp_path /tmp/uwsgi; scgi_temp_path /tmp/scgi;
  server_tokens off;
  client_max_body_size 10m;
  map_hash_bucket_size 128;   # les clés d'accès sont longues
  # Journal : qui, quoi, résultat (jamais l'en-tête Authorization). Dernier champ : « controle » si l'appel porte le
  # jeton du contrôle du kit (lib/80-controle.sh), « - » sinon. Le jeton n'est jamais écrit dans le journal.
  log_format sage '$time_iso8601 $remote_addr agent=$sage_agent "$request_method $uri" $status $request_time $sage_qui';
  access_log /dev/stdout sage;
EOF
  # Jeton du contrôle : distingue ses appels de ceux d'un vrai appelant, qui arrivent de la même adresse quand ils
  # passent par la VM (tunnel SSH vers 127.0.0.1). Root seulement, jamais transmis à l'agent.
  printf '  map $http_x_sage_controle $sage_qui { default "-"; "%s" "controle"; }\n' "$(tr -cd '0-9a-zA-Z' < "$PORTE_DIR/jeton-controle")"
  for l in "${AGENTS[@]}"; do
    IFS='|' read -r nom _ _ _ _ _ _ <<< "$l"
    f="$PORTE_DIR/cles/$nom"
    if [ ! -s "$f" ]; then
      ( umask 077; openssl rand -hex 24 > "$f" )
      avert "clé d'accès créée pour $nom : la lire avec « sudo sage acces $nom » et la transmettre à l'appelant" >&2
    fi
    chmod 600 "$f"
    var="${nom//-/_}"
    printf '  map $http_authorization $cle_%s { default 0; "Bearer %s" 1; }\n' "$var" "$(tr -cd '0-9a-zA-Z' < "$f")"
  done
  cat <<'EOF'
  server {
    listen 8443 ssl;
    ssl_certificate /etc/sage-porte/cert.pem;
    ssl_certificate_key /etc/sage-porte/cle.pem;
    ssl_protocols TLSv1.2 TLSv1.3;
    set $sage_agent "-";
EOF
  for l in "${AGENTS[@]}"; do
    IFS='|' read -r nom _ ip _ port actions entete <<< "$l"
    var="${nom//-/_}"
    echo "    # --- $nom → $ip:$port"
    declare -A METH=(); ORDRE=()
    if [ -n "$actions" ]; then
      IFS=';' read -r -a ACTS <<< "$actions"
      for x in "${ACTS[@]}"; do
        m="${x%% *}"; c="${x#* }"
        [ -n "${METH[$c]:-}" ] || ORDRE+=("$c")
        METH[$c]="${METH[$c]:-} $m"
      done
    else
      ORDRE=("/**"); METH["/**"]=" GET POST PUT PATCH DELETE"
    fi
    for c in "${ORDRE[@]}"; do
      cat <<EOF
    location ~ ^/$nom($(chemin_regex "$c"))\$ {
      set \$sage_agent $nom;
      if (\$cle_$var = 0) { return 401; }
      limit_except${METH[$c]} { deny all; }
      proxy_set_header Authorization "$entete";   # clé SAGE retirée ; mot de passe propre de l'agent ajouté s'il en a un
      proxy_set_header X-Forwarded-For \$remote_addr;
      proxy_set_header X-Sage-Controle "";   # jeton du contrôle : jamais transmis à l'agent
      proxy_http_version 1.1;
      proxy_buffering off;              # réponses transmises au fil de l'eau (un LLM écrit petit à petit)
      proxy_read_timeout 300s;          # un agent d'IA peut mettre plusieurs minutes à répondre
      proxy_send_timeout 300s;
      rewrite ^/$nom(/.*)\$ \$1 break;
      proxy_pass http://$ip:$port;
      add_header X-SAGE-Amont \$upstream_status always;  # présent seulement si l'agent a répondu (contrôle)
    }
EOF
    done
    unset METH
  done
  # --- Page de démonstration : VM de test seulement (en prod, /_sage/tester répond 404 comme toute adresse inconnue)
  if [ "$MODE" = "test" ]; then
    cat <<'EOF'
    # Statique, ne contient ni clé ni donnée ; ses appels repassent par les contrôles ci-dessus
    location = /_sage/tester {
      set $sage_agent "_tester";
      limit_except GET { deny all; }
      default_type "text/html";
      charset utf-8;
      add_header Content-Security-Policy "default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; connect-src 'self'; form-action 'none'; base-uri 'none'; frame-ancestors 'none'" always;
      add_header X-Content-Type-Options nosniff always;
      add_header Referrer-Policy no-referrer always;
      add_header Cache-Control no-store always;
      alias /etc/sage-porte-page/tester.html;
    }
EOF
  fi
  cat <<'EOF'
    location / { return 404; }
  }
}
EOF
} > "$TMP_CONF"

# --- Compose de la porte (généré) : rejoint le réseau de chaque agent interrogé avec l'adresse .5
{
  echo "# GÉNÉRÉ par lib/60-porte.sh — NE PAS MODIFIER À LA MAIN"
  echo "services:"
  echo "  porte:"
  echo "    image: $PORTE_IMAGE"
  echo "    container_name: sage-porte"
  echo "    restart: unless-stopped"
  echo "    read_only: true"
  echo "    tmpfs: [\"/tmp:size=32m\"]"
  echo "    cap_drop: [ALL]"
  echo "    security_opt: [\"no-new-privileges:true\"]"
  echo "    pids_limit: 128"
  echo "    mem_limit: ${PORTE_MO}m"
  echo "    ports: [\"$PORTE_PORT:8443\"]"
  echo "    volumes:"
  echo "      - $CONF:/etc/nginx/nginx.conf:ro"
  echo "      - $PORTE_DIR/tls:/etc/sage-porte:ro"
  echo "      - $PORTE_GENERE/page:/etc/sage-porte-page:ro"
  echo "    networks:"
  for l in "${AGENTS[@]}"; do
    IFS='|' read -r _ reseau _ ipp _ _ _ <<< "$l"
    echo "      $reseau: { ipv4_address: $ipp }"
  done
  echo "networks:"
  for l in "${AGENTS[@]}"; do
    IFS='|' read -r _ reseau _ _ _ _ _ <<< "$l"
    echo "  $reseau: { external: true }"
  done
} > "$COMPOSE_PORTE.nouveau"

# --- Vérifier la configuration avec nginx lui-même avant de la mettre en place
install -m 400 -o "$U" -g "$U" "$TMP_CONF" "$CONF.essai"; rm -f "$TMP_CONF"
if ! SORTIE="$(docker run --rm --read-only --tmpfs /tmp -v "$CONF.essai:/etc/nginx/nginx.conf:ro" \
                 -v "$PORTE_DIR/tls:/etc/sage-porte:ro" "$PORTE_IMAGE" nginx -t 2>&1)"; then
  rm -f "$CONF.essai" "$COMPOSE_PORTE.nouveau"
  echo "$SORTIE" | tail -n 5
  erreur "configuration de la porte refusée par nginx : rien n'a été changé, la porte actuelle continue de tourner" "si une fiche vient d'être changée (actions du flux entrant), revenir à la précédente et relancer" "$CORR_SYSTEME"
fi
# Rien n'a changé et la porte tourne : on ne la redémarre pas (pas de coupure pour les agents interrogés)
branchee() {   # la porte tourne et est bien branchée sur le réseau de chaque agent interrogé
  [ "$(docker inspect -f '{{.State.Running}}' sage-porte 2>/dev/null)" = "true" ] || return 1
  local res l r; res="$(docker inspect -f '{{json .NetworkSettings.Networks}}' sage-porte 2>/dev/null)"
  for l in "${AGENTS[@]}"; do IFS='|' read -r _ r _ _ _ _ _ <<< "$l"; grep -qF "\"$r\"" <<<"$res" || return 1; done
}
# Hors réseaux, le conteneur de la porte est-il le même ? (image, port, volumes… : sinon il faut le recréer)
sans_reseaux() { sed '/^    networks:/,$d' "$1" 2>/dev/null; }
tourne() { [ "$(docker inspect -f '{{.State.Running}}' sage-porte 2>/dev/null)" = "true" ]; }
recreer() {
  mv -f "$CONF.essai" "$CONF"
  mv -f "$COMPOSE_PORTE.nouveau" "$COMPOSE_PORTE"
  docker compose -p "$PROJET" -f "$COMPOSE_PORTE" up -d --force-recreate --remove-orphans >/dev/null 2>&1 \
    || { docker compose -p "$PROJET" -f "$COMPOSE_PORTE" up -d --force-recreate --remove-orphans; erreur "la porte d'entrée ne démarre pas" "voir sa cause : docker logs --tail 20 sage-porte" "$CORR_SYSTEME"; }
  sleep 2
}
if cmp -s "$CONF.essai" "$CONF" && cmp -s "$COMPOSE_PORTE.nouveau" "$COMPOSE_PORTE" && branchee; then
  rm -f "$CONF.essai" "$COMPOSE_PORTE.nouveau"
  ok "porte d'entrée inchangée : pas redémarrée"
elif tourne && [ -f "$CONF" ] && [ "$(sans_reseaux "$COMPOSE_PORTE.nouveau")" = "$(sans_reseaux "$COMPOSE_PORTE")" ]; then
  # Rechargement sans coupure : les réseaux des agents sont branchés ou débranchés à chaud, la nouvelle
  # configuration est écrite à la place de l'ancienne (même fichier : il est monté dans la porte) et nginx la
  # relit. Les appels en cours se terminent normalement ; les autres agents ne voient rien.
  res="$(docker inspect -f '{{range $k, $v := .NetworkSettings.Networks}}{{$k}} {{end}}' sage-porte 2>/dev/null)"
  voulus=" "
  for l in "${AGENTS[@]}"; do
    IFS='|' read -r _ r _ ipp _ _ _ <<< "$l"; voulus+="$r "
    [[ " $res " == *" $r "* ]] || docker network connect --ip "$ipp" "$r" sage-porte \
      || erreur "la porte d'entrée n'a pas pu rejoindre le réseau $r" "relancer : sudo bash $RACINE/lib/60-porte.sh" "$CORR_SYSTEME"
  done
  for r in $res; do
    [[ "$r" == sage-*_reseau-cage && "$voulus" != *" $r "* ]] && docker network disconnect -f "$r" sage-porte >/dev/null 2>&1 || true
  done
  cat "$CONF.essai" > "$CONF"; rm -f "$CONF.essai"
  mv -f "$COMPOSE_PORTE.nouveau" "$COMPOSE_PORTE"
  if docker exec sage-porte nginx -s reload >/dev/null 2>&1; then
    sleep 1
    ok "porte d'entrée rechargée sans coupure (les autres agents interrogés n'ont rien vu)"
  else
    avert "rechargement de la porte impossible : elle est redémarrée (coupure de quelques secondes)"
    cp -p "$CONF" "$CONF.essai"; cp -p "$COMPOSE_PORTE" "$COMPOSE_PORTE.nouveau"; recreer
  fi
else
  recreer
fi
[ "$(docker inspect -f '{{.State.Running}}' sage-porte 2>/dev/null)" = "true" ] \
  || { docker logs --tail 20 sage-porte 2>&1; erreur "la porte d'entrée ne tourne pas (ses dernières lignes sont juste au-dessus)" "$CORR_SYSTEME"; }
autres=0
for l in "${AGENTS[@]}"; do
  IFS='|' read -r nom _ ip _ port actions entete <<< "$l"
  if [ -n "${SAGE_SEUL:-}" ] && [ "$nom" != "$SAGE_SEUL" ]; then autres=$((autres + 1)); continue; fi
  ajout=""; [ -z "$entete" ] || ajout=" ; mot de passe propre de l'agent ajouté par la porte"
  ok "porte : https://<VM>:$PORTE_PORT/$nom/… → $ip:$port (${actions:-tous les chemins})$ajout"
done
[ "$autres" -eq 0 ] || info "$autres autre(s) agent(s) interrogé(s) par la porte, inchangé(s)"
ok "porte d'entrée en service (conteneur sage-porte, port $PORTE_PORT de la VM)"
