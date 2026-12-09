#!/usr/bin/env bash
# 00-prereqs.sh — vérifie que la VM est prête AVANT toute installation.
# Ne modifie rien. Fait TOUS les contrôles, puis s'arrête en erreur (code 1) s'il en manque un.
#   Appelé par : sudo sage verifier | installer | tout

source "$(dirname "$0")/commun.sh"
exiger_root
charger_config

ECHECS=0
echec() { ko "$*"; ECHECS=$((ECHECS + 1)); }

titre "00 — Prérequis de la VM"
info "version du kit : $(cat "$RACINE/VERSION" 2>/dev/null || echo inconnue) — mode : $MODE"

# --- Emplacement du kit (le service du pare-feu et la commande sage pointent vers ce dossier fixe)
if [ "$RACINE" = "$RACINE_ATTENDUE" ]; then
  ok "kit installé dans $RACINE_ATTENDUE"
else
  echec "kit dans $RACINE au lieu de $RACINE_ATTENDUE (voir le tutoriel : dézipper dans /opt)"
fi

# --- Système
. /etc/os-release
if [[ " $OS_SUPPORTES " == *" $ID:$VERSION_ID "* ]]; then
  ok "OS : $PRETTY_NAME"
else
  echec "OS : $PRETTY_NAME (acceptés : $OS_SUPPORTES)"
fi

ARCH="$(uname -m)"
[ "$ARCH" = "x86_64" ] && ok "architecture : $ARCH" || echec "architecture : $ARCH (paquets prévus pour x86_64)"

NOYAU="$(uname -r | cut -d- -f1)"
if version_ge "$NOYAU" "$NOYAU_MIN"; then ok "noyau : $NOYAU (≥ $NOYAU_MIN)"; else echec "noyau : $NOYAU (< $NOYAU_MIN, nono ne pourra pas filtrer le réseau)"; fi

# --- Mécanismes de sécurité du noyau
if grep -qw landlock /sys/kernel/security/lsm 2>/dev/null; then
  ok "Landlock actif ($(cat /sys/kernel/security/lsm))"
else
  echec "Landlock absent de /sys/kernel/security/lsm (nono ne fonctionnera pas)"
fi

USERNS="$(cat /proc/sys/user/max_user_namespaces 2>/dev/null || echo 0)"
[ "$USERNS" -gt 0 ] && ok "user namespaces activés (max = $USERNS)" || echec "user namespaces désactivés (l'isolation des conteneurs en a besoin)"

if [ "$(stat -fc %T /sys/fs/cgroup)" = "cgroup2fs" ]; then ok "cgroups v2"; else echec "cgroups v2 non actifs"; fi

if grep -q '^Seccomp:' /proc/self/status; then
  ok "seccomp disponible"
else
  echec "seccomp indisponible"
fi

# --- Ressources
RAM_MO=$(( $(awk '/MemTotal/{print $2}' /proc/meminfo) / 1024 ))
RAM_GO=$(( (RAM_MO + 512) / 1024 ))
# arrondi au Go le plus proche : une VM "4 Go" annonce ~3,8 Go au système, on compare la valeur affichée
[ "$RAM_GO" -ge "$RAM_MIN_GO" ] && ok "RAM : ~${RAM_GO} Go" || echec "RAM : ~${RAM_GO} Go (min $RAM_MIN_GO)"

CPU=$(nproc)
[ "$CPU" -ge "$CPU_MIN" ] && ok "CPU : $CPU" || echec "CPU : $CPU (min $CPU_MIN)"

DISQUE_GO=$(df -BG --output=avail / | tail -1 | tr -dc '0-9')
[ "$DISQUE_GO" -ge "$DISQUE_LIBRE_MIN_GO" ] && ok "disque libre sur / : ${DISQUE_GO} Go" || echec "disque libre : ${DISQUE_GO} Go (min $DISQUE_LIBRE_MIN_GO)"

# --- Conflits
if command -v snap >/dev/null && snap list docker >/dev/null 2>&1; then
  echec "Docker installé en snap : incompatible avec le kit (sudo snap remove docker)"
else
  ok "pas de Docker snap"
fi

# RÈGLE n°1 : la mise en place de l'isolation (étape 20) exige qu'il n'existe AUCUN
# conteneur Docker, même arrêté. On le vérifie dès le début, tant qu'elle n'est pas en place.
if command -v docker >/dev/null && isolation_active; then
  ok "isolation des conteneurs déjà en place (la règle « aucun conteneur » ne s'applique plus)"
elif command -v docker >/dev/null && [ -n "$(docker ps -aq 2>/dev/null)" ]; then
  echec "des conteneurs Docker existent (même arrêtés) : la mise en place de l'isolation (étape 20) les refusera"
  docker ps -a --format '        {{.Names}}  [{{.Image}}]  {{.Status}}'
  info "les sauvegarder si besoin (docker commit), puis les supprimer (docker rm) : voir le guide, règle n°1"
else
  ok "aucun conteneur Docker existant (prêt pour l'isolation)"
fi

# --- Horloge (indispensable pour des journaux d'audit fiables)
if [ "$(timedatectl show -p NTPSynchronized --value 2>/dev/null)" = "yes" ]; then
  ok "horloge synchronisée (NTP)"
else
  avert "horloge non synchronisée : les horodatages d'audit seront moins fiables"
fi

# --- Réseau sortant nécessaire à l'installation
for url in $SORTIES_REQUISES; do
  code=$(curl -sS -o /dev/null -m 8 -w '%{http_code}' -I "$url" 2>/dev/null || true)
  if [ -n "$code" ] && [ "$code" != "000" ]; then ok "sortie vers $url (HTTP $code)"; else echec "sortie vers $url impossible (NSG / NAT / proxy ?)"; fi
done

# --- Exposition de la VM (lecture IMDS depuis l'hôte, informatif)
PUB=$(curl -s -m 3 -H 'Metadata: true' \
  'http://169.254.169.254/metadata/instance/network/interface?api-version=2021-02-01' 2>/dev/null \
  | grep -o '"publicIpAddress":"[^"]*"' | cut -d'"' -f4 | grep -v '^$' || true)
if [ -n "$PUB" ]; then avert "la VM a une IP publique ($PUB) : préférer un accès via Bastion"; else info "IP publique non remontée par Azure (IMDS) : vérifier dans le portail"; fi

# --- Bilan
echo
if [ "$ECHECS" -eq 0 ]; then
  echo "${C_VERT}${C_GRAS}Prérequis OK : on peut installer.${C_NORMAL}"
else
  echo "${C_ROUGE}${C_GRAS}$ECHECS prérequis manquant(s) : corriger avant de continuer.${C_NORMAL}"
  exit 1
fi
