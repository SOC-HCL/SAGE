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
  for _v in ENTRANT_NOM ENTRANT_PORT ENTRANT_ACTIONS LECTURE LLM_ACTIONS TMP_LIMIT FLUX_NB \
            AGENT_VARIABLES AGENT_SECRETS AGENT_FICHIERS AGENT_TRAVAIL; do unset "$_v"; done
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

  # Vrais agents (04/12) : réglages donnés à l'agent seul, secrets propres, fichiers de configuration, dossier
  # de travail. Tous facultatifs ; écrits par « has generer » depuis la fiche (jamais à la main).
  AGENT_VARIABLES="${AGENT_VARIABLES:-}" AGENT_SECRETS="${AGENT_SECRETS:-}" AGENT_FICHIERS="${AGENT_FICHIERS:-}" AGENT_TRAVAIL="${AGENT_TRAVAIL:-}"
  local _x
  if [ -n "$AGENT_VARIABLES" ]; then
    IFS=';' read -r -a _liste <<< "$AGENT_VARIABLES"
    for _x in "${_liste[@]}"; do
      [[ "$_x" =~ ^[A-Za-z_][A-Za-z0-9_]*= && "$_x" != *'$'* && "$_x" != *'`'* ]] || erreur "$APP_ENV : variable invalide dans AGENT_VARIABLES : '$_x'"
      [[ ! "$_x" =~ ^(PATH|NONO_[A-Z0-9_]*|LD_[A-Z_]*|[Hh][Tt][Tt][Pp][Ss]?_[Pp][Rr][Oo][Xx][Yy]|[Nn][Oo]_[Pp][Rr][Oo][Xx][Yy])= ]] || erreur "$APP_ENV : variable réservée à la cage : '${_x%%=*}'"
    done
  fi
  if [ -n "$AGENT_SECRETS" ]; then
    IFS=';' read -r -a _liste <<< "$AGENT_SECRETS"
    for _x in "${_liste[@]}"; do
      [[ "$_x" =~ ^[A-Z][A-Z0-9_]*:(generee|saisie):(aucune|bearer|basic):[A-Za-z0-9._-]*$ ]] || erreur "$APP_ENV : secret invalide dans AGENT_SECRETS : '$_x'"
    done
  fi
  if [ -n "$AGENT_FICHIERS" ]; then
    IFS=';' read -r -a _liste <<< "$AGENT_FICHIERS"
    for _x in "${_liste[@]}"; do
      [[ "$_x" =~ ^/[A-Za-z0-9._+@/-]+$ && "$_x" != *..* && "$_x" != /app/* ]] || erreur "$APP_ENV : chemin invalide dans AGENT_FICHIERS : '$_x'"
    done
  fi
  [ -z "$AGENT_TRAVAIL" ] || [[ "$AGENT_TRAVAIL" =~ ^/app/data(/[A-Za-z0-9._-]+)*$ && "$AGENT_TRAVAIL" != *..* ]] \
    || erreur "$APP_ENV : AGENT_TRAVAIL doit être un dossier sous /app/data (vaut '$AGENT_TRAVAIL')"
  export AGENT_VARIABLES AGENT_SECRETS AGENT_FICHIERS AGENT_TRAVAIL

  # Emplacements de l'appli (exportés : docker compose les utilise)
  DONNEES="$VARLIB_DIR/$nom/data"
  DONNEES_CONTROLE="$VARLIB_DIR/$nom/controle"   # dossier du jumeau (agent infiltré), séparé des données
  GENERE="$VARLIB_DIR/$nom/genere"
  AUDIT="$VARLOG_DIR/$nom/audit"
  RAPPORTS="$VARLOG_DIR/$nom/rapports"
  CLES_DIR="$SECRETS_DIR/$nom"                 # une clé par flux, monté en lecture seule dans la cage (/run/secrets/has)
  CLE_FICHIER="$CLES_DIR/$FLUX_1_NOM"          # la clé du flux principal
  SECRETS_AGENT="$SECRETS_DIR/$nom.agent"      # les secrets PROPRES à l'agent (son mot de passe…) : jamais montés
  FICHIERS_AGENT="$APPS_DIR/$nom.fichiers"     # contenu des fichiers de configuration de la fiche (générés)
  export APP_ENV DONNEES DONNEES_CONTROLE GENERE AUDIT RAPPORTS CLES_DIR CLE_FICHIER SECRETS_AGENT FICHIERS_AGENT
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
  # Dossier de travail de l'agent (« travail » de la fiche) : toujours sous /app/data
  if [ -n "${AGENT_TRAVAIL:-}" ] && [ "$AGENT_TRAVAIL" != "/app/data" ]; then
    install -d -m 700 -o "$u" -g "$u" "$DONNEES/${AGENT_TRAVAIL#/app/data/}"
  fi
  install -d -m 700 -o root -g root "$SECRETS_DIR"
  install -d -m 500 -o "$u" -g "$u" "$CLES_DIR"   # lisible par nono dans la cage, jamais par le programme cagé (hors profil)
  chown "$u:$u" "$CLES_DIR"; chmod 500 "$CLES_DIR"
  local i f
  for ((i = 1; i <= FLUX_NB; i++)); do
    f="$(cle_fichier "$i")"
    if [ -s "$f" ]; then chown "$u:$u" "$f"; chmod 400 "$f"; fi
  done
}

# --- Secrets propres à l'agent (« secrets » de la fiche) : <VARIABLE>:<origine>:<porte>:<utilisateur>
# Rangés dans /etc/has/secrets/<appli>.agent/<VARIABLE> (root, 600), jamais montés dans la cage : nono les
# donne à l'agent seul (environment.set_vars), et la porte d'entrée peut les ajouter à chaque requête.
# secret_aleatoire : 32 caractères A-Za-z0-9 (aucun tuyau coupé : sûr avec « set -o pipefail »)
secret_aleatoire() { head -c 96 /dev/urandom | base64 -w0 | tr -dc 'A-Za-z0-9' | cut -c1-32; }
secret_agent_valeur() { tr -d '\r\n' < "$SECRETS_AGENT/$1"; }
preparer_secrets_agent() {
  [ -n "${AGENT_SECRETS:-}" ] || return 0
  install -d -m 700 -o root -g root "$SECRETS_DIR" "$SECRETS_AGENT"
  local x var origine
  IFS=';' read -r -a _liste <<< "$AGENT_SECRETS"
  for x in "${_liste[@]}"; do
    IFS=':' read -r var origine _ _ <<< "$x"
    if [ ! -s "$SECRETS_AGENT/$var" ]; then
      if [ "$origine" = "saisie" ] && [ "$MODE" = "prod" ]; then
        erreur "secret $var de $APP_NOM absent (mode prod) : le saisir avec « sudo has secret $APP_NOM $var »"
      fi
      ( umask 077; secret_aleatoire > "$SECRETS_AGENT/$var" )
      if [ "$origine" = "saisie" ]; then avert "secret $var : valeur aléatoire en attendant la saisie (mode test) — sudo has secret $APP_NOM $var"
      else ok "secret $var : valeur aléatoire créée ($SECRETS_AGENT/$var, droits 600, jamais affichée)"; fi
    fi
    chown root:root "$SECRETS_AGENT/$var"; chmod 600 "$SECRETS_AGENT/$var"
  done
}

# entete_vers_agent : l'en-tête Authorization que la porte d'entrée ajoute pour l'agent (vide = aucun)
entete_vers_agent() {
  [ -n "${AGENT_SECRETS:-}" ] || return 0
  local x var porte util val
  IFS=';' read -r -a _liste <<< "$AGENT_SECRETS"
  for x in "${_liste[@]}"; do
    IFS=':' read -r var _ porte util <<< "$x"
    [ "$porte" != "aucune" ] && [ -s "$SECRETS_AGENT/$var" ] || continue
    val="$(secret_agent_valeur "$var")"
    if [ "$porte" = "basic" ]; then echo "Basic $(printf '%s:%s' "$util" "$val" | base64 -w0)"; else echo "Bearer $val"; fi
    return 0
  done
}

# rendre_compose_agent : ce que la fiche ajoute au conteneur de l'agent (fichiers en lecture seule, dossier
# de travail) → genere/compose-agent.yml, ajouté aux fichiers compose. Absent si la fiche n'en déclare pas.
rendre_compose_agent() {
  local f="$GENERE/compose-agent.yml"
  if [ -z "${AGENT_FICHIERS:-}" ] && [ -z "${AGENT_TRAVAIL:-}" ]; then rm -f "$f"; return 0; fi
  {
    echo "# GÉNÉRÉ par le kit depuis la fiche de $APP_NOM — NE PAS MODIFIER À LA MAIN"
    echo "services:"
    echo "  cage:"
    [ -z "${AGENT_TRAVAIL:-}" ] || echo "    working_dir: $AGENT_TRAVAIL"
    if [ -n "${AGENT_FICHIERS:-}" ]; then
      echo "    volumes:"
      local i=0 c
      IFS=';' read -r -a _liste <<< "$AGENT_FICHIERS"
      for c in "${_liste[@]}"; do
        i=$((i + 1))
        [ -s "$FICHIERS_AGENT/$i" ] || erreur "fichier de configuration $i absent ($FICHIERS_AGENT/$i) : relancer sudo has generer $APP_NOM"
        chmod 644 "$FICHIERS_AGENT/$i"
        echo "      - $FICHIERS_AGENT/$i:$c:ro"
      done
    fi
  } > "$f"
  chmod 644 "$f"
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
  # Fichiers de configuration de la fiche : lisibles (jamais modifiables) par l'agent
  if [ -n "${AGENT_FICHIERS:-}" ]; then
    jq --arg l "$AGENT_FICHIERS" '.filesystem.read_file = ((.filesystem.read_file // []) + ($l | split(";") | map(select(length > 0))))' \
       "$sortie" > "$sortie.tmp" && mv "$sortie.tmp" "$sortie"
  fi
  # Variables et secrets propres : donnés au programme cagé SEUL (nono : environment.set_vars), jamais à nono
  # lui-même — HOME ou XDG_STATE_HOME de l'agent ne changent rien à l'audit de nono.
  local vars='{}' x var secret=0
  if [ -n "${AGENT_VARIABLES:-}" ]; then
    IFS=';' read -r -a _liste <<< "$AGENT_VARIABLES"
    for x in "${_liste[@]}"; do vars="$(jq --arg k "${x%%=*}" --arg v "${x#*=}" '.[$k] = $v' <<<"$vars")"; done
  fi
  if [ -n "${AGENT_SECRETS:-}" ]; then
    IFS=';' read -r -a _liste <<< "$AGENT_SECRETS"
    for x in "${_liste[@]}"; do
      var="${x%%:*}"
      [ -s "$SECRETS_AGENT/$var" ] || erreur "secret $var de $APP_NOM absent : sudo has deployer $APP_NOM (ou sudo has secret $APP_NOM $var)"
      vars="$(jq --arg k "$var" --rawfile v <(secret_agent_valeur "$var") '.[$k] = $v' <<<"$vars")"
      secret=1
    done
  fi
  if [ "$vars" != "{}" ]; then
    jq --argjson v "$vars" '.environment.set_vars = ((.environment.set_vars // {}) + $v)' "$sortie" > "$sortie.tmp" && mv "$sortie.tmp" "$sortie"
  fi
  jq empty "$sortie" 2>/dev/null || erreur "profil nono : JSON invalide ($sortie)"
  if [ "$secret" -eq 1 ]; then
    # le profil contient le mot de passe propre de l'agent : lisible par la cage seule (et root), pas par la VM
    local u; u="$(uid_hote)"; chown "$u:$u" "$sortie"; chmod 440 "$sortie"
  else
    chown root:root "$sortie"; chmod 644 "$sortie"
  fi
  rendre_compose_agent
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
  [ ! -f "${GENERE:-/nonexistent}/compose-agent.yml" ] || F_COMPOSE+=(-f "$GENERE/compose-agent.yml")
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

# ====================================================================== CAPACITÉ DE LA VM (04/12)
# Les limites des agents ne doivent jamais dépasser la VM : un déploiement est refusé AVANT de toucher à quoi
# que ce soit, avec un message clair, plutôt que de faire planter la VM. La mémoire compte (une limite
# dépassée tue des processus) ; /tmp est pris sur la mémoire de chaque agent (voir la fiche).
#   RAM_MO, CPU_VM : la VM ; RESERVE_MO : laissé au système, à Docker et à la porte (RESERVE_SYSTEME_MO dans
#   has.conf, sinon 1 Go ou 25 % de la RAM si c'est plus) ; DISPO_MO : ce que les agents peuvent se partager.
en_mo() {
  local v="${1,,}"
  if [[ "$v" =~ ^([0-9]+)([mg])$ ]]; then
    if [ "${BASH_REMATCH[2]}" = "g" ]; then echo $(( BASH_REMATCH[1] * 1024 )); else echo "${BASH_REMATCH[1]}"; fi
  else echo 0; fi
}
capacite_vm() {
  RAM_MO=$(( $(awk '/MemTotal/ {print $2}' /proc/meminfo) / 1024 ))
  CPU_VM="$(nproc)"
  local r="${RESERVE_SYSTEME_MO:-}"
  if ! [[ "$r" =~ ^[0-9]+$ ]]; then r=$(( RAM_MO / 4 )); [ "$r" -ge 1024 ] || r=1024; fi
  RESERVE_MO="$r"; DISPO_MO=$(( RAM_MO - r ))
}
# limites_applis : pour chaque appli de APPLIS (sauf l'appli en cours), « nom permanent(oui/non) mémoire_Mo »
limites_applis() {
  local a
  for a in ${APPLIS:-}; do
    [ "$a" = "${APP_NOM:-}" ] && continue
    [ -f "$APPS_DIR/$a.env" ] || continue
    # shellcheck disable=SC1090
    ( source "$APPS_DIR/$a.env"
      p=non; [ "${RESTART_POLICY:-no}" = "no" ] || p=oui
      echo "$a $p $(en_mo "${MEM_LIMIT:-0}")" )
  done
}
# memoire_en_marche [<préfixe à exclure>] : somme (Mo) des limites mémoire des conteneurs HAS qui tournent
memoire_en_marche() {
  local exclure="${1:-}" total=0 n m
  while read -r n; do
    [ -n "$n" ] || continue
    [ -n "$exclure" ] && [[ "$n" == "$exclure"* ]] && continue
    m="$(docker inspect -f '{{.HostConfig.Memory}}' "$n" 2>/dev/null || echo 0)"
    total=$(( total + ${m:-0} / 1048576 ))
  done < <(docker ps --format '{{.Names}}' | grep '^has-' || true)
  echo "$total"
}
# verifier_capacite deploiement : l'agent et l'ensemble des agents permanents tiennent dans la VM
# verifier_capacite lancement <Mo en plus> [<préfixe à exclure>] : ce qui tourne + ce qu'on lance tient
verifier_capacite() {
  capacite_vm
  local mem; mem="$(en_mo "$MEM_LIMIT")"
  if [ "$1" = "deploiement" ]; then
    awk -v c="$CPU_LIMIT" -v n="$CPU_VM" 'BEGIN { exit !(c + 0 <= n + 0) }' \
      || erreur "$APP_NOM demande $CPU_LIMIT processeur(s) : la VM n'en a que $CPU_VM (Docker refuserait de démarrer l'agent) — baisser « cpu » dans sa fiche"
    [ "$mem" -le "$DISPO_MO" ] \
      || erreur "$APP_NOM demande $MEM_LIMIT de mémoire : la VM n'en laisse que $DISPO_MO Mo aux agents (RAM $RAM_MO Mo − réserve système $RESERVE_MO Mo) — baisser « memoire » dans sa fiche"
    local perm=0 demande=0 n p m liste=""
    [ "$RESTART_POLICY" = "no" ] && demande="$mem" || perm="$mem"
    while read -r n p m; do
      [ -n "$n" ] || continue
      if [ "$p" = "oui" ]; then perm=$(( perm + m )); liste+=" $n ($m Mo)"; elif [ "$m" -gt "$demande" ]; then demande="$m"; fi
    done < <(limites_applis)
    [ "$perm" -le "$DISPO_MO" ] \
      || erreur "agents permanents : $perm Mo au total (dont $APP_NOM : $MEM_LIMIT ;${liste:- aucun autre}) pour $DISPO_MO Mo disponibles — baisser une limite, retirer un agent ou agrandir la VM"
    ok "capacité : $APP_NOM $mem Mo, agents permanents $perm Mo / $DISPO_MO Mo disponibles (RAM $RAM_MO Mo, réserve $RESERVE_MO Mo, $CPU_VM CPU)"
    [ $(( perm + demande )) -le "$DISPO_MO" ] || avert "un agent lancé à la demande ($demande Mo) en plus des permanents dépasserait la VM : « has lancer » le refusera tant qu'il n'y a pas la place"
  else
    local plus="${2:-$mem}" exclure="${3:-}" marche
    marche="$(memoire_en_marche "$exclure")"
    [ $(( marche + plus )) -le "$DISPO_MO" ] \
      || erreur "pas assez de mémoire pour lancer $APP_NOM : $marche Mo déjà pris par les conteneurs HAS en marche + $plus Mo demandés > $DISPO_MO Mo disponibles — arrêter un agent (sudo has arreter …) ou baisser « memoire »"
  fi
}

# ====================================================================== JOURNAUX LISIBLES (04/12)
# traduire_nono : traduit en français les messages de nono (filtre de flux : … | traduire_nono)
traduire_nono() { sed -u -f "$RACINE/lib/nono-fr.sed"; }

# journaux_agent <repère> : les journaux que l'agent a écrits lui-même dans /app/data depuis <repère>
# (fichier de date), les plus récents d'abord — c'est souvent là qu'est la vraie raison d'un échec.
journaux_agent() {
  find "$DONNEES" -type f \( -name '*.log' -o -path '*/log/*' -o -path '*/logs/*' \) -newer "$1" -size -20M 2>/dev/null \
    | xargs -r ls -1t 2>/dev/null | head -n 3
}

# cause_probable <fichiers…> : la cause la plus probable d'un échec, en clair (une ligne), d'après les sorties
cause_probable() {
  local t port chemin
  t="$(cat "$@" 2>/dev/null | tail -n 600)"
  if port="$(grep -Eoi 'permission denied (127\.0\.0\.1|0\.0\.0\.0|localhost|\[?::1?\]?):[0-9]+' <<<"$t" | head -n1)" && [ -n "$port" ]; then
    port="${port##*:}"
    if [ "$port" = "0" ]; then echo "l'agent veut ouvrir un port local tiré au hasard (port 0) : impossible à déclarer — le lancer avec un port fixe (option de sa commande) et déclarer ce port dans un flux entrant"
    else echo "l'agent veut ouvrir le port $port, non déclaré : le déclarer dans un flux entrant de sa fiche (agent permanent), ou le désactiver"; fi
  elif grep -Eqi 'getifaddrs|networkInterfaces|netlink' <<<"$t"; then
    echo "l'agent veut lire la configuration réseau de la machine (interfaces, netlink) : refusé par la cage, à raison — utiliser une autre route ou option de l'agent qui n'en a pas besoin"
  elif grep -Eqi 'EROFS|read-only file system' <<<"$t"; then
    echo "l'agent veut écrire hors de /app/data et /tmp : rediriger son dossier avec les variables de la fiche (HOME, XDG_*) ou son dossier de travail"
  elif chemin="$(grep -Eo "(EACCES|[Pp]ermission denied)[^/]*(/[A-Za-z0-9._/@+-]+)" <<<"$t" | grep -Eo '/[A-Za-z0-9._/@+-]+$' | head -n1)" && [ -n "$chemin" ]; then
    echo "accès refusé à $chemin : s'il doit seulement le lire, le déclarer en lecture dans la fiche ; s'il doit y écrire, rediriger vers /app/data"
  elif grep -Eqi 'action non déclarée|endpoint rules denied|"error":"forbidden"' <<<"$t"; then
    echo "appel refusé par nono : méthode ou chemin absent des actions du flux — l'ajouter dans la fiche s'il est légitime"
  elif grep -Eqi 'destination non déclarée|not in the allowlist|ENOTFOUND|getaddrinfo|could not resolve|name or service not known|ECONNREFUSED' <<<"$t"; then
    echo "connexion vers une destination non déclarée : la déclarer comme flux si elle est légitime, sinon la désactiver dans la configuration de l'agent"
  elif grep -Eqi 'out of memory|OOMKilled|code 137|Killed$' <<<"$t"; then
    echo "mémoire épuisée : augmenter « memoire » dans la fiche (dans la limite de la VM)"
  elif grep -Eqi 'resource temporarily unavailable|fork.*failed|EAGAIN' <<<"$t"; then
    echo "trop de processus : augmenter « processus » dans la fiche (399 au plus)"
  elif grep -Eqi '401|unauthorized|invalid api key|incorrect api key' <<<"$t"; then
    echo "clé refusée par le service appelé : déposer la vraie clé (sudo has cle $APP_NOM) puis redéployer"
  else
    echo "pas de cause reconnue : lire le journal de l'agent ci-dessus"
  fi
}

# refus_resume <fichiers…> : les destinations que la cage a refusées, d'après ce qu'affichent l'agent et nono,
# avec ce qu'il faut faire. Un 403 vers une destination DÉCLARÉE vient du service lui-même (clé), pas de la cage.
# On n'ouvre jamais la cage pour un refus : on adapte l'usage de l'agent (sa configuration), ou on déclare
# un flux légitime dans la fiche (revue SOC).
refus_resume() {
  local lignes hotes h n declares="" i v
  for ((i = 1; i <= ${FLUX_NB:-0}; i++)); do v="FLUX_${i}_HOTE"; declares+=" ${!v:-} "; done
  lignes="$(cat "$@" 2>/dev/null | tail -n 5000 \
    | grep -Ei '(\b403\b|forbidden|denied|refus|not in the allowlist|non déclarée)' || true)"
  hotes="$( { grep -Eo 'https?://[A-Za-z0-9.-]+' <<<"$lignes" | sed -E 's#^https?://##'
              grep -Eo 'connexion vers [A-Za-z0-9.-]+' <<<"$lignes" | awk '{print $3}'; } \
            | grep -E '[a-z]' | sort | uniq -c | sort -rn | head -n 8 || true)"
  titre "Ce que la cage a refusé (d'après les journaux ci-dessus)"
  if [ -z "$hotes" ]; then info "aucune destination refusée repérée"; return 0; fi
  while read -r n h; do
    [ -n "$h" ] || continue
    if [[ "$declares" == *" $h "* ]]; then
      info "$h ($n fois) : flux déclaré — le refus vient du service lui-même (clé de démo ou droits de la clé : sudo has cle $APP_NOM)"
    else
      avert "$h ($n fois) : destination non déclarée, refusée par la cage"
    fi
  done <<<"$hotes"
  info "si l'agent n'en a pas besoin (catalogue, mises à jour, télémétrie, modèle de l'éditeur) : le couper dans sa configuration (variables ou fichier de la fiche)"
  info "s'il en a besoin : la déclarer comme flux dans la fiche (page HTML), revue SOC — jamais d'ouverture à la main"
}

# diagnostic_echec <sortie capturée> <repère> : ce qu'il faut voir quand un agent s'arrête en erreur
diagnostic_echec() {
  local sortie="$1" repere="$2" j fichiers=()
  titre "Pourquoi $APP_NOM s'est arrêté"
  while read -r j; do
    [ -n "$j" ] || continue
    fichiers+=("$j")
    info "journal de l'agent : $j (dernières lignes)"
    tail -n 12 "$j" | cut -c1-300 | sed 's/^/      /'
  done < <(journaux_agent "$repere")
  [ "${#fichiers[@]}" -gt 0 ] || info "l'agent n'a écrit aucun journal dans /app/data (seulement sa sortie, ci-dessus)"
  avert "cause probable : $(cause_probable "$sortie" "${fichiers[@]}")"
}
