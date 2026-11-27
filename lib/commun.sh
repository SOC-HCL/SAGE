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
SECRETS_DIR="$ETC_DIR/secrets"          # une clé par appli : <appli>/llm_api_key
VARLIB_DIR="/var/lib/has"           # <appli>/data (données), <appli>/genere (profil nono…)
VARLOG_DIR="/var/log/has"           # deploiements/, <appli>/audit, <appli>/rapports
CLE_DEMO="cle-de-demo-non-valide"
IMAGE_CONTROLE="has/controle:1"   # l'agent infiltré : une image pour toutes les applis (cage/controle/)
export IMAGE_CONTROLE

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
  set +a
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

  # Emplacements de l'appli (exportés : docker compose les utilise)
  DONNEES="$VARLIB_DIR/$nom/data"
  DONNEES_CONTROLE="$VARLIB_DIR/$nom/controle"   # dossier du jumeau (agent infiltré), séparé des données
  GENERE="$VARLIB_DIR/$nom/genere"
  AUDIT="$VARLOG_DIR/$nom/audit"
  RAPPORTS="$VARLOG_DIR/$nom/rapports"
  CLE_FICHIER="$SECRETS_DIR/$nom/llm_api_key"
  export APP_ENV DONNEES DONNEES_CONTROLE GENERE AUDIT RAPPORTS CLE_FICHIER
}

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
  install -d -m 700 -o root -g root "$SECRETS_DIR" "$SECRETS_DIR/$APP_NOM"
  if [ -s "$CLE_FICHIER" ]; then
    chown "$u:$u" "$CLE_FICHIER"; chmod 400 "$CLE_FICHIER"
  fi
}

# rendre_profil : génère le profil nono de l'appli (genere/nono-profile.json) depuis le gabarit du kit
rendre_profil() {
  local tpl="$RACINE/cage/nono-profile.tpl.json" sortie="$GENERE/nono-profile.json"
  [[ "$NONO_CREDENTIAL" =~ ^[A-Za-z0-9_]+$ ]] || erreur "NONO_CREDENTIAL invalide (lettres, chiffres, _ uniquement)"
  sed -e "s#__LLM_HOST__#${LLM_HOST}#g" \
      -e "s#__LLM_UPSTREAM__#${LLM_UPSTREAM}#g" \
      -e "s#__NONO_CREDENTIAL__#${NONO_CREDENTIAL}#g" \
      -e "s#__NONO_CREDENTIAL_ENV__#${NONO_CREDENTIAL_ENV}#g" \
      "$tpl" > "$sortie"
  grep -q '__[A-Z_]*__' "$sortie" && erreur "profil nono : variable non remplacée dans $sortie"
  # Étape 2a : actions déclarées → seules ces requêtes passent, par le relais (endpoint_rules)
  # ET par le chemin direct via le proxy (allow_domain avec endpoints : nono lit le chemin, refus par défaut)
  if [ -n "${LLM_ACTIONS:-}" ]; then
    local regles
    regles="$(printf '%s' "$LLM_ACTIONS" | jq -R 'split(";") | map(select(length > 0) | split(" ") | {method: .[0], path: .[1]})')"
    jq --arg h "$LLM_HOST" --arg c "$NONO_CREDENTIAL" --argjson r "$regles" \
       '.network.allow_domain = [{domain: $h, endpoints: $r}] | .network.custom_credentials[$c].endpoint_rules = $r' \
       "$sortie" > "$sortie.tmp" && mv "$sortie.tmp" "$sortie"
  fi
  jq empty "$sortie" 2>/dev/null || erreur "profil nono : JSON invalide ($sortie)"
  chmod 644 "$sortie"
}

# cle_est_demo : vrai si la clé de l'appli est la clé de démo
cle_est_demo() { [ "$(cat "$CLE_FICHIER" 2>/dev/null)" = "$CLE_DEMO" ]; }

# journal_detail <étape> : chemin d'un fichier journal détaillé (sorties longues : build, diagnostic nono)
journal_detail() {
  install -d -m 750 "$VARLOG_DIR/deploiements"
  echo "$VARLOG_DIR/deploiements/$(date +%Y%m%d-%H%M%S)-$1-${APP_NOM:-vm}.log"
}

# version_ge A B : vrai si A >= B (comparaison de versions)
version_ge() { [ "$(printf '%s\n%s\n' "$2" "$1" | sort -V | head -n1)" = "$2" ]; }

# compose : docker compose avec le gabarit de la cage (variables : réglages + appli)
compose() {
  docker compose -p "has-${APP_NOM}" -f "$RACINE/cage/docker-compose.yml" "$@"
}

# compose_demo : idem + le service « sans cage » (démo, mode test uniquement)
compose_demo() {
  [ "$MODE" = "test" ] || erreur "le service « sans cage » n'existe qu'en mode test"
  docker compose -p "has-${APP_NOM}" -f "$RACINE/cage/docker-compose.yml" -f "$RACINE/cage/demo-sans-cage.yml" "$@"
}

# empreinte_cle : SHA-256 de la clé de l'appli (espaces et retours à la ligne retirés), jamais la clé
empreinte_cle() { tr -d ' \t\r\n' < "$CLE_FICHIER" | sha256sum | cut -d' ' -f1; }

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
}
