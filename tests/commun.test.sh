#!/bin/bash
# Tests des fonctions de lib/commun.sh qui n'ont besoin ni de Docker ni de root :
# lecture des tailles, cause probable d'un échec, résumé des refus de la cage, traduction de nono.
set -uo pipefail
ICI="$(cd "$(dirname "$0")" && pwd)"
# shellcheck disable=SC1091
source "$ICI/../lib/commun.sh" >/dev/null 2>&1 || true
set +e
echecs=0
egal() { if [ "$2" = "$3" ]; then :; else echo "  ÉCHEC $1 : attendu « $3 », obtenu « $2 »"; echecs=$((echecs + 1)); fi; }
contient() { case "$2" in *"$3"*) : ;; *) echo "  ÉCHEC $1 : « $3 » absent de « $2 »"; echecs=$((echecs + 1)) ;; esac; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT

# en_mo : tailles de la fiche en Mo
egal "en_mo 1g" "$(en_mo 1g)" 1024
egal "en_mo 512m" "$(en_mo 512m)" 512

# cause_probable : une ligne de journal → la cause en clair
export APP_NOM=essai
printf 'Error: permission denied 127.0.0.1:0\n' >"$T/a"; contient "port 0" "$(cause_probable "$T/a")" "port local tiré au hasard"
printf 'uv_interface_addresses getifaddrs EPERM\n' >"$T/b"; contient "netlink" "$(cause_probable "$T/b")" "configuration réseau"
printf "EROFS: read-only file system, open '/root/x'\n" >"$T/c"; contient "lecture seule" "$(cause_probable "$T/c")" "hors de /app/data"
printf 'Killed\n' >"$T/d"; contient "mémoire" "$(cause_probable "$T/d")" "mémoire épuisée"
printf 'tout va bien\n' >"$T/e"; contient "rien" "$(cause_probable "$T/e")" "pas de cause reconnue"

# refus_resume : destinations refusées, et distinction flux déclaré / non déclaré
export FLUX_NB=1 FLUX_1_HOTE=api.scaleway.ai
cat >"$T/j" <<'J'
level=ERROR message="Failed" cause="(403 GET https://models.opencode.ai/api.json)"
level=ERROR message="Failed" cause="(403 GET https://models.opencode.ai/api.json)"
x (403 POST https://api.scaleway.ai/v1/chat/completions)
J
R="$(refus_resume "$T/j" 2>&1)"
contient "refus non déclaré" "$R" "models.opencode.ai (2 fois) : destination non déclarée"
contient "refus déclaré" "$R" "api.scaleway.ai (1 fois) : flux déclaré"

# traduire_nono : messages de nono en français
contient "nono-fr" "$(echo '  deny connect evil.example.com (host not in the allowlist)' | traduire_nono)" "destination non déclarée"

[ "$echecs" -eq 0 ] && echo "commun.sh : tests OK" || { echo "commun.sh : $echecs échec(s)"; exit 1; }
