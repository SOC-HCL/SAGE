#!/usr/bin/env bash
# 20-isolation.sh — configure Docker pour le bac à sable :
#   - userns-remap      : le root d'un conteneur n'est PAS le root de la VM (identifiants décalés)
#   - no-new-privileges : aucun conteneur ne peut gagner de droits en cours de route
#   - containerd-snapshotter=false : stockage classique des images, obligatoire avec
#                         userns-remap (le stockage containerd de Docker 29 ne le prend pas en charge)
#   - rotation des journaux : les sorties des conteneurs ne peuvent plus remplir le disque
#                         (par défaut, Docker ne fait jamais tourner ses journaux)
# Puis fait la preuve « root du conteneur ≠ root de la VM ».
#
# Idempotent : si la configuration est déjà la bonne, ne touche à rien (pas de redémarrage).
#
# RÈGLE n°1 : ACTIVER l'isolation exige qu'il n'existe AUCUN conteneur (même arrêté) ;
# les images existantes deviennent invisibles (reconstruites par « sage deployer »).
# Ajouter seulement la rotation des journaux sur une VM déjà isolée n'est pas concerné.
#
#   Appelé par : sudo sage installer | tout

source "$(dirname "$0")/commun.sh"
exiger_root
charger_config

titre "20 — Isolation des conteneurs (userns-remap) et journaux Docker"

CONF=/etc/docker/daemon.json
mkdir -p /etc/docker
[ -s "$CONF" ] || echo '{}' > "$CONF"

# Configuration voulue, fusionnée avec l'existant (on ne perd aucun autre réglage)
VOULU="$(jq --arg remap "$USERNS_REMAP" --arg taille "$DOCKER_LOG_TAILLE" --arg nb "$DOCKER_LOG_FICHIERS" '
      .["userns-remap"] = $remap
    | .["no-new-privileges"] = true
    | .features = ((.features // {}) + {"containerd-snapshotter": false})
    | .["log-driver"] = "json-file"
    | .["log-opts"] = ((.["log-opts"] // {}) + {"max-size": $taille, "max-file": $nb})
  ' "$CONF")" || erreur "$CONF illisible (JSON invalide ?) : rien n'a été changé" "vérifier le fichier : sudo jq . $CONF ; s'il a été modifié à la main, remettre la version précédente puis relancer"

REDEMARRE=non
if [ "$(jq -S . "$CONF")" = "$(jq -S . <<<"$VOULU")" ] && isolation_active; then
  ok "configuration de Docker déjà à jour (isolation, no-new-privileges, rotation des journaux)"
else
  # Règle n°1 : seulement si l'isolation n'est pas encore active
  if ! isolation_active; then
    CONTENEURS="$(docker ps -a --format '{{.Names}} ({{.Status}})')"
    if [ -n "$CONTENEURS" ]; then
      ko "il ne doit exister AUCUN conteneur, même arrêté, avant d'activer l'isolation. Présents :"
      echo "$CONTENEURS" | sed 's/^/        /'
      info "les sauvegarder si besoin (docker commit), puis les supprimer (docker rm) : voir le guide, règle n°1"
      exit 1
    fi
  fi

  cp "$CONF" "$CONF.avant-sage-$(date +%Y%m%d-%H%M%S)"
  printf '%s\n' "$VOULU" > "$CONF"
  ok "Docker configuré : userns-remap=$USERNS_REMAP, no-new-privileges, stockage classique, journaux ${DOCKER_LOG_TAILLE} × ${DOCKER_LOG_FICHIERS} fichiers"
  info "copie de l'ancienne configuration : $CONF.avant-sage-*"

  info "redémarrage de Docker (le réglage ne s'applique qu'au redémarrage)…"
  systemctl restart docker
  REDEMARRE=oui
  for _ in $(seq 1 30); do docker info >/dev/null 2>&1 && break; sleep 1; done
  isolation_active || erreur "Docker ne signale pas l'isolation userns après redémarrage : aucun agent ne doit être déployé ainsi" "la cause : sudo journalctl -u docker -n 50" "$CORR_SYSTEME"
fi

# --- Vérifications
systemctl is-active --quiet docker && ok "service docker actif" || erreur "le service Docker ne tourne pas" "sudo systemctl restart docker ; puis relancer" "si besoin, la cause : sudo journalctl -u docker -n 50"
ok "stockage des images : $(docker info --format '{{.Driver}}')"
[ "$(jq -r '.["no-new-privileges"]' "$CONF")" = "true" ] && ok "no-new-privileges imposé à tous les conteneurs" \
  || avert "no-new-privileges absent de $CONF"
ok "rotation des journaux : $(jq -r '.["log-opts"]["max-size"] + " × " + .["log-opts"]["max-file"]' "$CONF") fichiers par conteneur (nouveaux conteneurs)"
ok "plage d'identifiants réservée aux conteneurs sur la VM : à partir de $(plage_userns) (utilisateur dockremap)"

# --- Preuve : root du conteneur ≠ root de la VM (petite image alpine)
docker image inspect alpine >/dev/null 2>&1 || docker pull -q alpine >/dev/null || erreur "téléchargement de l'image alpine impossible (elle sert à vérifier l'isolation)" "vérifier l'accès de la VM à Docker Hub, puis relancer"
MAP="$(docker run --rm alpine cat /proc/self/uid_map | awk '{print $2; exit}')"
if [ "$MAP" != "0" ]; then
  ok "PREUVE : uid 0 (root) d'un conteneur = uid $MAP sur la VM (sans droits)"
else
  erreur "uid 0 du conteneur = uid 0 de la VM : l'isolation ne fonctionne pas, aucun agent ne doit être déployé" "redémarrer Docker (sudo systemctl restart docker) puis relancer" "$CORR_SYSTEME"
fi
TEMOIN="$(docker run --rm --userns=host alpine cat /proc/self/uid_map | awk '{print $2; exit}')"
info "pour comparaison, un conteneur lancé SANS isolation (--userns=host) : uid 0 = uid $TEMOIN sur la VM"

if [ "$REDEMARRE" = oui ]; then
  avert "Docker a redémarré : redéployer les applis (sudo sage deployer) pour reconstruire images et pare-feu"
fi
