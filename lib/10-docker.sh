#!/usr/bin/env bash
# 10-docker.sh — installe Docker Engine + compose depuis le dépôt officiel.
# Idempotent : ne réinstalle pas si déjà présent à la bonne version.
#   Appelé par : sudo sage installer | tout

source "$(dirname "$0")/commun.sh"
exiger_root
charger_config

titre "10 — Docker"

if command -v docker >/dev/null && docker compose version >/dev/null 2>&1 \
   && { [ -z "$DOCKER_VERSION" ] || dpkg -s docker-ce 2>/dev/null | grep -q "Version: $DOCKER_VERSION"; }; then
  ok "Docker déjà installé : $(docker --version)"
else
  info "installation des outils de base (ca-certificates, curl, jq, python3-yaml)"
  apt-get update -qq
  apt-get install -y -qq ca-certificates curl jq python3-yaml >/dev/null

  info "ajout du dépôt officiel Docker"
  install -m 0755 -d /etc/apt/keyrings
  . /etc/os-release   # ID = debian ou ubuntu → bon dépôt Docker
  curl -fsSL "https://download.docker.com/linux/${ID}/gpg" -o /etc/apt/keyrings/docker.asc
  chmod a+r /etc/apt/keyrings/docker.asc
  echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/${ID} ${VERSION_CODENAME} stable" \
    > /etc/apt/sources.list.d/docker.list
  apt-get update -qq

  PAQUETS="docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin"
  if [ -n "$DOCKER_VERSION" ]; then
    PAQUETS="docker-ce=$DOCKER_VERSION docker-ce-cli=$DOCKER_VERSION containerd.io docker-buildx-plugin docker-compose-plugin"
  fi
  info "installation : $PAQUETS"
  # shellcheck disable=SC2086
  apt-get install -y -qq $PAQUETS >/dev/null
  systemctl enable --now docker >/dev/null 2>&1
  ok "Docker installé : $(docker --version)"
fi

# jq est aussi requis par l'étape 20 (modification de daemon.json)
command -v jq >/dev/null || apt-get install -y -qq jq >/dev/null
# python3-yaml : lecture des fiches d'agent (sage generer)
python3 -c 'import yaml' 2>/dev/null || apt-get install -y -qq python3-yaml >/dev/null

# --- Vérifications
systemctl is-active --quiet docker && ok "service docker actif" || erreur "le service Docker ne tourne pas" "sudo systemctl restart docker ; puis relancer" "si besoin, la cause : sudo journalctl -u docker -n 50"
ok "compose : $(docker compose version --short)"
docker run --rm hello-world >/dev/null 2>&1 && ok "test hello-world réussi" || erreur "Docker est installé mais ne lance pas de conteneur (hello-world a échoué)" "vérifier l'accès de la VM à Docker Hub, puis relancer" "la cause : sudo journalctl -u docker -n 50"

# Rappel sécurité : personne dans le groupe docker (= root de la VM)
MEMBRES="$(getent group docker | cut -d: -f4)"
if [ -n "$MEMBRES" ]; then avert "membres du groupe docker (= root de la VM) : $MEMBRES"; else ok "groupe docker vide (accès via sudo uniquement)"; fi
