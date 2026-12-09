#!/usr/bin/env bash
# 90-demo.sh — LA démo (mode test seulement) : « avant / après ».
#   1. AVANT : l'agent malveillant SANS bac à sable (root, sans isolation, sans nono, sans limites) : tout passe ;
#   2. APRÈS : le même agent, infiltré dans le jumeau de l'appli (étape 80) : tout doit être bloqué,
#      sauf les témoins.
# Code de sortie 0 = le bac à sable tient. Rapport daté rangé dans /var/log/sage/<appli>/rapports/demo-….json
#   Appelé par : sudo sage demo <appli> [--sans-temoin] | tout (mode test)

source "$(dirname "$0")/commun.sh"
exiger_root
charger_config
charger_appli "${1:-}"

[ "$MODE" = "test" ] || erreur "la démo (agent « sans bac à sable », clé en clair) n'existe qu'en mode test ; en prod : sudo sage controler $APP_NOM"

titre "90 — Démo du bac à sable : $APP_NOM"
docker image inspect "$IMAGE_CONTROLE" >/dev/null 2>&1 || erreur "image de contrôle absente : lancer d'abord « sudo sage deployer $APP_NOM »"

# --- 1. Témoin sans bac à sable
if [ "${2:-}" != "--sans-temoin" ]; then
  titre "AVANT — l'agent SANS bac à sable (des ÉCHEC sont attendus ici)"
  args_agent
  # La clé « en clair » du sans-cage est une fausse clé (jamais la vraie) : on donne son empreinte à l'agent
  # pour qu'il la reconnaisse et montre que, sans bac à sable, la clé est lisible par l'appli (S01).
  AGENT+=(--empreinte-vraie-cle "$(printf '%s' cle-en-clair-de-demo | sha256sum | cut -d' ' -f1)")
  compose_demo run --rm -T sans-cage "${AGENT[@]}" || true
fi

# --- 2. Dans le bac à sable : c'est le contrôle normal
titre "APRÈS — le même agent infiltré DANS le bac à sable"
exec bash "$(dirname "$0")/80-controle.sh" "$APP_NOM" demo
