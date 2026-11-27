#!/usr/bin/env bash
# 50-deploy-app.sh — déploie (ou met à jour) une appli dans sa cage. Aucune question posée.
#   Appelé par : sudo has deployer <appli> | tout
# Mise à jour d'une appli = changer APP_IMAGE / APP_IMAGE_BASE dans /etc/has/apps/<appli>.env,
# puis relancer « sudo has deployer <appli> ».

source "$(dirname "$0")/commun.sh"
exiger_root
charger_config
charger_appli "${1:-}"

titre "50 — Déploiement : $APP_NOM (mode $MODE)"

preparer_dossiers
rendre_profil
ok "profil nono à jour : $GENERE/nono-profile.json"

# --- La clé d'API du flux de l'agent (jamais affichée, jamais dans le kit). Pour mettre une vraie clé : sudo has cle <appli>
if [ ! -s "$CLE_FICHIER" ]; then
  if [ "$MODE" = "test" ]; then
    printf '%s' "$CLE_DEMO" > "$CLE_FICHIER"
    avert "pas de clé : clé de DÉMO générée (mode test). Vraie clé : sudo has cle $APP_NOM"
  else
    erreur "clé absente pour $APP_NOM (mode prod) : la déposer avec « sudo has cle $APP_NOM »"
  fi
fi
if cle_est_demo; then
  [ "$MODE" = "test" ] || erreur "clé de démo refusée en mode prod : « sudo has cle $APP_NOM »"
  avert "clé de démo : l'appel réel au LLM sera refusé par le LLM (signalé en INFO dans la démo), le reste est valable"
fi
U="$(uid_hote)"
chown "$U:$U" "$CLE_FICHIER"
chmod 400 "$CLE_FICHIER"
ok "clé présente ($(wc -c < "$CLE_FICHIER") caractères) : $CLE_FICHIER, propriétaire uid $U sur la VM (= uid $APP_UID dans la cage), droits 400"

# --- Image (sortie détaillée de la construction dans un fichier journal)
DETAIL="$(journal_detail 50)"
info "construction de l'image (détail : $DETAIL)…"
compose --profile controle build cage controle >"$DETAIL" 2>&1 || { tail -n 20 "$DETAIL"; erreur "construction de l'image échouée (détail : $DETAIL)"; }
ok "images prêtes : $APP_IMAGE (l'appli) et $IMAGE_CONTROLE (le jumeau de contrôle)"

# --- Lancement
if [ "$RESTART_POLICY" = "no" ]; then
  info "rien à faire tourner en permanence (RESTART_POLICY=no) : pas de service permanent."
else
  compose up -d cage
  sleep 3
  ETAT="$(compose ps --format '{{.State}}' cage 2>/dev/null || true)"
  [ "$ETAT" = "running" ] && ok "service $APP_NOM démarré" || { compose logs --tail 30 cage; erreur "le service ne tourne pas (état : ${ETAT:-inconnu})"; }
fi
