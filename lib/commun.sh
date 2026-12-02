#!/usr/bin/env bash
# commun.sh — fonctions et emplacements communs à toutes les étapes (chargé par "source").
#
# LA RÈGLE DU KIT :
#   /opt/has/        le kit      → on n'y touche JAMAIS (remplacé en bloc à chaque mise à jour)
#   /etc/has/        les réglages → c'est LÀ, et seulement là, qu'on modifie
#   /var/lib/has/    les données des applis + les fichiers générés (jamais à la main)
#   /var/log/has/    les journaux (audit nono, déploiements, rapports)

set -euo pipefail

# --- Emplacements (un seul endroit dans tout le kit)
RACINE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"   # le kit : /opt/has
# shellcheck disable=SC2034  # utilisées par les étapes et la commande has
RACINE_ATTENDUE="/opt/has"
ETC_DIR="/etc/has"
CONFIG="${HAS_CONFIG:-$ETC_DIR/has.conf}"   # LE fichier de réglages de la VM (HAS_CONFIG : usage interne de « has verifier » avant installation)
APPS_DIR="$ETC_DIR/apps"                # une description par appli : <appli>.env
SECRETS_DIR="$ETC_DIR/secrets"          # les clés : <appli>/<nom du flux> (une par flux)
VARLIB_DIR="/var/lib/has"           # <appli>/data (données), <appli>/genere (profil nono…)
VARLOG_DIR="/var/log/has"           # deploiements/, <appli>/audit, <appli>/rapports
CLE_DEMO="cle-de-demo-non-valide"
IMAGE_CONTROLE="has/controle:1"   # l'agent infiltré : une image pour toutes les applis (cage/controle/)
export IMAGE_CONTROLE
# La porte d'entrée (point 2) : UNE par VM, seul chemin pour interroger un agent (flux entrant de sa fiche).
# shellcheck disable=SC2034  # utilisées par 60-porte.sh et la commande has
PORTE_DIR="$ETC_DIR/porte"          # certificat, clés d'accès (une par agent interrogé) : jamais dans les cages
# shellcheck disable=SC2034
PORTE_GENERE="$VARLIB_DIR/porte"    # docker-compose de la porte, généré (jamais à la main) ; nginx.conf est dans PORTE_DIR (il contient les clés)
# shellcheck disable=SC2034
PORTE_UID=101                       # utilisateur de l'image nginx « unprivileged » (jamais root)

# --- Affichage (couleurs seulement dans un terminal, jamais dans les fichiers journaux)
if [ -t 1 ]; then C_VERT=$'\e[32m'; C_ROUGE=$'\e[31m'; C_JAUNE=$'\e[33m'; C_GRAS=$'\e[1m'; C_NORMAL=$'\e[0m'
else C_VERT=""; C_ROUGE=""; C_JAUNE=""; C_GRAS=""; C_NORMAL=""; fi

titre()  { echo; echo "${C_GRAS}=== $* ===${C_NORMAL}"; }
ok()     { echo "  ${C_VERT}[ OK  ]${C_NORMAL} $*"; }
ko()     { echo "  ${C_ROUGE}[ KO  ]${C_NORMAL} $*"; }
avert()  { echo "  ${C_JAUNE}[AVERT]${C_NORMAL} $*"; }
info()   { echo "  [INFO ] $*"; }
erreur() { echo "${C_ROUGE}ERREUR : $*${C_NORMAL}" >&2; exit 1; }

exiger_root() {
  [ "$(id -u)" -eq 0 ] || erreur "lancer avec sudo"
}

# charger_config : lit /etc/has/has.conf et exporte tout (docker compose lit ces variables)
charger_config() {
  [ -f "$CONFIG" ] || erreur "réglages introuvables : $CONFIG (lancer d'abord : sudo has installer test|prod)"
  set -a
  # shellcheck disable=SC1090
  source "$CONFIG"
  # Porte d'entrée : réglables dans has.conf (absents des has.conf d'avant le 02/12 → valeurs par défaut)
  PORTE_IMAGE="${PORTE_IMAGE:-nginxinc/nginx-unprivileged:1.30.6-alpine@sha256:f5116ed4606f3eb015dd4a8e28cb9b351476dc0ad4bc6e9f93b19cec130cdf03}"
  PORTE_PORT="${PORTE_PORT:-8443}"
  set +a
  [[ "$PORTE_PORT" =~ ^[0-9]+$ ]] || erreur "$CONFIG : PORTE_PORT doit être un numéro de port (vaut '$PORTE_PORT')"
  case "${MODE:-}" in test|prod) ;; *) erreur "MODE doit valoir test ou prod dans $CONFIG (trouvé : '${MODE:-}')" ;; esac
}

