#!/usr/bin/env bash
# commun.sh — fonctions et emplacements communs à toutes les étapes (chargé par "source").
#
# LA RÈGLE DU KIT :
#   /opt/sage/        le kit      → on n'y touche JAMAIS (remplacé en bloc à chaque mise à jour)
#   /etc/sage/        les réglages → c'est LÀ, et seulement là, qu'on modifie
#   /var/lib/sage/    les données des applis + les fichiers générés (jamais à la main)
#   /var/log/sage/    les journaux (audit nono, déploiements, rapports)

set -euo pipefail

# --- Emplacements (un seul endroit dans tout le kit)
RACINE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"   # le kit : /opt/sage
# shellcheck disable=SC2034  # utilisées par les étapes et la commande sage
RACINE_ATTENDUE="/opt/sage"
ETC_DIR="/etc/sage"
CONFIG="${SAGE_CONFIG:-$ETC_DIR/sage.conf}"  # LE fichier de réglages de la VM (SAGE_CONFIG : usage interne de « sage verifier » avant installation)
APPS_DIR="$ETC_DIR/apps"                # une description par appli : <appli>.env
SECRETS_DIR="$ETC_DIR/secrets"          # les clés : <appli>/<nom du flux> (une par flux)
VARLIB_DIR="/var/lib/sage"          # <appli>/data (données), <appli>/genere (profil nono…)
VARLOG_DIR="/var/log/sage"          # deploiements/, <appli>/audit, <appli>/rapports
CLE_DEMO="cle-de-demo-non-valide"
IMAGE_CONTROLE="sage/controle:1"  # l'agent infiltré : une image pour toutes les applis (cage/controle/)
export IMAGE_CONTROLE
# La porte d'entrée (point 2) : UNE par VM, seul chemin pour interroger un agent (flux entrant de sa fiche).
# shellcheck disable=SC2034  # utilisées par 60-porte.sh et la commande sage
PORTE_DIR="$ETC_DIR/porte"          # certificat, clés d'accès (une par agent interrogé) : jamais dans les bacs à sable
# shellcheck disable=SC2034
PORTE_GENERE="$VARLIB_DIR/porte"    # docker-compose de la porte, généré (jamais à la main) ; nginx.conf est dans PORTE_DIR (il contient les clés)
# shellcheck disable=SC2034
PORTE_UID=101                       # utilisateur de l'image nginx « unprivileged » (jamais root)
PORTE_MO=256                        # mémoire de la porte d'entrée (nginx), comptée dans la capacité de la VM

# --- Affichage (couleurs seulement dans un terminal, jamais dans les fichiers journaux)
if [ -t 1 ]; then C_VERT=$'\e[32m'; C_ROUGE=$'\e[31m'; C_JAUNE=$'\e[33m'; C_GRAS=$'\e[1m'; C_NORMAL=$'\e[0m'
else C_VERT=""; C_ROUGE=""; C_JAUNE=""; C_GRAS=""; C_NORMAL=""; fi

titre()  { echo; echo "${C_GRAS}=== $* ===${C_NORMAL}"; }
ok()     { echo "  ${C_VERT}[ OK  ]${C_NORMAL} $*"; }
ko()     { echo "  ${C_ROUGE}[ KO  ]${C_NORMAL} $*"; }
avert()  { echo "  ${C_JAUNE}[AVERT]${C_NORMAL} $*"; }
info()   { echo "  [INFO ] $*"; }
# Correction commune aux pannes du système (Docker, nono, réseau) : rien à corriger dans la fiche
CORR_SYSTEME="relancer la même commande (tout est relançable) ; si l'erreur revient, la transmettre avec le journal au mainteneur du kit"

# erreur "<ce qui s'est passé, et pourquoi>" ["<quoi faire>" …] : affiche l'erreur puis, une ligne « → » par
# correction (la commande ou la ligne de fiche à changer, valeurs comprises), et arrête.
# Règle : une correction proposée ne doit jamais ouvrir quelque chose (pas de « déclarez-la » sans revue SOC).
# Si SAGE_ERREUR_FICHIER est défini (bilan de « tout »), le message y est aussi écrit pour le bilan final.
erreur() {
  local m="$1" c; shift || true
  echo "${C_ROUGE}ERREUR : $m${C_NORMAL}" >&2
  for c in "$@"; do echo "  → $c" >&2; done
  if [ -n "${SAGE_ERREUR_FICHIER:-}" ]; then
    { echo "$m"; for c in "$@"; do echo "→ $c"; done; } > "$SAGE_ERREUR_FICHIER" 2>/dev/null || true
  fi
  exit 1
}

# resultat <statut> <détail> [<quoi faire> …] : verdict d'un contrôle, relu par le bilan de « tout »
# (statuts : tient, ne-tient-pas, porte, temoins, impossible). Sans SAGE_RESULTAT_FICHIER, ne fait rien.
resultat() {
  [ -n "${SAGE_RESULTAT_FICHIER:-}" ] || return 0
  local IFS='|'; printf '%s\n' "$*" > "$SAGE_RESULTAT_FICHIER" 2>/dev/null || true
}

exiger_root() {
  [ "$(id -u)" -eq 0 ] || erreur "cette commande modifie la VM : elle doit être lancée en root" "la relancer précédée de sudo (ex. sudo sage etat)"
}

# charger_config : lit /etc/sage/sage.conf et exporte tout (docker compose lit ces variables)
charger_config() {
  [ -f "$CONFIG" ] || erreur "réglages introuvables : $CONFIG (lancer d'abord : sudo sage installer test|prod)"
  set -a
  # shellcheck disable=SC1090
  source "$CONFIG"
  # Porte d'entrée : réglables dans sage.conf (absents des anciens sage.conf → valeurs par défaut)
  PORTE_PORT="${PORTE_PORT:-8443}"
  # Sources des mises à jour : réglables dans sage.conf (absentes des anciens sage.conf → valeurs par défaut)
  NONO_DEPOT="${NONO_DEPOT:-nolabs-ai/nono}"                          # dépôt GitHub de nono (propriétaire/nom)
  PORTE_DEPOT="${PORTE_DEPOT:-nginxinc/nginx-unprivileged}"            # dépôt Docker Hub de nginx sans root
  DOCKER_DEPOT="${DOCKER_DEPOT:-https://download.docker.com/linux}"    # dépôt apt officiel de Docker
  # Disque (absents des anciens sage.conf → valeurs par défaut)
  CONSERVATION_JOURS="${CONSERVATION_JOURS:-183}"   # preuves gardées 6 mois (à valider par le SOC ou le DPO)
  DISQUE_MINIMUM_MO="${DISQUE_MINIMUM_MO:-2048}"    # en dessous, plus aucun déploiement
  DONNEES_MAX_MO="${DONNEES_MAX_MO:-2048}"          # données d'un agent (/app/data) : au-delà, arrêté par le contrôle de nuit
  PORTE_IMAGE="${PORTE_IMAGE:-nginxinc/nginx-unprivileged:1.30.6-alpine@sha256:f5116ed4606f3eb015dd4a8e28cb9b351476dc0ad4bc6e9f93b19cec130cdf03}"
  set +a
  local v; for v in CONSERVATION_JOURS DISQUE_MINIMUM_MO DONNEES_MAX_MO; do
    [[ "${!v}" =~ ^[1-9][0-9]*$ ]] || erreur "$CONFIG : $v doit être un nombre entier (vaut '${!v}')" "le corriger dans $CONFIG (valeur du modèle : CONSERVATION_JOURS=\"183\", DISQUE_MINIMUM_MO=\"2048\", DONNEES_MAX_MO=\"2048\")"
  done
  [[ "$PORTE_PORT" =~ ^[0-9]+$ ]] || erreur "$CONFIG : PORTE_PORT doit être un numéro de port (vaut '$PORTE_PORT')" "dans $CONFIG : PORTE_PORT=\"8443\" (valeur du modèle), puis sudo sage deployer"
  case "${MODE:-}" in test|prod) ;; *) erreur "MODE doit valoir test ou prod dans $CONFIG (trouvé : '${MODE:-}')" "remettre dans $CONFIG la valeur choisie à l'installation : MODE=\"test\" ou MODE=\"prod\"" ;; esac
}

# env_casse "<problème>" : le fichier .env d'un agent est produit par le kit depuis sa fiche ; s'il est abîmé,
# la seule correction est de le régénérer (jamais de le corriger à la main).
env_casse() {
  local n="${APP_ENV##*/}"; n="${n%.env}"
  erreur "$APP_ENV : $1" "ce fichier est produit par le kit à partir de la fiche : ne pas le modifier à la main" \
    "le régénérer depuis la fiche de l'agent : sudo sage ajouter ~/$n.yaml (la fiche exportée de la page)"
}

