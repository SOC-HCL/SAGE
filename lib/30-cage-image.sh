#!/usr/bin/env bash
# 30-cage-image.sh — construit l'image du bac à sable (appli + nono) et vérifie
# que nono fonctionne À L'INTÉRIEUR d'un conteneur durci, y compris en mode supervisé
# (proxy réseau + broker de clé), c'est-à-dire exactement comme dans le vrai bac à sable.
#   Appelé par : sudo sage deployer <appli> | tout

source "$(dirname "$0")/commun.sh"
exiger_root
charger_config
charger_appli "${1:-}"

titre "30 — Image du bac à sable : $APP_NOM"

verifier_unicite
ok "réseau $CAGE_SUBNET et nom propres à $APP_NOM (aucune autre appli ne les utilise)"

preparer_dossiers
preparer_secrets_agent
rendre_profil
ok "profil nono généré : $GENERE/nono-profile.json"

# Les clés sont mises par l'étape 50 ; d'ici là, un fichier vide par flux (comme avant : nono démarre
# avec un fichier de clé présent, même vide). Leur dossier existe déjà (preparer_dossiers).
for ((i = 1; i <= FLUX_NB; i++)); do
  F="$(cle_fichier "$i")"
  [ -e "$F" ] || { install -m 400 /dev/null "$F"; chown "$(uid_hote):$(uid_hote)" "$F"; }
done

# Les sorties détaillées (build Docker, diagnostic nono) vont dans un fichier journal ;
# l'écran n'affiche que le résumé. En cas de problème : lire le fichier indiqué.
DETAIL="$(journal_detail 30)"
info "détail complet de cette étape : $DETAIL"

info "construction de $APP_IMAGE (base $APP_IMAGE_BASE, nono $NONO_VERSION) et de l'outil de contrôle $IMAGE_CONTROLE…"
if compose --profile controle build cage controle >>"$DETAIL" 2>&1; then
  ok "image construite : $APP_IMAGE (l'appli + nono, sans aucun outil de test)"
  ok "image construite : $IMAGE_CONTROLE (l'agent infiltré, pour le jumeau)"
  install -d -m 755 "$VARLIB_DIR"; empreinte_controle > "$VARLIB_DIR/image-controle.empreinte"
else
  tail -n 20 "$DETAIL" | sed 's/^/      /'
  erreur "la construction de l'image a échoué (20 dernières lignes ci-dessus, tout dans $DETAIL)" "si c'est un téléchargement : vérifier l'accès de la VM à Internet, puis relancer" "$CORR_SYSTEME"
fi

# Mêmes protections que le vrai bac à sable, pour un test représentatif
# shellcheck disable=SC2054  # les virgules font partie de l'option --tmpfs
DURCI=(--rm --user "$APP_UID:$APP_UID" --cap-drop ALL
       --security-opt no-new-privileges:true --read-only
       --tmpfs /tmp:size=64m,mode=1777 --tmpfs /home/cage:size=16m,mode=1777
       -e HOME=/home/cage -e XDG_STATE_HOME=/home/cage/.state
       -v "$GENERE/nono-profile.json:/etc/nono/profile.json:ro"
       -v "$CLES_DIR:/run/secrets/sage:ro"
       --entrypoint nono)

# nono_dans_la_cage <arguments> : lance nono dans un conteneur durci (isolation userns),
# ajoute tout au fichier journal et renvoie la sortie
nono_dans_la_cage() {
  local sortie
  sortie="$(docker run "${DURCI[@]}" "$APP_IMAGE" "$@" 2>&1)" || true
  { echo; echo "===== nono $* ====="; echo "$sortie"; } >>"$DETAIL"
  printf '%s\n' "$sortie"
}

VERSION_NONO="$(nono_dans_la_cage --version | grep -m1 -o 'nono [0-9.]*' || true)"
[ -n "$VERSION_NONO" ] && ok "nono présent dans l'image : $VERSION_NONO" || erreur "nono introuvable dans l'image (détail : $DETAIL)" "$CORR_SYSTEME"

# Diagnostic officiel de nono, résumé en 4 contrôles
DIAG="$(nono_dans_la_cage setup --check-only)"
verifier() {  # verifier <motif à trouver> <message si trouvé>
  if grep -q "$1" <<<"$DIAG"; then ok "$2"; else ko "$2 : NON confirmé (voir $DETAIL)"; ECHECS=$((ECHECS + 1)); fi
}
ECHECS=0
LANDLOCK="$(grep -m1 -o 'Landlock V[0-9]*' <<<"$DIAG" || true)"
verifier 'Landlock enabled'                      "Landlock actif dans le conteneur durci (${LANDLOCK:-version inconnue})"
verifier 'Filesystem ruleset creation verified'  "nono peut restreindre les fichiers (règles testées)"
verifier 'TCP network rule support verified'     "nono peut filtrer le réseau sortant (règles testées)"
verifier 'Installation verified'                 "diagnostic officiel de nono : installation vérifiée"
[ "$ECHECS" -eq 0 ] || erreur "$ECHECS contrôle(s) nono non confirmé(s) : nono ne fonctionne pas correctement dans le bac à sable, rien n'est mis en service" "$CORR_SYSTEME"

# Le VRAI mode du bac à sable : nono run avec notre profil (mode supervisé : proxy réseau,
# broker de clé). Le diagnostic officiel (setup --check-only) ne le teste pas ; il échouait sous Sysbox : on le teste ici.
# Le programme lancé sous nono est nono lui-même (« --version ») : il est forcément dans l'image,
# donc le test ne dépend de rien d'autre (ni shell, ni Python) dans l'image du fournisseur.
if nono_dans_la_cage run --profile /etc/nono/profile.json -- /usr/local/bin/nono --version | grep -q 'nono [0-9]'; then
  ok "nono démarre en mode supervisé avec le profil de l'appli (proxy réseau + broker de clé)"
else
  erreur "nono ne démarre pas avec le profil de $APP_NOM (détail : $DETAIL)" "si la fiche vient d'être changée : revenir à la précédente (/etc/sage/apps/$APP_NOM.yaml.avant-…) et relancer" "$CORR_SYSTEME"
fi

# Notre profil
if grep -q 'Result: valid' <<<"$(nono_dans_la_cage profile validate /etc/nono/profile.json)"; then
  ok "profil de l'appli accepté par nono"
else
  erreur "profil refusé par nono (détail : $DETAIL) : c'est le modèle du kit qui est en cause, pas la fiche" "$CORR_SYSTEME"
fi