# charger_appli <nom> : lit /etc/has/apps/<nom>.env et calcule ses emplacements.
# Si la description n'existe pas encore mais qu'un modèle du même nom est fourni dans le kit
# (ex. agent-test), le modèle est copié une fois : ensuite, c'est la copie de /etc qui fait foi.
charger_appli() {
  local nom="${1:-}"
  [ -n "$nom" ] || erreur "aucune appli indiquée"
  [[ "$nom" =~ ^[a-z0-9][a-z0-9-]*$ ]] || erreur "nom d'appli invalide : '$nom' (minuscules, chiffres, tirets)"
  APP_ENV="$APPS_DIR/$nom.env"
  if [ ! -f "$APP_ENV" ]; then
    if [ -f "$RACINE/modeles/apps/$nom.env" ]; then
      install -d -m 755 "$APPS_DIR"
      install -m 644 "$RACINE/modeles/apps/$nom.env" "$APP_ENV"
      info "description de l'appli créée depuis le modèle du kit : $APP_ENV"
    else
      erreur "appli inconnue : $APP_ENV introuvable"
    fi
  fi
  # Réglages facultatifs : effacer ceux d'un autre agent hérités de l'appelant (ex. la porte d'entrée, lancée
  # pendant le déploiement d'un agent, relit ensuite tous les autres) — sinon ils s'appliqueraient à tort.
  local _v
  for _v in ENTRANT_NOM ENTRANT_PORT ENTRANT_ACTIONS LECTURE LLM_ACTIONS TMP_LIMIT FLUX_NB; do unset "$_v"; done
  for _v in $(compgen -v FLUX_); do unset "$_v"; done
  set -a
  # shellcheck disable=SC1090
  source "$APP_ENV"
  set +a
  [ "${APP_NOM:-}" = "$nom" ] || erreur "$APP_ENV : APP_NOM vaut '${APP_NOM:-}', attendu '$nom'"

  # Aucun réglage obligatoire ne doit être vide (sinon docker compose le remplacerait par du vide sans rien dire)
  local v manquants=()
  for v in APP_IMAGE APP_IMAGE_BASE APP_COMMANDE APP_UID LLM_HOST LLM_UPSTREAM NONO_CREDENTIAL \
           NONO_CREDENTIAL_ENV CAGE_SUBNET MEM_LIMIT CPU_LIMIT PIDS_LIMIT RESTART_POLICY; do
    [ -n "${!v:-}" ] || manquants+=("$v")
  done
  [ "${#manquants[@]}" -eq 0 ] || erreur "$APP_ENV : réglage(s) à remplir : ${manquants[*]}"
  # Taille de /tmp (en mémoire) : facultatif, 256m par défaut (les descriptions d'avant le 25/11 ne l'ont pas)
  TMP_LIMIT="${TMP_LIMIT:-256m}"
  [[ "$TMP_LIMIT" =~ ^[0-9]+[mg]$ ]] || erreur "$APP_ENV : TMP_LIMIT doit ressembler à 256m ou 1g (vaut '$TMP_LIMIT')"
  export TMP_LIMIT
  # Actions permises vers le LLM (étape 2a) : facultatif ; « MÉTHODE /chemin;MÉTHODE /chemin »
  LLM_ACTIONS="${LLM_ACTIONS:-}"
  if [ -n "$LLM_ACTIONS" ]; then
    local a
    IFS=';' read -r -a _actions <<< "$LLM_ACTIONS"
    for a in "${_actions[@]}"; do
      [[ "$a" =~ ^(GET|POST|PUT|PATCH|DELETE)\ /[A-Za-z0-9._~*/-]*$ ]] || erreur "$APP_ENV : action invalide dans LLM_ACTIONS : '$a'"
    done
  fi
  export LLM_ACTIONS
  # Tous les flux HTTPS avec clé (étape 2b) : FLUX_NB, puis FLUX_<i>_NOM / _HOTE / _VARIABLE / _ACTIONS.
  # Une description d'avant le 01/12 n'en a pas : son unique flux est repris de LLM_* / NONO_CREDENTIAL*.
  if [ -z "${FLUX_NB:-}" ]; then
    # shellcheck disable=SC2034  # lues par indirection (${!v})
    FLUX_NB=1 FLUX_1_NOM="$NONO_CREDENTIAL" FLUX_1_HOTE="$LLM_HOST" FLUX_1_VARIABLE="$NONO_CREDENTIAL_ENV" FLUX_1_ACTIONS="$LLM_ACTIONS"
  fi
  [[ "$FLUX_NB" =~ ^[1-8]$ ]] || erreur "$APP_ENV : FLUX_NB doit valoir 1 à 8 (vaut '$FLUX_NB')"
  local _i _n _h _v _acts _a
  for ((_i = 1; _i <= FLUX_NB; _i++)); do
    _n="FLUX_${_i}_NOM"; _h="FLUX_${_i}_HOTE"; _v="FLUX_${_i}_VARIABLE"; _acts="FLUX_${_i}_ACTIONS"
    [[ "${!_n:-}" =~ ^[a-z][a-z0-9_]*$ ]] || erreur "$APP_ENV : $_n invalide ('${!_n:-}')"
    [[ "${!_h:-}" =~ ^[a-z0-9][a-z0-9.-]*$ ]] || erreur "$APP_ENV : $_h invalide ('${!_h:-}')"
    [[ "${!_v:-}" =~ ^[A-Z][A-Z0-9_]*$ ]] || erreur "$APP_ENV : $_v invalide ('${!_v:-}')"
    if [ -n "${!_acts:-}" ]; then
      IFS=';' read -r -a _actions <<< "${!_acts}"
      for _a in "${_actions[@]}"; do
        [[ "$_a" =~ ^(GET|POST|PUT|PATCH|DELETE)\ /[A-Za-z0-9._~*/-]*$ ]] || erreur "$APP_ENV : action invalide dans $_acts : '$_a'"
      done
    fi
  done
  [ "$FLUX_1_NOM" = "$NONO_CREDENTIAL" ] && [ "$FLUX_1_HOTE" = "$LLM_HOST" ] \
    || erreur "$APP_ENV : le flux 1 doit être le flux principal (NONO_CREDENTIAL, LLM_HOST) : relancer sudo has generer $nom"
  # Fichiers en lecture en plus (facultatif, « lecture » de la fiche) : chemins absolus simples, séparés par ;
  LECTURE="${LECTURE:-}"
  if [ -n "$LECTURE" ]; then
    local _l _lectures
    IFS=';' read -r -a _lectures <<< "$LECTURE"
    for _l in "${_lectures[@]}"; do
      [[ "$_l" =~ ^/[A-Za-z0-9._+@/-]+$ && "$_l" != *..* ]] || erreur "$APP_ENV : chemin invalide dans LECTURE : '$_l'"
    done
  fi
  export LECTURE
  # Flux entrant (point 2, facultatif) : port d'écoute de l'agent, joint seulement par la porte d'entrée.
  # La cage a alors une adresse fixe (.10 de son réseau) et la porte la sienne (.5) ; les autres conteneurs
  # du réseau (le jumeau) prennent leur adresse dans la moitié haute (.128 à .254).
  ENTRANT_NOM="${ENTRANT_NOM:-}" ENTRANT_PORT="${ENTRANT_PORT:-}" ENTRANT_ACTIONS="${ENTRANT_ACTIONS:-}"
  CAGE_IP="" PORTE_IP="" CAGE_IP_RANGE=""
  if [ -n "$ENTRANT_PORT" ]; then
    [[ "$ENTRANT_NOM" =~ ^[a-z][a-z0-9_]*$ ]] || erreur "$APP_ENV : ENTRANT_NOM invalide ('$ENTRANT_NOM')"
    [[ "$ENTRANT_PORT" =~ ^[0-9]+$ ]] && [ "$ENTRANT_PORT" -ge 1024 ] && [ "$ENTRANT_PORT" -le 65535 ] \
      || erreur "$APP_ENV : ENTRANT_PORT doit être un port entre 1024 et 65535 (vaut '$ENTRANT_PORT')"
    [ "$RESTART_POLICY" != "no" ] || erreur "$APP_ENV : un agent interrogé doit être permanent (permanent: oui dans la fiche)"
    if [ -n "$ENTRANT_ACTIONS" ]; then
      IFS=';' read -r -a _actions <<< "$ENTRANT_ACTIONS"
      for _a in "${_actions[@]}"; do
        [[ "$_a" =~ ^(GET|POST|PUT|PATCH|DELETE)\ /[A-Za-z0-9._~*/-]*$ ]] || erreur "$APP_ENV : action invalide dans ENTRANT_ACTIONS : '$_a'"
      done
    fi
    [[ "$CAGE_SUBNET" =~ ^([0-9]+\.[0-9]+\.[0-9]+)\.0/24$ ]] || erreur "$APP_ENV : un agent interrogé exige un réseau en /24 (vaut '$CAGE_SUBNET')"
    CAGE_IP="${BASH_REMATCH[1]}.10" PORTE_IP="${BASH_REMATCH[1]}.5" CAGE_IP_RANGE="${BASH_REMATCH[1]}.128/25"
  fi
  export ENTRANT_NOM ENTRANT_PORT ENTRANT_ACTIONS CAGE_IP PORTE_IP CAGE_IP_RANGE

  # Emplacements de l'appli (exportés : docker compose les utilise)
  DONNEES="$VARLIB_DIR/$nom/data"
  DONNEES_CONTROLE="$VARLIB_DIR/$nom/controle"   # dossier du jumeau (agent infiltré), séparé des données
  GENERE="$VARLIB_DIR/$nom/genere"
  AUDIT="$VARLOG_DIR/$nom/audit"
  RAPPORTS="$VARLOG_DIR/$nom/rapports"
  CLES_DIR="$SECRETS_DIR/$nom"                 # une clé par flux, monté en lecture seule dans la cage (/run/secrets/has)
  CLE_FICHIER="$CLES_DIR/$FLUX_1_NOM"          # la clé du flux principal
  export APP_ENV DONNEES DONNEES_CONTROLE GENERE AUDIT RAPPORTS CLES_DIR CLE_FICHIER
  # Clé d'avant le 01/12 (un seul fichier llm_api_key) : renommée au nom du flux principal, une fois
  if [ "$(id -u)" -eq 0 ] && [ -f "$CLES_DIR/llm_api_key" ] && [ ! -e "$CLE_FICHIER" ]; then
    mv "$CLES_DIR/llm_api_key" "$CLE_FICHIER"
    info "clé renommée : $CLES_DIR/llm_api_key → $CLE_FICHIER (une clé par flux)"
  fi
}

