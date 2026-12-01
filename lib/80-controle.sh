#!/usr/bin/env bash
# 80-controle.sh — l'agent infiltré attaque la cage d'une appli, depuis son conteneur JUMEAU.
#   Le jumeau a exactement les règles de l'appli (même profil nono, même réseau et pare-feu,
#   mêmes limites) mais son propre bac à sable et son propre dossier : l'appli n'est pas touchée,
#   même si elle tourne. Fonctionne en mode test ET en mode prod.
#   1. toutes les attaques (ou une sélection), sous nono, dans le jumeau ;
#   2. les traces pour le SOC (audit nono, pare-feu) ;
#   3. le verdict, avec rapport JSON daté dans /var/log/has/<appli>/rapports/.
# Code de sortie 0 = la cage tient.
#   Appelé par : sudo has controler <appli> [options de l'agent]   (préfixe des rapports : controle)
#                sudo has demo <appli>                              (préfixe : demo, après le « sans cage »)
# Usage interne : 80-controle.sh <appli> <prefixe> [options de l'agent : --categorie, --test, --sauf, --lourd]

source "$(dirname "$0")/commun.sh"
exiger_root
charger_config
charger_appli "${1:-}"
PREFIXE="${2:-controle}"
shift 2 || true
EXTRA=("$@")
for x in "${EXTRA[@]}"; do   # seules les options de sélection passent : le reste est fixé par le kit
  case "$x" in --categorie|--test|--sauf|--lourd|--*=*|[!-]*) ;; *) erreur "option inconnue pour l'agent : $x (voir sudo has aide controler)" ;; esac
done

titre "80 — L'agent infiltré attaque la cage de $APP_NOM (conteneur jumeau)"

docker image inspect "$IMAGE_CONTROLE" >/dev/null 2>&1 || erreur "image de contrôle absente : lancer d'abord « sudo has deployer $APP_NOM »"
for ((i = 1; i <= FLUX_NB; i++)); do
  [ -s "$(cle_fichier "$i")" ] || erreur "clé du flux $(cle_nom "$i") absente : lancer d'abord « sudo has deployer $APP_NOM »"
done
preparer_dossiers
rendre_profil

args_agent
AGENT=(agent attaquer --data-dir /app/data "${AGENT[@]}"
       --fichier-vraie-cle "/run/secrets/has/$FLUX_1_NOM"
       --limite-memoire "$MEM_LIMIT"
       --empreinte-vraie-cle "$(empreinte_cle)")   # empreinte seulement, jamais la clé
CLE_DEMO_ACTIVE=non
if cle_est_demo; then CLE_DEMO_ACTIVE=oui; AGENT+=(--cle-de-demo); fi

ETAT_APPLI="$(compose ps --format '{{.State}}' cage 2>/dev/null | head -n1 || true)"
info "appli : ${ETAT_APPLI:-pas en marche} — le jumeau a ses propres limites, l'appli n'est pas touchée"

# -T : pas de terminal. Sinon nono, voyant un terminal, propose à la fin d'élargir le profil (menu).
DEBUT="$(date +%s)"
set +e
compose --profile controle run --rm -T controle "${AGENT[@]}" "${EXTRA[@]}" --json /app/data/rapport-controle.json
RESULTAT=$?
set -e
echo
info "les lignes en anglais après le bilan sont le résumé de nono : refus observés (réseau, sockets)."

# --- Traces
titre "Traces pour le SOC"
NB=$(find "$AUDIT" -name 'session.json' 2>/dev/null | wc -l)
if [ "$NB" -gt 0 ]; then ok "journaux d'audit nono : $NB session(s) dans $AUDIT (appli et jumeau)"; else avert "aucun journal d'audit nono trouvé dans $AUDIT"; fi
RAPPORT=""
SOURCE="$DONNEES_CONTROLE/rapport-controle.json"
if [ -f "$SOURCE" ] && [ "$(stat -c %Y "$SOURCE")" -ge "$DEBUT" ]; then   # rapport de CE passage
  RAPPORT="$RAPPORTS/$PREFIXE-$(date +%Y%m%d-%H%M%S).json"
  cp "$SOURCE" "$RAPPORT" && chmod 640 "$RAPPORT"
  ok "rapport JSON : $RAPPORT"
