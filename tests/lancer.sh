#!/bin/bash
# tests/lancer.sh — à lancer avant chaque livraison du kit, sur un poste de développement (pas besoin de Docker
# ni de root). Il faut : bash, python3 avec le module yaml, node (pour la page) ; shellcheck s'il est installé.
#   bash tests/lancer.sh
set -uo pipefail
export PYTHONDONTWRITEBYTECODE=1   # pas de __pycache__ dans le kit livré
ICI="$(cd "$(dirname "$0")" && pwd)"; KIT="$(cd "$ICI/.." && pwd)"
echecs=0
etape() { echo; echo "== $1"; }
compter() { if [ "$1" -ne 0 ]; then echecs=$((echecs + 1)); echo "   → ÉCHEC"; fi; }

etape "Syntaxe bash (sage, lib/*.sh, cage/*.sh)"
for f in "$KIT/sage" "$KIT"/lib/*.sh "$KIT"/cage/*.sh; do bash -n "$f" || { echo "   $f"; compter 1; }; done
echo "   OK"

etape "shellcheck (avertissements)"
if command -v shellcheck >/dev/null; then shellcheck -S warning "$KIT/sage" "$KIT"/lib/*.sh "$ICI"/*.sh; rc=$?; compter $rc; [ $rc -ne 0 ] || echo "   OK"
else echo "   shellcheck absent : sauté (apt install shellcheck)"; fi

etape "Fonctions de lib/commun.sh"
bash "$ICI/commun.test.sh"; compter $?

etape "Exemples de la page : vérifiés par lib/fiche.py et transformés en .env"
for f in "$KIT"/page/exemples/*.yaml; do
  out="$(python3 "$KIT/lib/fiche.py" verifier "$f" 2>&1)" || { echo "   $f : $out"; compter 1; continue; }
  python3 "$KIT/lib/fiche.py" env "$f" 172.30.99.0/24 /dev/null "$(mktemp -d)" >/dev/null 2>&1 || { echo "   $f : génération du .env impossible"; compter 1; }
done
echo "   $(ls "$KIT"/page/exemples/*.yaml | wc -l) exemples vérifiés"

etape "Comparaison des fiches (ce qui s'élargit est toujours vu)"
python3 "$ICI/comparer.test.py"; compter $?

etape "Règles de la page (node)"
if command -v node >/dev/null; then
  for t in "$ICI"/*.test.js; do node "$t"; compter $?; done
else echo "   node absent : sauté"; fi

echo
if [ "$echecs" -eq 0 ]; then echo "TOUS LES TESTS PASSENT"; else echo "$echecs ÉCHEC(S) : ne pas livrer"; exit 1; fi
