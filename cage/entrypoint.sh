#!/bin/sh
# Lance la commande de l'appli SOUS nono, avec le profil monté en lecture seule.
# Le profil (filesystem, réseau, broker de clé) est généré depuis
# cage/nono-profile.tpl.json + /etc/has/apps/<appli>.env par « has deployer ».
set -eu

PROFIL=/etc/nono/profile.json
[ -r "$PROFIL" ] || { echo "[cage] profil nono absent : $PROFIL" >&2; exit 1; }
[ "$#" -gt 0 ]   || { echo "[cage] aucune commande à lancer" >&2; exit 1; }

echo "[cage] $(nono --version 2>/dev/null) — profil $PROFIL — commande : $*" >&2
exec nono run --profile "$PROFIL" -- "$@"