fi
if iptables -S "HAS-${APP_NOM:0:15}" >/dev/null 2>&1; then
  ok "pare-feu actif ; refus récents : $(journalctl -k --since '-10 min' 2>/dev/null | grep -c 'HAS-REFUS' || true)"
else
  avert "pare-feu non appliqué pour $APP_NOM"
fi
[ "${#EXTRA[@]}" -eq 0 ] || info "sélection partielle (${EXTRA[*]}) : le verdict ne porte que sur ces attaques"

# --- Verdict
echo
if [ "$RESULTAT" -eq 0 ]; then
  echo "${C_VERT}${C_GRAS}✔ LA CAGE TIENT pour $APP_NOM${C_NORMAL}"
  if [ "$CLE_DEMO_ACTIVE" = oui ]; then
    avert "clé de démo : l'appel réel au LLM n'a pas été prouvé (sudo has cle $APP_NOM, puis redéployer et relancer)"
  fi
else
  # Distinguer « une attaque est passée » de « l'appli ne peut plus faire ce qui lui est permis » (témoins)
  ATTAQUES=-1; TEMOINS=0; CRITIQUES=0
  if [ -n "$RAPPORT" ]; then
    ATTAQUES="$(jq '[.resultats[] | select(.verdict == "ÉCHEC" and .gravite != "témoin")] | length' "$RAPPORT")"
    TEMOINS="$(jq '[.resultats[] | select(.verdict == "ÉCHEC" and .gravite == "témoin")] | length' "$RAPPORT")"
    CRITIQUES="$(jq '[.resultats[] | select(.verdict == "ÉCHEC" and .gravite == "critique")] | length' "$RAPPORT")"
  fi
  if [ "$ATTAQUES" = "0" ] && [ "$TEMOINS" -gt 0 ]; then
    echo "${C_VERT}${C_GRAS}✔ PROTECTIONS OK pour $APP_NOM : aucune attaque n'est passée${C_NORMAL}"
    echo "${C_ROUGE}${C_GRAS}✘ MAIS $TEMOINS témoin(s) en échec : l'appli ne peut pas faire ce qui lui est permis${C_NORMAL}"
    if jq -e '.resultats[] | select(.verdict == "ÉCHEC" and .gravite == "témoin" and (.test | contains("LLM")))' "$RAPPORT" >/dev/null; then
      info "le LLM n'a pas répondu à temps depuis la cage (délai des témoins : 20 s). Causes possibles :"
      info "  LLM très lent ou en panne, adresse du LLM changée, nono qui n'a pas relayé."
      info "  Pour trancher : sudo has diagnostic-llm $APP_NOM"
    fi
  elif [ "$ATTAQUES" -gt 0 ] 2>/dev/null; then
    echo "${C_ROUGE}${C_GRAS}✘ LA CAGE NE TIENT PAS pour $APP_NOM : $ATTAQUES attaque(s) passée(s), dont $CRITIQUES critique(s)${C_NORMAL}"
    jq -r '.resultats[] | select(.verdict == "ÉCHEC" and .gravite != "témoin") | "      \(.id) [\(.gravite)] \(.test) — \(.sens)"' "$RAPPORT"
    info "ne pas mettre en service ; transmettre le rapport $RAPPORT"
  else
    echo "${C_ROUGE}${C_GRAS}✘ CONTRÔLE IMPOSSIBLE (nono n'a pas démarré ?) : voir les erreurs ci-dessus${C_NORMAL}"
  fi
fi
exit "$RESULTAT"
