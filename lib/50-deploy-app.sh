#!/usr/bin/env bash
# 50-deploy-app.sh — déploie (ou met à jour) une appli dans son bac à sable. Aucune question posée.
#   Appelé par : sudo sage deployer <appli> | tout
# Mise à jour d'une appli = changer APP_IMAGE / APP_IMAGE_BASE dans /etc/sage/apps/<appli>.env,
# puis relancer « sudo sage deployer <appli> ».

source "$(dirname "$0")/commun.sh"
exiger_root
charger_config
charger_appli "${1:-}"

titre "50 — Déploiement : $APP_NOM (mode $MODE)"

verifier_capacite deploiement   # avant de toucher à quoi que ce soit : l'agent doit tenir dans la VM
preparer_dossiers
preparer_secrets_agent
rendre_profil
ok "profil nono à jour : $GENERE/nono-profile.json"
[ ! -f "$GENERE/compose-agent.yml" ] || ok "fichiers de configuration et dossier de travail de l'agent : $GENERE/compose-agent.yml"

# --- Les clés d'API, une par flux (jamais affichées, jamais dans le kit). Vraie clé : sudo sage cle <appli> [<flux>]
U="$(uid_hote)"
for ((i = 1; i <= FLUX_NB; i++)); do
  F="$(cle_fichier "$i")"; N="$(cle_nom "$i")"
  if [ ! -s "$F" ]; then
    if [ "$MODE" = "test" ]; then
      printf '%s' "$CLE_DEMO" > "$F"
      avert "flux $N : pas de clé, clé de DÉMO générée (mode test). Vraie clé : sudo sage cle $APP_NOM $N"
    else
      erreur "flux $N : clé absente (mode prod) : la déposer avec « sudo sage cle $APP_NOM $N »"
    fi
  fi
  if cle_demo "$F"; then
    [ "$MODE" = "test" ] || erreur "flux $N : clé de démo refusée en mode prod : « sudo sage cle $APP_NOM $N »"
    avert "flux $N : clé de démo, l'appel réel sera refusé par le serveur (signalé en INFO), le reste est valable"
  fi
  chown "$U:$U" "$F"
  chmod 400 "$F"
  ok "flux $N : clé présente ($(wc -c < "$F") caractères) : $F, propriétaire uid $U sur la VM (= uid $APP_UID dans le bac à sable), droits 400"
done

# --- Image (sortie détaillée de la construction dans un fichier journal)
DETAIL="$(journal_detail 50)"
info "construction de l'image (détail : $DETAIL)…"
compose --profile controle build cage controle >"$DETAIL" 2>&1 || { tail -n 20 "$DETAIL"; erreur "construction de l'image échouée (20 dernières lignes ci-dessus, tout dans $DETAIL)" "si l'image de l'agent est en cause : vérifier qu'elle est chargée (docker image ls), sinon sudo sage ajouter … --image ~/<fichier>.tar" "$CORR_SYSTEME"; }
ok "images prêtes : $APP_IMAGE (l'appli) et $IMAGE_CONTROLE (le jumeau de contrôle)"

# --- Réseau : s'il existe déjà mais qu'il a été créé pour l'autre cas (agent interrogé ou non : fermeture entre
# conteneurs, adresses fixes), compose refuserait de le réutiliser. On le recrée (le bac à sable redémarre).
RESEAU="$(reseau_cage)"
if docker network inspect "$RESEAU" >/dev/null 2>&1; then
  ICC="$(docker network inspect -f '{{index .Options "com.docker.network.bridge.enable_icc"}}' "$RESEAU" 2>/dev/null || true)"
  [ "$ICC" != "<no value>" ] || ICC=""   # réglage absent : Docker peut l'afficher ainsi
  ATTENDU=""; [ -z "$ENTRANT_PORT" ] || ATTENDU="false"
  PLAGE="$(docker network inspect -f '{{range .IPAM.Config}}{{.IPRange}}{{end}}' "$RESEAU" 2>/dev/null || true)"
  if [ "${ICC:-}" != "$ATTENDU" ] || [ "${PLAGE:-}" != "${CAGE_IP_RANGE:-}" ]; then
    info "réseau $RESEAU à recréer (l'agent devient ou cesse d'être interrogé) : le bac à sable redémarre"
    docker network disconnect -f "$RESEAU" sage-porte >/dev/null 2>&1 || true
    compose --profile controle down --remove-orphans >/dev/null 2>&1 || true
    docker network rm "$RESEAU" >/dev/null 2>&1 || true
  fi
fi

# --- Lancement
if [ "$RESTART_POLICY" = "no" ]; then
  info "rien à faire tourner en permanence (RESTART_POLICY=no) : pas de service permanent."
else
  verifier_capacite lancement "$(en_mo "$MEM_LIMIT")" "sage-${APP_NOM}-" "le démarrage de $APP_NOM"  # ce qui tourne déjà + l'agent (sans son ancien conteneur)
  REPERE="$(mktemp)"
  # --force-recreate : le profil nono, les variables, les secrets et les fichiers de configuration sont des fichiers
  # montés. Quand la fiche change, leur contenu change mais pas la définition du conteneur : sans recréation,
  # Docker garderait l'agent en marche avec ses anciens réglages.
  # Journal de nono (sorties autorisées ou refusées, une ligne chacune) : gardé sous 10 Mo, l'ancien en .1
  NONO_LOG="$AUDIT/agent-nono.log"
  if [ "$(stat -c %s "$NONO_LOG" 2>/dev/null || echo 0)" -gt 10485760 ]; then mv -f "$NONO_LOG" "$NONO_LOG.1"; fi
  { compose up -d --force-recreate cage 2>&1 || true; } | tr -d '\r' | { grep -vE '^[[:space:]]*Container [^ ]+ +(Recreat|Creat|Start|Stopp|Running|Waiting|Healthy)' || true; }
  sleep 5
  ETAT="$(compose ps --format '{{.State}}' cage 2>/dev/null || true)"
  # Un agent qui plante tout de suite est relancé par Docker : « running » par moments, mais déjà redémarré
  REDEMARRAGES="$(docker inspect -f '{{.RestartCount}}' "$(compose ps -q cage 2>/dev/null | head -n1)" 2>/dev/null || echo 0)"
  if [ "$ETAT" = "running" ] && [ "${REDEMARRAGES:-0}" -eq 0 ]; then
    ok "service $APP_NOM démarré"
  else
    [ "${REDEMARRAGES:-0}" -eq 0 ] || ETAT="redémarré $REDEMARRAGES fois en 5 s : il plante au démarrage"
    SORTIE="$(mktemp)"
    { compose logs --tail 40 cage 2>&1; avertissements_nono 10; } | traduire_nono | tee "$SORTIE"
    diagnostic_echec "$SORTIE" "$REPERE"; rm -f "$SORTIE" "$REPERE"
    erreur "$APP_NOM ne tourne pas (état : ${ETAT:-inconnu}) : la cause probable est juste au-dessus" "appliquer la correction indiquée, ou lire la suite : sudo sage journaux $APP_NOM"
  fi
  rm -f "$REPERE"
fi

# --- Porte d'entrée : agent interrogé (flux entrant), ou porte à mettre à jour si cet agent ne l'est plus
if [ -n "$ENTRANT_PORT" ] || grep -qF "$(reseau_cage):" "$PORTE_GENERE/docker-compose.yml" 2>/dev/null; then
  bash "$RACINE/lib/60-porte.sh"
fi