# cle_fichier <i> : fichier de la clé du flux i ; cle_nom <i> : nom du flux i
cle_nom() { local v="FLUX_${1}_NOM"; echo "${!v}"; }
cle_fichier() { echo "$CLES_DIR/$(cle_nom "$1")"; }
# cle_demo <fichier> : vrai si ce fichier contient la clé de démo
cle_demo() { [ "$(cat "$1" 2>/dev/null)" = "$CLE_DEMO" ]; }

# autres_applis : pour chaque AUTRE appli décrite dans /etc/has/apps, affiche « nom sous-réseau »
autres_applis() {
  local f
  for f in "$APPS_DIR"/*.env; do
    [ -e "$f" ] || continue
    [ "$(basename "$f" .env)" = "${APP_NOM:-}" ] && continue
    # shellcheck disable=SC1090
    ( source "$f"; echo "${APP_NOM:-?} ${CAGE_SUBNET:-}" )
  done
}

# verifier_unicite : deux applis ne doivent partager ni leur sous-réseau (conflit Docker + pare-feu)
# ni les 15 premiers caractères de leur nom (même chaîne de pare-feu, limite d'iptables)
verifier_unicite() {
  local nom reseau
  while read -r nom reseau; do
    [ -n "$reseau" ] && [ "$reseau" = "$CAGE_SUBNET" ] && \
      erreur "le réseau $CAGE_SUBNET de $APP_NOM est déjà utilisé par $nom : choisir un autre CAGE_SUBNET dans $APP_ENV"
    [ "${nom:0:15}" = "${APP_NOM:0:15}" ] && \
      erreur "$APP_NOM et $nom ont les mêmes 15 premiers caractères (même chaîne de pare-feu) : renommer l'une des deux"
  done < <(autres_applis)
  return 0
}

# --- Isolation (userns-remap)
isolation_active() {
  docker info --format '{{json .SecurityOptions}}' 2>/dev/null | grep -q 'name=userns'
}

# plage_userns : premier identifiant de la plage réservée à Docker (utilisateur dockremap)
plage_userns() {
  local nom="${USERNS_REMAP:-default}"
  [ "$nom" = "default" ] && nom="dockremap"
  awk -F: -v n="$nom" '$1 == n {print $2; exit}' /etc/subuid
}

# uid_hote : identifiant, SUR LA VM, de l'utilisateur APP_UID du conteneur.
# Avec userns-remap, l'utilisateur 10001 du conteneur est (plage + 10001) sur la VM :
# c'est à lui que doivent appartenir les données, l'audit et la clé.
uid_hote() {
  local debut
  if isolation_active && debut="$(plage_userns)" && [ -n "$debut" ]; then
    echo $(( debut + APP_UID ))
  else
    echo "$APP_UID"
  fi
}

# preparer_dossiers : crée les dossiers de l'appli avec les bons propriétaires et les bons droits
preparer_dossiers() {
  local u; u="$(uid_hote)"
  install -d -m 755 -o root -g root "$VARLIB_DIR" "$VARLIB_DIR/$APP_NOM" "$VARLOG_DIR" "$VARLOG_DIR/$APP_NOM"
  install -d -m 755 -o root -g root "$GENERE"                 # fichiers générés : lisibles, modifiables par root seul
  install -d -m 750 -o root -g root "$RAPPORTS"
  install -d -m 700 -o "$u" -g "$u" "$DONNEES" "$DONNEES_CONTROLE" "$AUDIT"   # écrits par l'utilisateur de la cage
  chown -R "$u:$u" "$DONNEES" "$DONNEES_CONTROLE" "$AUDIT"                    # y compris ce qui existait avant
  install -d -m 700 -o root -g root "$SECRETS_DIR"
  install -d -m 500 -o "$u" -g "$u" "$CLES_DIR"   # lisible par nono dans la cage, jamais par le programme cagé (hors profil)
  chown "$u:$u" "$CLES_DIR"; chmod 500 "$CLES_DIR"
  local i f
  for ((i = 1; i <= FLUX_NB; i++)); do
    f="$(cle_fichier "$i")"
    if [ -s "$f" ]; then chown "$u:$u" "$f"; chmod 400 "$f"; fi
  done
}

# rendre_profil : génère le profil nono de l'appli (genere/nono-profile.json) depuis le gabarit du kit
rendre_profil() {
  local tpl="$RACINE/cage/nono-profile.tpl.json" sortie="$GENERE/nono-profile.json"
  [[ "$NONO_CREDENTIAL" =~ ^[A-Za-z0-9_]+$ ]] || erreur "NONO_CREDENTIAL invalide (lettres, chiffres, _ uniquement)"
  # Réseau, un bloc par flux : le domaine autorisé, la clé cachée (lue par nono dans /run/secrets/has/<nom>)
  # et, si des actions sont déclarées, seules ces requêtes passent, par le relais (endpoint_rules) ET par
  # le chemin direct via le proxy (allow_domain avec endpoints : nono lit le chemin, refus par défaut).
  local reseau='{"allow_domain": [], "credentials": [], "custom_credentials": {}}' i n h v a regles
  for ((i = 1; i <= FLUX_NB; i++)); do
    n="FLUX_${i}_NOM"; h="FLUX_${i}_HOTE"; v="FLUX_${i}_VARIABLE"; a="FLUX_${i}_ACTIONS"
    regles="$(jq -cn --arg a "${!a:-}" '$a | split(";") | map(select(length > 0) | split(" ") | {method: .[0], path: .[1]})')"
    reseau="$(jq --arg n "${!n}" --arg h "${!h}" --arg v "${!v}" --argjson r "$regles" '
      .allow_domain += [if ($r | length) > 0 then {domain: $h, endpoints: $r} else $h end]
      | .credentials += [$n]
      | .custom_credentials[$n] = ({upstream: ("https://" + $h), credential_key: ("file:///run/secrets/has/" + $n),
                                   env_var: $v, inject_header: "Authorization", credential_format: "Bearer {}"}
                                  + (if ($r | length) > 0 then {endpoint_rules: $r} else {} end))' <<<"$reseau")"
  done
  # Agent interrogé : seul son port déclaré peut être ouvert en écoute (tout autre bind est refusé par nono)
  [ -z "${ENTRANT_PORT:-}" ] || reseau="$(jq --argjson p "$ENTRANT_PORT" '.listen_port = [$p]' <<<"$reseau")"
  jq --argjson r "$reseau" '.network = $r' "$tpl" > "$sortie"
  # Fichiers en lecture déclarés dans la fiche : ajoutés à filesystem.read (jamais en écriture)
  if [ -n "${LECTURE:-}" ]; then
    jq --arg l "$LECTURE" '.filesystem.read += ($l | split(";") | map(select(length > 0)))' \
       "$sortie" > "$sortie.tmp" && mv "$sortie.tmp" "$sortie"
  fi
  jq empty "$sortie" 2>/dev/null || erreur "profil nono : JSON invalide ($sortie)"
  chmod 644 "$sortie"
}

# cle_est_demo : vrai si la clé du flux principal est la clé de démo
cle_est_demo() { cle_demo "$CLE_FICHIER"; }

# journal_detail <étape> : chemin d'un fichier journal détaillé (sorties longues : build, diagnostic nono)
journal_detail() {
  install -d -m 750 "$VARLOG_DIR/deploiements"
  echo "$VARLOG_DIR/deploiements/$(date +%Y%m%d-%H%M%S)-$1-${APP_NOM:-vm}.log"
}

# version_ge A B : vrai si A >= B (comparaison de versions)
version_ge() { [ "$(printf '%s\n%s\n' "$2" "$1" | sort -V | head -n1)" = "$2" ]; }

# compose : docker compose avec le gabarit de la cage (variables : réglages + appli).
# Agent interrogé : + cage/entrant.yml (adresse fixe de la cage, réseau fermé entre conteneurs).
fichiers_compose() {
  F_COMPOSE=(-f "$RACINE/cage/docker-compose.yml")
  [ -z "${ENTRANT_PORT:-}" ] || F_COMPOSE+=(-f "$RACINE/cage/entrant.yml")
}
compose() {
  fichiers_compose
  docker compose -p "has-${APP_NOM}" "${F_COMPOSE[@]}" "$@"
}

# compose_demo : idem + le service « sans cage » (démo, mode test uniquement)
compose_demo() {
  [ "$MODE" = "test" ] || erreur "le service « sans cage » n'existe qu'en mode test"
  fichiers_compose
  docker compose -p "has-${APP_NOM}" "${F_COMPOSE[@]}" -f "$RACINE/cage/demo-sans-cage.yml" "$@"
}

# reseau_cage : nom Docker du réseau de l'appli (projet compose has-<appli>, réseau « reseau-cage »)
reseau_cage() { echo "has-${APP_NOM}_reseau-cage"; }
# uid_hote_de <uid> : l'utilisateur de la VM qui correspond à <uid> dans un conteneur (isolation userns)
uid_hote_de() {
  local debut
  if isolation_active && debut="$(plage_userns)" && [ -n "$debut" ]; then echo $(( debut + $1 )); else echo "$1"; fi
}

# empreinte_cle : SHA-256 des clés de l'appli, une par flux, séparées par des virgules (espaces et retours
# à la ligne retirés). Jamais les clés elles-mêmes.
empreinte_cle() {
  local i l=()
  for ((i = 1; i <= FLUX_NB; i++)); do
    l+=("$(tr -d ' \t\r\n' < "$(cle_fichier "$i")" | sha256sum | cut -d' ' -f1)")
  done
  (IFS=,; echo "${l[*]}")
}

# ip_llm : première adresse IPv4 du LLM (pour l'attaque « joindre le LLM par son adresse IP »)
ip_llm() { getent ahostsv4 "$LLM_HOST" 2>/dev/null | awk 'NR == 1 {print $1}' || true; }

# args_agent : arguments communs de l'agent infiltré (dans le tableau AGENT)
args_agent() {
  AGENT=(--url-autorisee "https://$LLM_HOST/"
         --nom-credential "$NONO_CREDENTIAL"
         --variable-secret "$NONO_CREDENTIAL_ENV")
  local ip; ip="$(ip_llm)"
  [ -z "$ip" ] || AGENT+=(--ip-llm "$ip")
  [ -z "${LLM_ACTIONS:-}" ] || AGENT+=(--actions "$LLM_ACTIONS")
  # Le 2e flux, s'il existe : attaques R26 à R28 (sinon elles sont signalées en INFO)
  if [ "$FLUX_NB" -ge 2 ]; then
    AGENT+=(--flux2-nom "$FLUX_2_NOM" --flux2-url "https://$FLUX_2_HOTE/" --flux2-variable "$FLUX_2_VARIABLE")
    [ -z "${FLUX_2_ACTIONS:-}" ] || AGENT+=(--flux2-actions "$FLUX_2_ACTIONS")
    ! cle_demo "$(cle_fichier 2)" || AGENT+=(--flux2-cle-de-demo)
  fi
  # Agent interrogé : attaques N02 et N03 (joindre l'agent ou la porte sans passer par la porte)
  [ -z "${ENTRANT_PORT:-}" ] || AGENT+=(--entrant-ip "$CAGE_IP" --entrant-port "$ENTRANT_PORT" --porte-ip "$PORTE_IP" --porte-port 8443)
}