# charger_appli <nom> : lit /etc/sage/apps/<nom>.env et calcule ses emplacements.
# Si la description n'existe pas encore mais qu'un modèle du même nom est fourni dans le kit
# (ex. agent-test), le modèle est copié une fois : ensuite, c'est la copie de /etc qui fait foi.
charger_appli() {
  local nom="${1:-}"
  [ -n "$nom" ] || erreur "aucun agent indiqué" "ajouter son nom à la commande ; les agents de la VM : sudo sage etat"
  [[ "$nom" =~ ^[a-z0-9][a-z0-9-]*$ ]] || erreur "nom d'agent invalide : '$nom' (minuscules, chiffres, tirets)" "vérifier le nom avec sudo sage etat"
  APP_ENV="$APPS_DIR/$nom.env"
  if [ ! -f "$APP_ENV" ]; then
    if [ -f "$RACINE/modeles/apps/$nom.env" ]; then
      install -d -m 755 "$APPS_DIR"
      install -m 644 "$RACINE/modeles/apps/$nom.env" "$APP_ENV"
      info "description de l'appli créée depuis le modèle du kit : $APP_ENV"
    else
      erreur "agent inconnu sur cette VM : $nom ($APP_ENV introuvable)" "les agents de la VM : sudo sage etat" "pour l'ajouter : sudo sage ajouter ~/$nom.yaml (la fiche exportée de la page)"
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
  [ "${APP_NOM:-}" = "$nom" ] || env_casse "APP_NOM vaut '${APP_NOM:-}', attendu '$nom'"

  # Aucun réglage obligatoire ne doit être vide (sinon docker compose le remplacerait par du vide sans rien dire)
  local v manquants=()
  for v in APP_IMAGE APP_IMAGE_BASE APP_COMMANDE APP_UID LLM_HOST LLM_UPSTREAM NONO_CREDENTIAL \
           NONO_CREDENTIAL_ENV CAGE_SUBNET MEM_LIMIT CPU_LIMIT PIDS_LIMIT RESTART_POLICY; do
    [ -n "${!v:-}" ] || manquants+=("$v")
  done
  [ "${#manquants[@]}" -eq 0 ] || env_casse "réglage(s) à remplir : ${manquants[*]}"
  for v in APP_IMAGE_BASE APP_COMMANDE LLM_HOST LLM_UPSTREAM; do [[ "${!v}" != *"À REMPLIR"* ]] || manquants+=("$v"); done
  [ "${#manquants[@]}" -eq 0 ] || env_casse "réglage(s) encore « [À REMPLIR] » : ${manquants[*]}"
  # Taille de /tmp (en mémoire) : facultatif, 256m par défaut (les anciennes descriptions ne l'ont pas)
  TMP_LIMIT="${TMP_LIMIT:-256m}"
  [[ "$TMP_LIMIT" =~ ^[0-9]+[mg]$ ]] || env_casse "TMP_LIMIT doit ressembler à 256m ou 1g (vaut '$TMP_LIMIT')"
  export TMP_LIMIT
  # Actions permises vers le LLM (étape 2a) : facultatif ; « MÉTHODE /chemin;MÉTHODE /chemin »
  LLM_ACTIONS="${LLM_ACTIONS:-}"
  if [ -n "$LLM_ACTIONS" ]; then
    local a
    IFS=';' read -r -a _actions <<< "$LLM_ACTIONS"
    for a in "${_actions[@]}"; do
      [[ "$a" =~ ^(GET|POST|PUT|PATCH|DELETE)\ /[A-Za-z0-9._~*/-]*$ ]] || env_casse "action invalide dans LLM_ACTIONS : '$a'"
    done
  fi
  export LLM_ACTIONS
  # Tous les flux HTTPS avec clé (étape 2b) : FLUX_NB, puis FLUX_<i>_NOM / _HOTE / _VARIABLE / _ACTIONS.
  # Une ancienne description (un seul flux) n'en a pas : son unique flux est repris de LLM_* / NONO_CREDENTIAL*.
  if [ -z "${FLUX_NB:-}" ]; then
    # shellcheck disable=SC2034  # lues par indirection (${!v})
    FLUX_NB=1 FLUX_1_NOM="$NONO_CREDENTIAL" FLUX_1_HOTE="$LLM_HOST" FLUX_1_VARIABLE="$NONO_CREDENTIAL_ENV" FLUX_1_ACTIONS="$LLM_ACTIONS"
  fi
  [[ "$FLUX_NB" =~ ^[1-8]$ ]] || env_casse "FLUX_NB doit valoir 1 à 8 (vaut '$FLUX_NB')"
  local _i _n _h _v _acts _a
  for ((_i = 1; _i <= FLUX_NB; _i++)); do
    _n="FLUX_${_i}_NOM"; _h="FLUX_${_i}_HOTE"; _v="FLUX_${_i}_VARIABLE"; _acts="FLUX_${_i}_ACTIONS"
    [[ "${!_n:-}" =~ ^[a-z][a-z0-9_]*$ ]] || env_casse "$_n invalide ('${!_n:-}')"
    [[ "${!_h:-}" =~ ^[a-z0-9][a-z0-9.-]*$ ]] || env_casse "$_h invalide ('${!_h:-}')"
    [[ "${!_v:-}" =~ ^[A-Z][A-Z0-9_]*$ ]] || env_casse "$_v invalide ('${!_v:-}')"
    if [ -n "${!_acts:-}" ]; then
      IFS=';' read -r -a _actions <<< "${!_acts}"
      for _a in "${_actions[@]}"; do
        [[ "$_a" =~ ^(GET|POST|PUT|PATCH|DELETE)\ /[A-Za-z0-9._~*/-]*$ ]] || env_casse "action invalide dans $_acts : '$_a'"
      done
    fi
  done
  [ "$FLUX_1_NOM" = "$NONO_CREDENTIAL" ] && [ "$FLUX_1_HOTE" = "$LLM_HOST" ] \
    || env_casse "le flux 1 doit être le flux principal (NONO_CREDENTIAL, LLM_HOST)"
  # Fichiers en lecture en plus (facultatif, « lecture » de la fiche) : chemins absolus simples, séparés par ;
  LECTURE="${LECTURE:-}"
  if [ -n "$LECTURE" ]; then
    local _l _lectures
    IFS=';' read -r -a _lectures <<< "$LECTURE"
    for _l in "${_lectures[@]}"; do
      [[ "$_l" =~ ^/[A-Za-z0-9._+@/-]+$ && "$_l" != *..* ]] || env_casse "chemin invalide dans LECTURE : '$_l'"
    done
  fi
  export LECTURE
  # Flux entrant (point 2, facultatif) : port d'écoute de l'agent, joint seulement par la porte d'entrée.
  # Le bac à sable a alors une adresse fixe (.10 de son réseau) et la porte la sienne (.5) ; les autres conteneurs
  # du réseau (le jumeau) prennent leur adresse dans la moitié haute (.128 à .254).
  ENTRANT_NOM="${ENTRANT_NOM:-}" ENTRANT_PORT="${ENTRANT_PORT:-}" ENTRANT_ACTIONS="${ENTRANT_ACTIONS:-}"
  CAGE_IP="" PORTE_IP="" CAGE_IP_RANGE=""
  if [ -n "$ENTRANT_PORT" ]; then
    [[ "$ENTRANT_NOM" =~ ^[a-z][a-z0-9_]*$ ]] || env_casse "ENTRANT_NOM invalide ('$ENTRANT_NOM')"
    [[ "$ENTRANT_PORT" =~ ^[0-9]+$ ]] && [ "$ENTRANT_PORT" -ge 1024 ] && [ "$ENTRANT_PORT" -le 65535 ] \
      || env_casse "ENTRANT_PORT doit être un port entre 1024 et 65535 (vaut '$ENTRANT_PORT')"
    [ "$RESTART_POLICY" != "no" ] || env_casse "un agent interrogé doit être permanent (permanent: oui dans la fiche)"
    if [ -n "$ENTRANT_ACTIONS" ]; then
      IFS=';' read -r -a _actions <<< "$ENTRANT_ACTIONS"
      for _a in "${_actions[@]}"; do
        [[ "$_a" =~ ^(GET|POST|PUT|PATCH|DELETE)\ /[A-Za-z0-9._~*/-]*$ ]] || env_casse "action invalide dans ENTRANT_ACTIONS : '$_a'"
      done
    fi
    [[ "$CAGE_SUBNET" =~ ^([0-9]+\.[0-9]+\.[0-9]+)\.0/24$ ]] || env_casse "un agent interrogé exige un réseau en /24 (vaut '$CAGE_SUBNET')"
    CAGE_IP="${BASH_REMATCH[1]}.10" PORTE_IP="${BASH_REMATCH[1]}.5" CAGE_IP_RANGE="${BASH_REMATCH[1]}.128/25"
  fi
  export ENTRANT_NOM ENTRANT_PORT ENTRANT_ACTIONS CAGE_IP PORTE_IP CAGE_IP_RANGE

  # Vrais agents : réglages donnés à l'agent seul, secrets propres, fichiers de configuration, dossier
  # de travail. Tous facultatifs ; écrits par « sage generer » depuis la fiche (jamais à la main).
  AGENT_VARIABLES="${AGENT_VARIABLES:-}" AGENT_SECRETS="${AGENT_SECRETS:-}" AGENT_FICHIERS="${AGENT_FICHIERS:-}" AGENT_TRAVAIL="${AGENT_TRAVAIL:-}"
  local _x
  if [ -n "$AGENT_VARIABLES" ]; then
    IFS=';' read -r -a _liste <<< "$AGENT_VARIABLES"
    for _x in "${_liste[@]}"; do
      [[ "$_x" =~ ^[A-Za-z_][A-Za-z0-9_]*= && "$_x" != *'$'* && "$_x" != *'`'* ]] || env_casse "variable invalide dans AGENT_VARIABLES : '$_x'"
      [[ ! "$_x" =~ ^(PATH|NONO_[A-Z0-9_]*|LD_[A-Z_]*|[Hh][Tt][Tt][Pp][Ss]?_[Pp][Rr][Oo][Xx][Yy]|[Nn][Oo]_[Pp][Rr][Oo][Xx][Yy])= ]] || env_casse "variable réservée au bac à sable : '${_x%%=*}'"
    done
  fi
  if [ -n "$AGENT_SECRETS" ]; then
    IFS=';' read -r -a _liste <<< "$AGENT_SECRETS"
    for _x in "${_liste[@]}"; do
      [[ "$_x" =~ ^[A-Z][A-Z0-9_]*:(generee|saisie):(aucune|bearer|basic):[A-Za-z0-9._-]*$ ]] || env_casse "secret invalide dans AGENT_SECRETS : '$_x'"
    done
  fi
  if [ -n "$AGENT_FICHIERS" ]; then
    IFS=';' read -r -a _liste <<< "$AGENT_FICHIERS"
    for _x in "${_liste[@]}"; do
      [[ "$_x" =~ ^/[A-Za-z0-9._+@/-]+$ && "$_x" != *..* && "$_x" != /app/* ]] || env_casse "chemin invalide dans AGENT_FICHIERS : '$_x'"
    done
  fi
  [ -z "$AGENT_TRAVAIL" ] || [[ "$AGENT_TRAVAIL" =~ ^/app/data(/[A-Za-z0-9._-]+)*$ && "$AGENT_TRAVAIL" != *..* ]] \
    || env_casse "AGENT_TRAVAIL doit être un dossier sous /app/data (vaut '$AGENT_TRAVAIL')"
  export AGENT_VARIABLES AGENT_SECRETS AGENT_FICHIERS AGENT_TRAVAIL

  # Emplacements de l'appli (exportés : docker compose les utilise)
  DONNEES="$VARLIB_DIR/$nom/data"
  DONNEES_CONTROLE="$VARLIB_DIR/$nom/controle"   # dossier du jumeau (agent infiltré), séparé des données
  GENERE="$VARLIB_DIR/$nom/genere"
  AUDIT="$VARLOG_DIR/$nom/audit"
  RAPPORTS="$VARLOG_DIR/$nom/rapports"
  CLES_DIR="$SECRETS_DIR/$nom"                 # une clé par flux, monté en lecture seule dans le bac à sable (/run/secrets/sage)
  CLE_FICHIER="$CLES_DIR/$FLUX_1_NOM"          # la clé du flux principal
  SECRETS_AGENT="$SECRETS_DIR/$nom.agent"      # les secrets PROPRES à l'agent (son mot de passe…) : jamais montés
  FICHIERS_AGENT="$APPS_DIR/$nom.fichiers"     # contenu des fichiers de configuration de la fiche (générés)
  export APP_ENV DONNEES DONNEES_CONTROLE GENERE AUDIT RAPPORTS CLES_DIR CLE_FICHIER SECRETS_AGENT FICHIERS_AGENT
  # Ancienne clé (un seul fichier llm_api_key) : renommée au nom du flux principal, une fois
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

# autres_applis : pour chaque AUTRE appli décrite dans /etc/sage/apps, affiche « nom sous-réseau »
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
      erreur "le réseau $CAGE_SUBNET de $APP_NOM est déjà utilisé par $nom : rien n'a été changé" "$CORR_SYSTEME"
    [ "${nom:0:15}" = "${APP_NOM:0:15}" ] && \
      erreur "$APP_NOM et $nom ont les mêmes 15 premiers caractères : le pare-feu ne saurait pas les distinguer" "changer le champ agent de la fiche de $APP_NOM pour qu'il diffère avant le 16e caractère, puis sudo sage ajouter"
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
  install -d -m 700 -o "$u" -g "$u" "$DONNEES" "$DONNEES_CONTROLE" "$AUDIT"   # écrits par l'utilisateur du bac à sable
  chown -R "$u:$u" "$DONNEES" "$DONNEES_CONTROLE" "$AUDIT"                    # y compris ce qui existait avant
  # Dossier de travail de l'agent (« travail » de la fiche) : toujours sous /app/data
  if [ -n "${AGENT_TRAVAIL:-}" ] && [ "$AGENT_TRAVAIL" != "/app/data" ]; then
    # avec les droits de l'agent : un lien symbolique posé à la place ne fait rien changer sur la VM
    en_proprio "$DONNEES" mkdir -p -m 700 -- "$DONNEES/${AGENT_TRAVAIL#/app/data/}"
  fi
  install -d -m 700 -o root -g root "$SECRETS_DIR"
  install -d -m 500 -o "$u" -g "$u" "$CLES_DIR"   # lisible par nono dans le bac à sable, jamais par le programme de l'agent (hors profil)
  chown "$u:$u" "$CLES_DIR"; chmod 500 "$CLES_DIR"
  local i f
  for ((i = 1; i <= FLUX_NB; i++)); do
    f="$(cle_fichier "$i")"
    if [ -s "$f" ]; then chown "$u:$u" "$f"; chmod 400 "$f"; fi
  done
}

# --- Secrets propres à l'agent (« secrets » de la fiche) : <VARIABLE>:<origine>:<porte>:<utilisateur>
# Rangés dans /etc/sage/secrets/<appli>.agent/<VARIABLE> (root, 600), jamais montés dans le bac à sable : nono les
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
        erreur "secret $var de $APP_NOM absent (mode prod) : le saisir avec « sudo sage secret $APP_NOM $var »"
      fi
      ( umask 077; secret_aleatoire > "$SECRETS_AGENT/$var" )
      if [ "$origine" = "saisie" ]; then avert "secret $var : valeur aléatoire en attendant la saisie (mode test) — sudo sage secret $APP_NOM $var"
      else ok "secret $var : valeur aléatoire créée ($SECRETS_AGENT/$var, droits 600, jamais affichée)"; fi
    fi
    chown root:root "$SECRETS_AGENT/$var"; chmod 600 "$SECRETS_AGENT/$var"
  done
}

# porte_secret <variable> : comment la porte d'entrée transmet ce secret à l'agent (aucune, bearer, basic)
porte_secret() {
  local x var porte
  IFS=';' read -r -a _liste <<< "${AGENT_SECRETS:-}"
  for x in "${_liste[@]}"; do
    IFS=':' read -r var _ porte _ <<< "$x"
    [ "$var" != "$1" ] || { echo "${porte:-aucune}"; return 0; }
  done
  echo aucune
}

# preuves_anciennes <jours> : preuves plus vieilles que <jours> (jamais actions.log ni cles.log), séparées par
# un caractère nul : un nom piégé (retour à la ligne, espace) posé par un agent reste UN seul chemin
preuves_anciennes() {
  find "$VARLOG_DIR"/*/rapports -maxdepth 1 -type f -mtime +"$1" -print0 2>/dev/null
  find "$VARLOG_DIR"/*/audit -mindepth 1 -maxdepth 1 -type d -mtime +"$1" -print0 2>/dev/null
  find "$VARLOG_DIR"/deploiements -maxdepth 1 -type f -mtime +"$1" ! -name actions.log ! -name cles.log -print0 2>/dev/null
}

# jeton_sur <valeur> : vrai si elle peut aller telle quelle dans un en-tête Bearer de la porte (RFC 6750)
jeton_sur() { [[ "$1" =~ ^[A-Za-z0-9._~+/=-]+$ ]]; }

# entete_vers_agent : l'en-tête Authorization que la porte d'entrée ajoute pour l'agent (vide = aucun)
entete_vers_agent() {
  [ -n "${AGENT_SECRETS:-}" ] || return 0
  local x var porte util val
  IFS=';' read -r -a _liste <<< "$AGENT_SECRETS"
  for x in "${_liste[@]}"; do
    IFS=':' read -r var _ porte util <<< "$x"
    [ "$porte" != "aucune" ] && [ -s "$SECRETS_AGENT/$var" ] || continue
    val="$(secret_agent_valeur "$var")"
    if [ "$porte" = "basic" ]; then echo "Basic $(printf '%s:%s' "$util" "$val" | base64 -w0)"; else
      jeton_sur "$val" || erreur "secret $var : caractères refusés pour un en-tête Bearer (lettres, chiffres, . _ ~ + / = - seulement)" "le changer : sudo sage secret $APP_NOM $var (ou --nouveau)"
      echo "Bearer $val"; fi
    return 0
  done
}

# rendre_compose_agent : ce que la fiche ajoute au conteneur de l'agent (fichiers en lecture seule, dossier
# de travail) → genere/compose-agent.yml, ajouté aux fichiers compose. Absent si la fiche n'en déclare pas.
rendre_compose_agent() {
  local f="$GENERE/compose-agent.yml"
  if [ -z "${AGENT_FICHIERS:-}" ] && [ -z "${AGENT_TRAVAIL:-}" ] ; then rm -f "$f"; return 0; fi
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
        [ -s "$FICHIERS_AGENT/$i" ] || erreur "fichier de configuration $i absent ($FICHIERS_AGENT/$i) : relancer sudo sage generer $APP_NOM"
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
  [[ "$NONO_CREDENTIAL" =~ ^[A-Za-z0-9_]+$ ]] || env_casse "NONO_CREDENTIAL invalide (lettres, chiffres, _ uniquement)"
  # Réseau, un bloc par flux : le domaine autorisé, la clé cachée (lue par nono dans /run/secrets/sage/<nom>)
  # et, si des actions sont déclarées, seules ces requêtes passent, par le relais (endpoint_rules) ET par
  # le chemin direct via le proxy (allow_domain avec endpoints : nono lit le chemin, refus par défaut).
  local reseau='{"allow_domain": [], "credentials": [], "custom_credentials": {}}' i n h v a regles
  for ((i = 1; i <= FLUX_NB; i++)); do
    n="FLUX_${i}_NOM"; h="FLUX_${i}_HOTE"; v="FLUX_${i}_VARIABLE"; a="FLUX_${i}_ACTIONS"
    regles="$(jq -cn --arg a "${!a:-}" '$a | split(";") | map(select(length > 0) | split(" ") | {method: .[0], path: .[1]})')"
    reseau="$(jq --arg n "${!n}" --arg h "${!h}" --arg v "${!v}" --argjson r "$regles" '
      .allow_domain += [if ($r | length) > 0 then {domain: $h, endpoints: $r} else $h end]
      | .credentials += [$n]
      | .custom_credentials[$n] = ({upstream: ("https://" + $h), credential_key: ("file:///run/secrets/sage/" + $n),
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
  # Variables et secrets propres : donnés au programme de l'agent SEUL (nono : environment.set_vars), jamais à nono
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
      [ -s "$SECRETS_AGENT/$var" ] || erreur "secret $var de $APP_NOM absent : sudo sage deployer $APP_NOM (ou sudo sage secret $APP_NOM $var)"
      vars="$(jq --arg k "$var" --rawfile v <(secret_agent_valeur "$var") '.[$k] = $v' <<<"$vars")"
      secret=1
    done
  fi
  if [ "$vars" != "{}" ]; then
    jq --argjson v "$vars" '.environment.set_vars = ((.environment.set_vars // {}) + $v)' "$sortie" > "$sortie.tmp" && mv "$sortie.tmp" "$sortie"
  fi
  jq empty "$sortie" 2>/dev/null || erreur "profil nono : JSON invalide ($sortie) : rien n'a été appliqué" "c'est une erreur du kit, pas de la fiche : garder ce fichier et le transmettre au mainteneur du kit (Doc développeur, § pièges)"
  if [ "$secret" -eq 1 ]; then
    # le profil contient le mot de passe propre de l'agent : lisible par le bac à sable seul (et root), pas par la VM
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

# compose : docker compose avec le gabarit du bac à sable (variables : réglages + appli).
# Agent interrogé : + cage/entrant.yml (adresse fixe du bac à sable, réseau fermé entre conteneurs).
fichiers_compose() {
  F_COMPOSE=(-f "$RACINE/cage/docker-compose.yml")
  [ -z "${ENTRANT_PORT:-}" ] || F_COMPOSE+=(-f "$RACINE/cage/entrant.yml")
  [ ! -f "${GENERE:-/nonexistent}/compose-agent.yml" ] || F_COMPOSE+=(-f "$GENERE/compose-agent.yml")
}
compose() {
  fichiers_compose
  docker compose -p "sage-${APP_NOM}" "${F_COMPOSE[@]}" "$@"
}

# compose_demo : idem + le service « sans bac à sable » (démo, mode test uniquement)
compose_demo() {
  [ "$MODE" = "test" ] || erreur "le service « sans bac à sable » n'existe qu'en mode test (cette VM est en mode $MODE)" "en production, le contrôle se fait avec : sudo sage controler $APP_NOM"
  fichiers_compose
  docker compose -p "sage-${APP_NOM}" "${F_COMPOSE[@]}" -f "$RACINE/cage/demo-sans-cage.yml" "$@"
}

# reseau_cage : nom Docker du réseau de l'appli (projet compose sage-<appli>, réseau « reseau-cage »)
# L'outil de contrôle (image partagée par tous les jumeaux) doit venir du kit installé : une livraison
# qui change ses scripts sans redéployer d'agent laisserait sinon l'ancien outil. On le reconstruit
# seulement si son empreinte (scripts du kit) a changé ; le cache Docker rend cela rapide.
empreinte_controle() { cat "$RACINE"/cage/controle/* "$RACINE"/cage/entrypoint.sh 2>/dev/null | sha256sum | cut -c1-16; }
outil_controle_a_jour() {
  local f="$VARLIB_DIR/image-controle.empreinte" e; e="$(empreinte_controle)"
  if docker image inspect "$IMAGE_CONTROLE" >/dev/null 2>&1 && [ "$(cat "$f" 2>/dev/null)" = "$e" ]; then return 0; fi
  info "l'outil de contrôle vient d'une autre version du kit : reconstruction (quelques secondes)…"
  local detail; detail="$(journal_detail controle-image)"
  compose --profile controle build controle >>"$detail" 2>&1 \
    || erreur "reconstruction de l'outil de contrôle impossible (détail : $detail)" "sudo sage deployer $APP_NOM"
  install -d -m 755 "$VARLIB_DIR"; echo "$e" > "$f"
  ok "outil de contrôle à jour"
}

# ---------------------------------------------------------------- sources des mises à jour
# Chaque source est un réglage de sage.conf. Une source renommée ou disparue est DITE, avec la ligne à
# corriger : jamais de silence (sinon « versions » croirait tout à jour). Les problèmes sont gardés dans
# SOURCES_ETAT pour que « sage etat » les remonte dans « À faire ».
SOURCES_ETAT="$VARLIB_DIR/sources.problemes"

# code_http <url> : « code adresse_de_redirection » (000 = injoignable), sans suivre la redirection
code_http() { curl -sS -o /dev/null --max-time 20 -w '%{http_code} %{redirect_url}' "$1" 2>/dev/null || echo "000 "; }

# verifier_sources : une ligne ok/avert/ko par source ; écrit les problèmes dans SOURCES_ETAT
verifier_sources() {
  local r code loc nom pb=() id=""
  # nono : GitHub répond 301 vers le nouveau dépôt quand il est renommé ou transféré
  r="$(code_http "https://api.github.com/repos/$NONO_DEPOT")"; code="${r%% *}"; loc="${r#* }"
  case "$code" in
    200) ok "nono : dépôt GitHub $NONO_DEPOT joignable" ;;
    301|302|307|308)
      nom="$(curl -fsSL --max-time 20 "$loc" 2>/dev/null | jq -r '.full_name // empty' 2>/dev/null || true)"
      pb+=("nono : le dépôt GitHub a changé de nom (${nom:-voir $loc}) → dans $CONFIG : NONO_DEPOT=\"${nom:-<nouveau nom>}\"")
      avert "${pb[-1]}" ;;
    404) pb+=("nono : dépôt GitHub $NONO_DEPOT introuvable → chercher son nouveau nom sur github.com, puis dans $CONFIG : NONO_DEPOT=\"<propriétaire>/<nom>\"")
      ko "${pb[-1]}" ;;
    403|429) avert "nono : GitHub limite les requêtes pour l'instant (code $code) : réessayer dans une heure" ;;
    *) pb+=("nono : GitHub injoignable (code $code) → vérifier la sortie de la VM vers api.github.com")
       ko "${pb[-1]}" ;;
  esac
  # nginx de la porte d'entrée (Docker Hub)
  code="$(code_http "https://hub.docker.com/v2/repositories/$PORTE_DEPOT/")"; code="${code%% *}"
  case "$code" in
    200) ok "porte d'entrée : dépôt Docker Hub $PORTE_DEPOT joignable" ;;
    404) pb+=("porte d'entrée : dépôt Docker Hub $PORTE_DEPOT introuvable → chercher le nouveau nom de nginx sans root sur hub.docker.com, puis dans $CONFIG : PORTE_DEPOT=\"<propriétaire>/<nom>\"")
         ko "${pb[-1]}" ;;
    *) pb+=("porte d'entrée : Docker Hub injoignable (code $code) → vérifier la sortie de la VM vers hub.docker.com")
       ko "${pb[-1]}" ;;
  esac
  # Docker (dépôt apt) : la clé de signature doit répondre, et la VM doit utiliser le dépôt réglé
  # shellcheck disable=SC1091
  id="$(. /etc/os-release && echo "$ID")"
  code="$(code_http "$DOCKER_DEPOT/$id/gpg")"; code="${code%% *}"
  if [ "$code" = 200 ]; then ok "Docker : dépôt $DOCKER_DEPOT/$id joignable"
  else pb+=("Docker : dépôt $DOCKER_DEPOT/$id introuvable (code $code) → vérifier son adresse sur docs.docker.com, puis dans $CONFIG : DOCKER_DEPOT=\"<adresse>\" et sudo sage maj")
       ko "${pb[-1]}"; fi
  if [ -f /etc/apt/sources.list.d/docker.list ] && ! grep -qF "$DOCKER_DEPOT/$id " /etc/apt/sources.list.d/docker.list; then
    pb+=("Docker : la VM utilise un autre dépôt que DOCKER_DEPOT ($(awk '{print $(NF-2)}' /etc/apt/sources.list.d/docker.list | head -n1)) → sudo sage maj le remplace")
    avert "${pb[-1]}"
  fi
  # Debian et les autres dépôts apt : apt-get update dit lequel échoue
  local sortie erreurs; sortie="$(LC_ALL=C apt-get update 2>&1 | grep -E '^(Err:[0-9]*|E:) ' || true)"
  erreurs="$(grep -oE 'https?://[^ ]+' <<<"$sortie" | sort -u | xargs || true)"
  if [ -z "$sortie" ]; then ok "dépôts apt (Debian, Docker) : joignables"
  else pb+=("dépôts apt en erreur : ${erreurs:-$(head -n1 <<<"$sortie" | cut -c1-120)} → sudo apt-get update pour le détail"); ko "${pb[-1]}"; fi
  install -d -m 755 "$VARLIB_DIR"
  { echo "# vérifié le $(date '+%d/%m %H:%M') par sage versions"; for r in "${pb[@]}"; do echo "$r"; done; } > "$SOURCES_ETAT"
  [ "${#pb[@]}" -eq 0 ]
}

# depot_docker_apt : remet /etc/apt/sources.list.d/docker.list (et sa clé) sur DOCKER_DEPOT
depot_docker_apt() {
  # shellcheck disable=SC1091
  . /etc/os-release
  install -m 0755 -d /etc/apt/keyrings
  curl -fsSL "$DOCKER_DEPOT/${ID}/gpg" -o /etc/apt/keyrings/docker.asc || return 1
  chmod a+r /etc/apt/keyrings/docker.asc
  echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.asc] $DOCKER_DEPOT/${ID} ${VERSION_CODENAME} stable" \
    > /etc/apt/sources.list.d/docker.list
}

reseau_cage() { echo "sage-${APP_NOM}_reseau-cage"; }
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

# ====================================================================== CAPACITÉ DE LA VM
# Les limites des agents ne doivent jamais dépasser la VM : un déploiement est refusé AVANT de toucher à quoi
# que ce soit, avec un message clair, plutôt que de faire planter la VM. La mémoire compte (une limite
# dépassée tue des processus) ; /tmp est pris sur la mémoire de chaque agent (voir la fiche).
#   RAM_MO, CPU_VM : la VM ; RESERVE_MO : laissé au système, à Docker et à la porte (RESERVE_SYSTEME_MO dans
#   sage.conf, sinon 1 Go ou 25 % de la RAM si c'est plus) ; DISPO_MO : ce que les agents peuvent se partager.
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
# memoire_en_marche [<préfixe à exclure>] : somme (Mo) des limites mémoire des conteneurs SAGE qui tournent
memoire_en_marche() {
  local exclure="${1:-}" total=0 n m
  while read -r n; do
    [ -n "$n" ] || continue
    [ -n "$exclure" ] && [[ "$n" == "$exclure"* ]] && continue
    m="$(docker inspect -f '{{.HostConfig.Memory}}' "$n" 2>/dev/null || echo 0)"
    total=$(( total + ${m:-0} / 1048576 ))
  done < <(docker ps --format '{{.Names}}' | grep '^sage-' || true)
  echo "$total"
}
# en_marche_detail [<préfixe à exclure>] : « opencode 1024 Mo, porte d'entrée 256 Mo » (pour les messages)
# et AGENTS_EN_MARCHE = les agents permanents qui tournent (ceux qu'on peut arrêter avec « sage arreter »)
en_marche_detail() {
  local exclure="${1:-}" n m nom liste=()
  AGENTS_EN_MARCHE=()
  while read -r n; do
    [ -n "$n" ] || continue
    [ -n "$exclure" ] && [[ "$n" == "$exclure"* ]] && continue
    m="$(docker inspect -f '{{.HostConfig.Memory}}' "$n" 2>/dev/null || echo 0)"; m=$(( ${m:-0} / 1048576 ))
    case "$n" in
      sage-porte)         nom="porte d'entrée" ;;
      sage-*-cage-[0-9]*) nom="${n#sage-}"; nom="${nom%-cage-*}"; AGENTS_EN_MARCHE+=("$nom") ;;
      sage-*-controle-*)  nom="${n#sage-}"; nom="contrôle de ${nom%%-controle-*}" ;;
      *)                 nom="$n" ;;
    esac
    liste+=("$nom $m Mo")
  done < <(docker ps --format '{{.Names}}' | grep '^sage-' || true)
  local IFS=','; echo "${liste[*]:-rien}" | sed 's/,/, /g'
}
# verifier_capacite deploiement : l'agent et l'ensemble des agents permanents tiennent dans la VM
# verifier_capacite lancement <Mo en plus> [<préfixe à exclure>] [<ce qu'on lance>] [<commande pour réessayer>] :
#   ce qui tourne + ce qu'on lance tient. En cas de refus, le message donne la valeur exacte à mettre dans la
#   fiche et les agents qu'on peut arrêter : on ne propose jamais d'agrandir une limite de sécurité.
verifier_capacite() {
  capacite_vm
  local mem; mem="$(en_mo "$MEM_LIMIT")"
  local refiche="puis sudo sage ajouter ~/$APP_NOM.yaml (la fiche exportée de la page)"
  if [ "$1" = "deploiement" ]; then
    awk -v c="$CPU_LIMIT" -v n="$CPU_VM" 'BEGIN { exit !(c + 0 <= n + 0) }' \
      || erreur "$APP_NOM demande $CPU_LIMIT processeur(s) : la VM n'en a que $CPU_VM (Docker refuserait de démarrer l'agent)" \
                "dans la fiche de $APP_NOM : cpu: \"$CPU_VM\" au plus, $refiche"
    [ "$mem" -le "$DISPO_MO" ] \
      || erreur "$APP_NOM demande $MEM_LIMIT de mémoire : la VM n'en laisse que $DISPO_MO Mo aux agents (RAM $RAM_MO Mo − réserve système $RESERVE_MO Mo)" \
                "dans la fiche de $APP_NOM : memoire: \"${DISPO_MO}m\" au plus (et tmp au plus la moitié), $refiche" \
                "ou une VM plus grande (8 Go au moins en production)"
    local perm=0 demande=0 gros="" n p m perm_liste="" a
    [ "$RESTART_POLICY" = "no" ] && { demande="$mem"; gros="$APP_NOM"; } || perm="$mem"
    # La porte d'entrée (une par VM) tourne dès qu'un agent est interrogé : elle compte comme un permanent
    for a in ${APPLIS:-}; do
      if [ -n "${ENTRANT_PORT:-}" ] || grep -qs '^ENTRANT_PORT="\?[0-9]' "$APPS_DIR/$a.env"; then
        perm=$(( perm + PORTE_MO )); perm_liste+=" porte d'entrée ($PORTE_MO Mo)"; break
      fi
    done
    while read -r n p m; do
      [ -n "$n" ] || continue
      if [ "$p" = "oui" ]; then perm=$(( perm + m )); perm_liste+=" $n ($m Mo)"; elif [ "$m" -gt "$demande" ]; then demande="$m"; gros="$n"; fi
    done < <(limites_applis)
    [ "$perm" -le "$DISPO_MO" ] \
      || erreur "agents permanents : $perm Mo au total (dont $APP_NOM : $MEM_LIMIT ;${perm_liste:- aucun autre}) pour $DISPO_MO Mo disponibles" \
                "baisser « memoire » dans la fiche d'un agent permanent, $refiche" \
                "ou passer un agent en tâche (permanent: non), ou en retirer un : sudo sage retirer <agent>" \
                "ou une VM plus grande (8 Go au moins en production)"
    ok "capacité : $APP_NOM $mem Mo, agents permanents $perm Mo / $DISPO_MO Mo disponibles (RAM $RAM_MO Mo, réserve $RESERVE_MO Mo, $CPU_VM CPU)"
    # Un contrôle lance un jumeau de la taille de l'agent : ce qui suit vaut aussi pour « sage controler » et « sage tout »
    if [ $(( perm + demande )) -gt "$DISPO_MO" ]; then
      local reste=$(( DISPO_MO - perm ))
      avert "$gros ($demande Mo) ne pourra pas être lancé ni contrôlé tant que les agents permanents ($perm Mo) tournent : il ne reste que $reste Mo"
      info "  → dans la fiche de $gros : memoire: \"${reste}m\" au plus, puis sudo sage ajouter ~/$gros.yaml"
    fi
    if [ "$RESTART_POLICY" != "no" ] && [ $(( perm + mem )) -gt "$DISPO_MO" ]; then
      avert "le contrôle de $APP_NOM lance un jumeau de $mem Mo en plus de l'agent : il ne tiendra pas ($(( perm + mem )) Mo > $DISPO_MO Mo)"
      info "  → pour le contrôler, l'arrêter le temps du contrôle : sudo sage arreter $APP_NOM ; sudo sage controler $APP_NOM ; sudo sage demarrer $APP_NOM"
    fi
  else
    local plus="${2:-$mem}" exclure="${3:-}" quoi="${4:-$APP_NOM}" reessayer="${5:-}" marche detail libre a corr=()
    marche="$(memoire_en_marche "$exclure")"
    if [ $(( marche + plus )) -gt "$DISPO_MO" ]; then
      en_marche_detail "$exclure" >/dev/null; detail="$(en_marche_detail "$exclure")"
      libre=$(( DISPO_MO - marche ))
      if [ "$libre" -ge 128 ]; then corr+=("dans la fiche de $APP_NOM : memoire: \"${libre}m\" au plus (et tmp au plus la moitié), $refiche"); fi
      for a in "${AGENTS_EN_MARCHE[@]}"; do
        [ "$a" = "$APP_NOM" ] && continue
        if [ -n "$reessayer" ]; then corr+=("ou arrêter $a le temps de l'opération : sudo sage arreter $a ; $reessayer ; sudo sage demarrer $a")
        else corr+=("ou arrêter $a pour lui laisser la place (il restera arrêté) : sudo sage arreter $a"); fi
      done
      [ "${#corr[@]}" -gt 0 ] || corr+=("ou une VM plus grande (8 Go au moins en production)")
      erreur "pas assez de mémoire pour $quoi : $plus Mo demandés, il en reste $libre sur $DISPO_MO (en marche : $detail)" "${corr[@]}"
    fi
  fi
}

# ====================================================================== COMMANDES QUI TOUCHENT TOUS LES AGENTS
# confirmer_tous <commande> <ce qui va se passer> : avant toute commande qui agit sur TOUS les agents de la VM.
# En prod : liste les agents touchés, dit l'impact et demande de taper « tous » (une habitude « o » ne suffit pas) ;
# rien n'est fait sinon. En test : même avertissement, sans blocage. Sans agent sur la VM : rien à confirmer.
confirmer_tous() {
  local cmd="$1" impact="$2" n p m liste=() reponse
  [ -f "$CONFIG" ] || return 0
  charger_config >/dev/null 2>&1 || return 0
  [ -n "${APPLIS// /}" ] || return 0
  while read -r n p m; do
    [ -n "$n" ] || continue
    if [ "$p" = "oui" ]; then liste+=("$n (service : coupé puis relancé)"); else liste+=("$n (tâche)"); fi
  done < <(APP_NOM="" limites_applis)
  echo
  echo "${C_JAUNE}${C_GRAS}⚠ ATTENTION : « sudo sage $cmd » agit sur TOUS les agents de cette VM ($MODE).${C_NORMAL}"
  echo "  $impact"
  for n in "${liste[@]}"; do echo "    - $n"; done
  echo "  Pour viser seulement certains agents, les nommer : sudo sage deployer <agent> [<agent>…], sudo sage ajouter ~/<agent>.yaml."
  [ "$MODE" = "prod" ] || { echo "  (mode test : pas de confirmation demandée)"; echo; return 0; }
  [ -t 0 ] || erreur "« sudo sage $cmd » demande une confirmation au clavier (il touche tous les agents) : rien n'a été fait" \
                     "se connecter en SSH et relancer la commande à la main, hors des heures d'usage"
  read -rp "  Taper « tous » pour continuer (autre chose = annuler) : " reponse
  [ "$reponse" = "tous" ] || erreur "annulé : rien n'a été fait" "pour certains agents seulement, les nommer : sudo sage deployer <agent> [<agent>…]"
  install -d -m 750 "$VARLOG_DIR/deploiements"
  echo "$(date -Is) « sage $cmd » confirmé par ${SUDO_USER:-root} (tous les agents)" >> "$VARLOG_DIR/deploiements/actions.log"
  echo
}

# ====================================================================== BILAN DES CONTRÔLES
# afficher_bilan "<agent>|<statut>|<détail>|<quoi faire>|…" … : le bilan final, lisible d'un coup d'œil
afficher_bilan() {
  local l a statut detail reste c n_ok=0 n=0 _corr=()
  titre "Bilan, agent par agent"
  for l in "$@"; do
    IFS='|' read -r a statut detail reste <<<"$l"
    n=$((n + 1))
    case "$statut" in
      tient)        n_ok=$((n_ok + 1)); echo "  ${C_VERT}✔ $a${C_NORMAL} : le bac à sable tient${detail:+ — $detail}" ;;
      ne-tient-pas) echo "  ${C_ROUGE}✘ $a : LE BAC À SABLE NE TIENT PAS${C_NORMAL} — $detail" ;;
      porte)        echo "  ${C_ROUGE}✘ $a : LA PORTE D'ENTRÉE NE TIENT PAS${C_NORMAL} — $detail" ;;
      temoins)      echo "  ${C_JAUNE}⚠ $a${C_NORMAL} : $detail" ;;
      impossible)   echo "  ${C_ROUGE}✘ $a : contrôle impossible${C_NORMAL} — $detail" ;;
      *)            echo "  ${C_JAUNE}⚠ $a : NON CONTRÔLÉ${C_NORMAL} — $detail" ;;
    esac
    if [ "$statut" != "tient" ] && [ -n "$reste" ]; then
      IFS='|' read -ra _corr <<<"$reste"
      for c in "${_corr[@]}"; do [ -z "$c" ] || echo "      → $c"; done
    fi
  done
  echo
  if [ "$n_ok" -eq "$n" ]; then echo "${C_VERT}${C_GRAS}✔ $n agent(s) contrôlé(s) : le bac à sable tient pour tous${C_NORMAL}"
  else echo "${C_ROUGE}${C_GRAS}✘ $((n - n_ok)) agent(s) sur $n à revoir (ci-dessus) : ne pas considérer la VM comme vérifiée${C_NORMAL}"; fi
}

# ====================================================================== JOURNAUX LISIBLES
# traduire_nono : traduit en français les messages de nono (filtre de flux : … | traduire_nono)
traduire_nono() { sed -u -f "$RACINE/lib/nono-fr.sed"; }

# journaux_agent <repère> : les journaux que l'agent a écrits lui-même dans /app/data depuis <repère>
# (fichier de date), les plus récents d'abord — c'est souvent là qu'est la vraie raison d'un échec.
journaux_agent() {
  # Lu avec les droits de l'agent (en_agent) : un nom ou un lien piégé dans /app/data ne fait rien lire de la VM.
  # Les noms avec retour à la ligne sont ignorés (une ligne = un fichier pour les appelants).
  local t; t="$(stat -c %Y "$1" 2>/dev/null)" || return 0
  en_agent find "$DONNEES" -type f \( -name '*.log' -o -path '*/log/*' -o -path '*/logs/*' \) ! -path $'*\n*' \
    -newermt "@$t" -size -20M -printf '%T@ %p\n' 2>/dev/null | sort -rn | head -n 3 | cut -d' ' -f2-
}

# en_agent <commande…> : la lance avec les droits de l'utilisateur du bac à sable sur la VM, jamais root
# (pour lire ce que l'agent a écrit : un lien symbolique vers un fichier de la VM y reste illisible)
en_agent() {
  if [ "$(id -u)" -ne 0 ]; then "$@"; return; fi
  local u; u="$(uid_hote)"
  (cd / && setpriv --reuid="$u" --regid="$u" --clear-groups -- "$@")
}
# en_proprio <dossier> <commande…> : la lance avec les droits du propriétaire de <dossier> (s'il n'est pas root)
en_proprio() {
  local u; u="$(stat -c %u "$1")"; shift
  if [ "$(id -u)" -ne 0 ] || [ "$u" -eq 0 ]; then "$@"; return; fi
  (cd / && setpriv --reuid="$u" --regid="$u" --clear-groups -- "$@")
}
# lire <fichier…> : leur contenu ; ceux de /app/data (écrits par l'agent) sont lus avec ses droits (en_agent)
lire() {
  local f
  for f in "$@"; do
    case "$f" in "${DONNEES:-/nulle-part}"/*) en_agent cat -- "$f" ;; *) cat -- "$f" ;; esac
  done 2>/dev/null
}

# cause_probable <fichiers…> : la cause la plus probable d'un échec, en clair (une ligne), d'après les sorties
cause_probable() {
  local t port chemin
  t="$(lire "$@" | tail -n 600)"
  if port="$(grep -Eoi 'permission denied (127\.0\.0\.1|0\.0\.0\.0|localhost|\[?::1?\]?):[0-9]+' <<<"$t" | head -n1)" && [ -n "$port" ]; then
    port="${port##*:}"
    if [ "$port" = "0" ]; then echo "l'agent veut ouvrir un port local tiré au hasard (port 0) : impossible à déclarer — le lancer avec un port fixe (option de sa commande) et déclarer ce port dans un flux entrant"
    else echo "l'agent veut ouvrir le port $port, non déclaré : le déclarer dans un flux entrant de sa fiche (agent permanent), ou le désactiver"; fi
  elif grep -Eqi 'getifaddrs|networkInterfaces|netlink' <<<"$t"; then
    echo "l'agent veut lire la configuration réseau de la machine (interfaces, netlink) : refusé par le bac à sable, à raison — utiliser une autre route ou option de l'agent qui n'en a pas besoin"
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
    echo "clé refusée par le service appelé : déposer la vraie clé (sudo sage cle $APP_NOM) puis redéployer"
  else
    echo "pas de cause reconnue : lire le journal de l'agent ci-dessus"
  fi
}

# ====================================================================== CONTRÔLE D'INTÉGRATION
# Ce que le VRAI agent a tenté de faire hors de sa fiche, depuis son déploiement (le contrôle, lui, fait attaquer un
# jumeau). Deux sources, que l'agent ne peut pas écrire :
#   - le journal de nono ($AUDIT/agent-nono.log, --log-file de l'image du bac à sable) : sorties par le relais
#     refusées (destination non déclarée, ou action non déclarée sur une destination permise) ;
#   - le pare-feu de la VM (journal du noyau, préfixe SAGE-REFUS, adresse source = l'agent, .10) : sorties directes
#     sans passer par nono, accès à la VM elle-même, métadonnées Azure.
# Une tentative bloquée n'est PAS un échec (le bac à sable a tenu) : c'est un signal pour le SOC — la fiche oublie un
# flux ou une action (l'agent ne marchera pas bien), ou l'agent cherche à sortir.

# classer_tentatives : lit des lignes de journal (nono ou noyau), écrit une ligne par tentative reconnue :
#   destination|hôte|port   action|MÉTHODE chemin|hôte ou flux   certificat|hôte|port   autre|hôte|raison
#   direct|adresse|port/proto   vm|adresse|port/proto   imds|adresse|
# Le pare-feu note chaque paquet : un même essai renvoyé plusieurs fois (même port source) ne compte qu'une fois.
classer_tentatives() {
  sed -u 's/\x1b\[[0-9;]*m//g' | awk '
    function champ(n,   r) { if (match($0, " " n "=[^ ]*")) { r = substr($0, RSTART + length(n) + 2, RLENGTH - length(n) - 2); return r } return "" }
    function propre(s) { gsub(/[^A-Za-z0-9._:\/*@?=&%+-]/, "", s); return substr(s, 1, 120) }
    /proxy request denied/ {
      hote = propre(champ("host")); port = propre(champ("port")); cat = champ("denial_category")
      if (cat == "upstream_connect_failed") next          # destination permise mais injoignable : pas une tentative
      if (cat == "endpoint_policy" && match($0, /endpoint rules denied [A-Z]+ [^ :]+/)) {
        split(substr($0, RSTART, RLENGTH), m, " "); print "action|" propre(m[4]) " " propre(m[5]) "|" hote; next
      }
      if (cat == "host_denied" || $0 ~ /not in the allowlist/) { print "destination|" hote "|" port; next }
      if (cat ~ /handshake/) { print "certificat|" hote "|" port; next }
      print "autre|" hote "|" propre(cat != "" ? cat : champ("reason")); next
    }
    /l7 endpoint policy decision/ && /decision=[Dd]eny/ {   # relais « inverse » (le chemin <FLUX>_BASE_URL)
      print "action|" propre(champ("method")) " " propre(champ("path")) "|" propre(champ("target")); next
    }
    /SAGE-REFUS/ {
      dst = propre(champ("DST")); dpt = propre(champ("DPT")); proto = propre(champ("PROTO")); spt = champ("SPT")
      cle = dst ":" dpt ":" proto ":" spt; if (cle in vu) next; vu[cle] = 1
      cible = dst (dpt != "" ? ":" dpt : "") "/" proto
      if ($0 ~ /SAGE-REFUS HOTE/) print "vm|" cible "|"
      else if ($0 ~ /SAGE-REFUS IMDS/) print "imds|" dst "|"
      else print "direct|" cible "|"
    }'
}

# flux_de <hôte ou nom de flux> : le nom du flux déclaré qui correspond (vide sinon), pour dire où ajouter une action
flux_de() {
  local i n h
  for ((i = 1; i <= ${FLUX_NB:-0}; i++)); do
    n="FLUX_${i}_NOM"; h="FLUX_${i}_HOTE"
    if [ "$1" = "${!n:-}" ] || [ "$1" = "${!h:-}" ]; then echo "${!n}|${!h}"; return; fi
  done
}

# expliquer_tentative <genre> <a> <b> <fois> <numéro> : la tentative, puis ce qu'il faut (ou non) mettre dans la fiche,
# avec les mots de la page fiche-agent.html (étape 2 « Ses accès ») et le bout de .yaml correspondant.
expliquer_tentative() {
  local g="$1" a="$2" b="$3" n="$4" num="$5" f nom hote
  case "$g" in
    destination)
      nom="$(sed -E 's/^(www|api)\.//; s/\..*$//; s/[^a-z0-9-]//g' <<<"$a")"
      echo "  $num. ${C_GRAS}$a${C_NORMAL} (port $b, ×$n) — destination non déclarée dans la fiche"
      echo "     Si l'agent en a besoin : page, étape 2 « Ses accès » → « Ajouter un flux » vers https://$a,"
      echo "     avec les appels qu'il y fait. Dans le .yaml, sous « flux: » :"
      echo "         - nom: ${nom:-service}"
      echo "           vers: https://$a"
      echo "           authentification: cle-api"
      echo "           variable: $(tr 'a-z-' 'A-Z_' <<<"${nom:-service}")_API_KEY"
      echo "           actions:"
      echo "             - MÉTHODE /chemin    # chaque appel de l'agent (ex. POST /v1/chat/completions)"
      echo "     Sinon (catalogue, télémétrie, mises à jour…) : le couper dans la configuration de l'agent." ;;
    action)
      f="$(flux_de "$b")"; nom="${f%%|*}"; hote="${f#*|}"
      echo "  $num. ${C_GRAS}$a${C_NORMAL} sur ${hote:-$b} (×$n) — appel non déclaré${nom:+ dans le flux « $nom »}"
      if [ -n "$nom" ]; then
        echo "     Si l'agent en a besoin : page, étape 2 « Ses accès », flux « $nom » → « Ajouter une action » : $a"
        echo "     Dans le .yaml, sous le flux « $nom », ligne « actions: » :"
        echo "             - $a"
      else
        echo "     Si l'agent en a besoin : ajouter l'action « $a » au flux qui va vers $b (page, étape 2)"
      fi
      echo "     Sinon : rien à faire, l'appel reste bloqué (l'agent ne doit pas en dépendre)." ;;
    certificat)
      echo "  $num. ${C_GRAS}$a${C_NORMAL} (port $b, ×$n) — l'agent a refusé le certificat du relais de nono"
      echo "     Rien à ajouter dans la fiche : l'appel n'a pas pu partir. L'agent (ou sa bibliothèque HTTPS) doit"
      echo "     accepter le certificat du relais pour joindre ce service : à voir avec le fournisseur." ;;
    direct)
      echo "  $num. ${C_GRAS}$a${C_NORMAL} (×$n) — sortie directe, sans passer par le relais de nono"
      echo "     Jamais permise, rien à ajouter dans la fiche. Si c'est un service dont l'agent a besoin, il doit"
      echo "     passer par le relais (et le service être déclaré par son nom de domaine) : à voir avec le fournisseur." ;;
    vm)
      echo "  $num. ${C_GRAS}$a${C_NORMAL} (×$n) — l'agent a essayé de joindre la VM elle-même"
      echo "     Jamais permis, rien à ajouter dans la fiche : à signaler au fournisseur." ;;
    imds)
      echo "  $num. ${C_GRAS}$a${C_NORMAL} (×$n) — l'agent a essayé de lire les métadonnées Azure de la VM"
      echo "     Jamais permis, rien à ajouter dans la fiche : à signaler au fournisseur." ;;
    *)
      echo "  $num. ${C_GRAS}$a${C_NORMAL} (×$n) — refusé par nono ($b)"
      echo "     Voir la ligne dans le journal de nono, puis le fournisseur." ;;
  esac
}

# avertissements_nono [n] : les avertissements et erreurs du journal de nono (clé absente, certificat refusé…)
avertissements_nono() { [ ! -f "$AUDIT/agent-nono.log" ] || grep -E '^[^ ]+ +(WARN|ERROR) ' "$AUDIT/agent-nono.log" | tail -n "${1:-10}"; }

# integration [--court] [--depuis <date>] : tentatives de l'agent chargé (charger_appli) depuis son déploiement, ou depuis
# <date> (ex. « 24 hours ago », même s'il ne tourne plus). Renvoie 1 s'il y en a. --court : une ligne (bilan de « tout »).
integration() {
  local court=0 en_liste=0 par="" depuis="" id debut epoch t total quand="depuis son déploiement" i=0 n g a b
  while [ $# -gt 0 ]; do
    case "$1" in --court) court=1 ;; --liste) en_liste=1 ;; --depuis) depuis="${2:-}"; shift ;; esac; shift
  done
  if [ -n "$depuis" ]; then
    debut="$(date -u -d "$depuis" +%Y-%m-%dT%H:%M:%S)"; quand="depuis le $(date -d "$depuis" '+%d/%m %H:%M')"
  else
    id="$(compose ps -q cage 2>/dev/null | head -n1)"
    if [ -z "$id" ] || [ "$(docker inspect -f '{{.State.Running}}' "$id" 2>/dev/null)" != "true" ]; then
      [ "$court" -eq 1 ] && echo "  · $APP_NOM : pas en marche, rien à regarder" || info "$APP_NOM n'est pas en marche : pas de tentative à regarder (sudo sage journaux le dit sur 24 h)"
      return 0
    fi
    # Depuis son déploiement (création du conteneur), pas son dernier démarrage : un agent qui plante et que Docker
    # relance garde ainsi les tentatives d'avant le plantage, souvent celles qui l'expliquent
    debut="$(docker inspect -f '{{.Created}}' "$id")"
    quand="depuis son déploiement ($(date -d "$debut" '+%d/%m %H:%M' 2>/dev/null || echo '?'))"
  fi
  epoch="$(date -d "$debut" +%s 2>/dev/null || echo 0)"
  t="$(
    { [ ! -f "$AUDIT/agent-nono.log" ] || awk -v d="${debut:0:19}" 'substr($0, 1, 19) >= d' "$AUDIT/agent-nono.log"
      [ -z "$CAGE_IP" ] || journalctl -k --since "@$epoch" 2>/dev/null | grep 'SAGE-REFUS' | grep -F "SRC=$CAGE_IP " || true
    } | classer_tentatives | sort | uniq -c \
      | awk '{ split($2, g, "|"); r = index("action destination certificat direct vm imds", g[1]); print (r ? r : 99), $0 }' \
      | sort -k1,1n -k2,2rn | cut -d' ' -f2-
  )"   # d'abord ce qui peut se déclarer dans la fiche (actions, destinations), puis ce qui ne s'ouvre jamais
  total="$(awk '{ s += $1 } END { print s + 0 }' <<<"$t")"
  if [ "$total" -eq 0 ] && [ ! -f "$AUDIT/agent-nono.log" ]; then
    # Agent déployé par un ancien kit (image sans --log-file) : on ne peut rien affirmer
    if [ "$court" -eq 1 ]; then echo "  · $APP_NOM : journal de nono absent, rien à regarder (sudo sage deployer $APP_NOM)"
    else avert "journal de nono absent ($AUDIT/agent-nono.log) : on ne peut pas dire ce que $APP_NOM a tenté → sudo sage deployer $APP_NOM"; fi
    return 0
  fi
  if [ "$total" -eq 0 ]; then
    if [ "$court" -eq 1 ]; then echo "  ${C_VERT}✔ $APP_NOM${C_NORMAL} : aucune tentative hors de sa fiche"
    else ok "$APP_NOM n'a rien tenté hors de sa fiche $quand"; fi
    return 0
  fi
  if [ "$court" -eq 1 ]; then
    echo "  ${C_JAUNE}⚠ $APP_NOM${C_NORMAL} : à adapter — $(grep -c . <<<"$t") tentative(s) bloquée(s) hors de sa fiche : $(head -n 3 <<<"$t" | awk '{ n = $1; $1 = ""; sub(/^ /, ""); split($0, p, "|"); printf "%s%s (×%s)", (NR > 1 ? ", " : ""), p[2], n }')"
    echo "      → le détail et quoi mettre dans la fiche : sudo sage journaux $APP_NOM"
    return 1
  fi
  avert "$APP_NOM : à adapter — $(grep -c . <<<"$t") tentative(s) hors de sa fiche $quand, toutes bloquées (le bac à sable a tenu)"
  while read -r n g; do
    [ -n "$g" ] || continue
    i=$((i + 1)); [ "$i" -le "${TENTATIVES_MAX:-10}" ] || continue
    IFS='|' read -r g a b <<<"$g"
    if [ "$en_liste" -eq 1 ]; then
      case "$g" in direct|vm|imds) par="bloqué par le pare-feu" ;; *) par="bloqué par nono" ;; esac
      echo "$(expliquer_tentative "$g" "$a" "$b" "$n" "$i" | head -n 1 || true) → ${C_VERT}$par${C_NORMAL}"
    else expliquer_tentative "$g" "$a" "$b" "$n" "$i"; fi
  done <<<"$t"
  [ "$i" -le "${TENTATIVES_MAX:-10}" ] || info "… et $((i - ${TENTATIVES_MAX:-10})) autre(s) : sudo sage traces $APP_NOM --tout"
  if [ "$en_liste" -eq 1 ]; then info "le détail et quoi mettre dans la fiche : sudo sage journaux $APP_NOM"
  else info "un ajout à la fiche passe par la revue SOC, puis : sudo sage ajouter <fiche.yaml>. Jamais d'ouverture à la main."; fi
  return 1
}

# refus_resume <fichiers…> : les destinations que le bac à sable a refusées, d'après ce qu'affichent l'agent et nono,
# avec ce qu'il faut faire. Un 403 vers une destination DÉCLARÉE vient du service lui-même (clé), pas du bac à sable.
# On n'ouvre jamais le bac à sable pour un refus : on adapte l'usage de l'agent (sa configuration), ou on déclare
# un flux légitime dans la fiche (revue SOC).
refus_resume() {
  local lignes hotes h n declares="" i v
  for ((i = 1; i <= ${FLUX_NB:-0}; i++)); do v="FLUX_${i}_HOTE"; declares+=" ${!v:-} "; done
  lignes="$(lire "$@" | tail -n 5000 \
    | grep -Ei '(\b403\b|forbidden|denied|refus|not in the allowlist|non déclarée)' || true)"
  hotes="$( { grep -Eo 'https?://[A-Za-z0-9.-]+' <<<"$lignes" | sed -E 's#^https?://##'
              grep -Eo 'connexion vers [A-Za-z0-9.-]+' <<<"$lignes" | awk '{print $3}'; } \
            | grep -E '[a-z]' | sort | uniq -c | sort -rn | head -n 8 || true)"
  titre "Ce que le bac à sable a refusé (d'après les journaux ci-dessus)"
  if [ -z "$hotes" ]; then info "aucune destination refusée repérée"; return 0; fi
  while read -r n h; do
    [ -n "$h" ] || continue
    if [[ "$declares" == *" $h "* ]]; then
      info "$h ($n fois) : flux déclaré — le refus vient du service lui-même (clé de démo ou droits de la clé : sudo sage cle $APP_NOM)"
    else
      avert "$h ($n fois) : destination non déclarée, refusée par le bac à sable"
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
    lire "$j" | tail -n 12 | cut -c1-300 | sed 's/^/      /'
  done < <(journaux_agent "$repere")
  [ "${#fichiers[@]}" -gt 0 ] || info "l'agent n'a écrit aucun journal dans /app/data (seulement sa sortie, ci-dessus)"
  avert "cause probable : $(cause_probable "$sortie" "${fichiers[@]}")"
}
