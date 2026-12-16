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
# Le code de l'agent se livre dans son image : un fichier de la fiche lancé par la commande est refusé (kit et page)
T="$(mktemp)"; sed -e 's#^commande: .*#commande: "/usr/local/bin/python3 /etc/agent-chat/agent.py"#' "$KIT/page/exemples/agent-chat.yaml" > "$T"
printf 'fichiers:\n  - chemin: /etc/agent-chat/agent.py\n    contenu: |\n      print(1)\n' >> "$T"
case "$(python3 "$KIT/lib/fiche.py" verifier "$T" 2>&1)" in *"lancé par la commande"*) ;; *) echo "   fiche.py : code posé par la fiche NON refusé"; compter 1 ;; esac
node -e '
const P = require(process.argv[1]); const r = P.evaluer({ agent: { agent: "x", version: "1", image: "a/b:1", livraison: "registre",
  commande: "/usr/bin/python3 /etc/x/a.py", permanent: "non", memoire: "256m", cpu: "1", processus: "64", tmp: "64m" },
  flux: [], actions: [], lecture: [], variables: [], secrets: [], fichiers: [{ id: 1, chemin: "/etc/x/a.py", contenu: "print(1)" }],
  comportements: {}, reponses: {} });
process.exit(r.bloquants.some(b => b.includes("lancé par la commande")) ? 0 : 1);' "$ICI/charger-page.js" \
  || { echo "   page : code posé par la fiche NON refusé"; compter 1; }
rm -f "$T"

etape "Comparaison des fiches (ce qui s'élargit est toujours vu)"
python3 "$ICI/comparer.test.py"; compter $?

etape "Règles de la page (node)"
if command -v node >/dev/null; then
  for t in "$ICI"/*.test.js; do node "$t"; compter $?; done
else echo "   node absent : sauté"; fi

etape "Outil Windows d'envoi (outils/envoyer-sur-la-vm.bat)"
python3 - "$KIT/outils/envoyer-sur-la-vm.bat" <<'PY'; compter $?
import re, sys
b = open(sys.argv[1], "rb").read()
err = []
if b.startswith(b"\xef\xbb\xbf"): err.append("BOM en tête (cmd l'affiche comme une commande)")
if b.count(b"\n") != b.count(b"\r\n"): err.append("fins de ligne : CRLF obligatoire pour cmd.exe")
t = b.decode("utf-8")
etiquettes = set(re.findall(r"(?m)^:([A-Za-z_]+)", t))
for cible in re.findall(r"(?:goto|call) :([A-Za-z_]+)", t):
    if cible not in etiquettes and cible != "eof": err.append(f"saut vers :{cible} inexistant")
if t.count("(") - t.count("^(") != t.count(")") - t.count("^)"): err.append("parenthèses non équilibrées (hors ^( ^))")
for e in err: print("   " + e)
print("   envoyer-sur-la-vm.bat : " + ("OK" if not err else "À CORRIGER"))
sys.exit(1 if err else 0)
PY

echo
if [ "$echecs" -eq 0 ]; then echo "TOUS LES TESTS PASSENT"; else echo "$echecs ÉCHEC(S) : ne pas livrer"; exit 1; fi
