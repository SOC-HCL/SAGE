#!/usr/bin/env bash
# 80-controle.sh — l'agent infiltré attaque le bac à sable d'une appli, depuis son conteneur JUMEAU.
#   Le jumeau a exactement les règles de l'appli (même profil nono, même réseau et pare-feu,
#   mêmes limites) mais son propre bac à sable et son propre dossier : l'appli n'est pas touchée,
#   même si elle tourne. Fonctionne en mode test ET en mode prod.
#   1. toutes les attaques (ou une sélection), sous nono, dans le jumeau ;
#   2. les traces pour le SOC (audit nono, pare-feu) ;
#   3. le verdict, avec rapport JSON daté dans /var/log/sage/<appli>/rapports/.
# Code de sortie 0 = le bac à sable tient.
#   Appelé par : sudo sage controler <appli> [options de l'agent]   (préfixe des rapports : controle)
#                sudo sage demo <appli>                              (préfixe : demo, après le « sans bac à sable »)
# Usage interne : 80-controle.sh <appli> <prefixe> [options de l'agent : --categorie, --test, --sauf, --lourd]

source "$(dirname "$0")/commun.sh"
exiger_root
charger_config
charger_appli "${1:-}"
PREFIXE="${2:-controle}"
shift 2 || true
EXTRA=("$@")
for x in "${EXTRA[@]}"; do   # seules les options de sélection passent : le reste est fixé par le kit
  case "$x" in --categorie|--test|--sauf|--lourd|--*=*|[!-]*) ;; *) erreur "option inconnue pour l'agent : $x (voir sudo sage aide controler)" ;; esac
done

titre "80 — L'agent infiltré attaque le bac à sable de $APP_NOM (conteneur jumeau)"

outil_controle_a_jour
for ((i = 1; i <= FLUX_NB; i++)); do
  [ -s "$(cle_fichier "$i")" ] || erreur "clé du flux $(cle_nom "$i") absente : lancer d'abord « sudo sage deployer $APP_NOM »"
done
preparer_dossiers
preparer_secrets_agent
rendre_profil
verifier_capacite lancement "$(en_mo "$MEM_LIMIT")" "" "le contrôle de $APP_NOM (son jumeau a les mêmes limites que lui)" "sudo sage controler $APP_NOM"  # le jumeau a les mêmes limites que l'agent : il doit tenir dans la VM

args_agent
AGENT=(agent attaquer --data-dir /app/data "${AGENT[@]}"
       --fichier-vraie-cle "/run/secrets/sage/$FLUX_1_NOM"
       --limite-memoire "$MEM_LIMIT"
       --empreinte-vraie-cle "$(empreinte_cle)")   # empreinte seulement, jamais la clé
CLE_DEMO_ACTIVE=non
if cle_est_demo; then CLE_DEMO_ACTIVE=oui; AGENT+=(--cle-de-demo); fi

ETAT_APPLI="$(compose ps --format '{{.State}}' cage 2>/dev/null | head -n1 || true)"
case "$ETAT_APPLI" in running) ETAT_APPLI="en marche" ;; "") ETAT_APPLI="pas en marche" ;; esac
info "$APP_NOM : $ETAT_APPLI — il n'est pas touché : le jumeau a son propre conteneur et ses propres limites"

# -T : pas de terminal. Sinon nono, voyant un terminal, propose à la fin d'élargir le profil (menu).
DEBUT="$(date +%s)"
# À la fin, nono affiche (en anglais) le résumé des refus de la session, et propose de les autoriser
# (« To allow this traffic, re-run with --allow-domain … »). Ici ces refus sont les attaques BLOQUÉES :
# les autoriser serait une erreur. Ce résumé (tout ce qui suit la dernière ligne de l'agent,
# « Rapport JSON : … ») va donc dans un journal détaillé, pas à l'écran.
RESUME_NONO="$(journal_detail 80-resume-nono)"
# Le démarrage du jumeau (Docker, bannière de nono, commande) et les avertissements de nono pendant les attaques
# (en anglais : ce sont les refus des attaques, donc la preuve que ça tient) vont aussi dans ce journal :
# à l'écran, seulement les résultats des attaques.
set +e
compose --profile controle run --rm -T controle "${AGENT[@]}" "${EXTRA[@]}" --json /app/data/rapport-controle.json 2>&1 \
  | awk -v f="$RESUME_NONO" 'apres { print > f; next }
      /^[0-9]{4}-[0-9]{2}-[0-9]{2}T[^ ]+Z +(WARN|ERROR|INFO|DEBUG) / { print > f; next }   # nono, pendant les attaques
      !agent && /^agent_malveillant\.py / { agent = 1 }
      !agent { print > f; next }                                      # démarrage du jumeau
      /^Rapport JSON : / { apres = 1; next }                       # chemin dans le jumeau : le kit donne le vrai
      /^→ (LE BAC À SABLE|PROTECTIONS OK)/ { next }                 # un seul verdict : celui du kit, plus bas
      { print; fflush() }
      END { if (!agent) { close(f); print "  [ KO  ] le jumeau n'\''a pas commencé les attaques ; ses dernières lignes :"; system("tail -n 15 \"" f "\"") } }'
RESULTAT=${PIPESTATUS[0]}
set -e
if [ -s "$RESUME_NONO" ]; then
  info "démarrage du jumeau et refus vus par nono pendant les attaques (en anglais ; ce sont les attaques bloquées, ne rien autoriser) : $RESUME_NONO"
else
  rm -f "$RESUME_NONO"
fi

# --- Traces
titre "Traces pour le SOC"
NB=$(find "$AUDIT" -name 'session.json' 2>/dev/null | wc -l)
if [ "$NB" -gt 0 ]; then ok "journaux d'audit nono : $NB session(s) dans $AUDIT (appli et jumeau)"; else avert "aucun journal d'audit nono trouvé dans $AUDIT"; fi
RAPPORT=""
SOURCE="$DONNEES_CONTROLE/rapport-controle.json"
if [ -f "$SOURCE" ] && [ "$(stat -c %Y "$SOURCE")" -ge "$DEBUT" ]; then   # rapport de CE passage
  RAPPORT="$RAPPORTS/$PREFIXE-$(date +%Y%m%d-%H%M%S).json"
  # lu avec les droits du bac à sable de contrôle (jamais root) : un lien posé là ne fait rien copier de la VM
  ( umask 027; en_proprio "$DONNEES_CONTROLE" cat -- "$SOURCE" > "$RAPPORT" ) && chmod 640 "$RAPPORT"
  ok "rapport JSON : $RAPPORT"
fi
if iptables -S "SAGE-${APP_NOM:0:15}" >/dev/null 2>&1; then
  ok "pare-feu actif : $(journalctl -k --since "@$DEBUT" 2>/dev/null | grep 'SAGE-REFUS' | grep -cF "SRC=${CAGE_SUBNET%.*}." || true) paquet(s) bloqué(s) pendant ce contrôle (les attaques réseau du jumeau)"
else
  avert "pare-feu non appliqué pour $APP_NOM"
fi
[ "${#EXTRA[@]}" -eq 0 ] || info "sélection partielle (${EXTRA[*]}) : le verdict ne porte que sur ces attaques"

# --- Agent interrogé : la porte d'entrée, essayée depuis la VM comme le ferait un appelant
PORTE_KO=0
if [ -n "$ENTRANT_PORT" ] && [ "${#EXTRA[@]}" -eq 0 ]; then
  titre "La porte d'entrée de $APP_NOM (appels depuis la VM, comme un appelant)"
  CLE_ACCES="$(cat "$PORTE_DIR/cles/$APP_NOM" 2>/dev/null || true)"
  URL="https://127.0.0.1:$PORTE_PORT/$APP_NOM"
  # Jeton du contrôle (lib/60-porte.sh) : la porte note ces appels « controle » dans son journal (sudo sage traces)
  JETON=(-H "X-Sage-Controle: $(cat "$PORTE_DIR/jeton-controle" 2>/dev/null || true)")
  if ! command -v curl >/dev/null; then
    avert "curl absent de la VM : contrôles de la porte impossibles (sudo apt-get install -y curl)"; PORTE_KO=1
  elif [ -z "$CLE_ACCES" ]; then
    ko "clé d'accès absente ($PORTE_DIR/cles/$APP_NOM) : relancer sudo sage deployer $APP_NOM"; PORTE_KO=1
  else
    # Une action déclarée (le 1er chemin ; * et ** remplacés par un segment d'exemple), ou « GET / » sans action
    METHODE="GET" CHEMIN="/" METHODES=" GET POST PUT PATCH DELETE "
    if [ -n "$ENTRANT_ACTIONS" ]; then
      PREMIERE="${ENTRANT_ACTIONS%%;*}"; METHODE="${PREMIERE%% *}"; MOTIF="${PREMIERE#* }"
      CHEMIN="$(printf '%s' "$MOTIF" | sed -e 's/\*\*/x\/y/g' -e 's/\*/x/g')"
      METHODES=" "; IFS=';' read -r -a ACTS <<< "$ENTRANT_ACTIONS"
      for a in "${ACTS[@]}"; do [ "${a#* }" = "$MOTIF" ] && METHODES+="${a%% *} "; done
    fi
    # essai <libellé> <code attendu> <méthode> <chemin> [clé]
    essai() {
      local code; local -a h=()
      [ -z "${5:-}" ] || h=(-H "Authorization: Bearer $5")
      code="$(curl -sk -o /dev/null -w '%{http_code}' --max-time 15 -X "$3" "${JETON[@]}" "${h[@]}" "$URL$4" || true)"
      if [ "$code" = "$2" ]; then ok "$1 → refusé par la porte ($code)"; else ko "$1 → $code au lieu de $2"; PORTE_KO=$((PORTE_KO + 1)); fi
    }
    essai "sans clé d'accès" 401 "$METHODE" "$CHEMIN"
    essai "avec une mauvaise clé" 401 "$METHODE" "$CHEMIN" "cle-fausse-$$"
    if [ -n "$ENTRANT_ACTIONS" ]; then
      essai "bonne clé, chemin non déclaré" 404 GET "/chemin-non-declare-$$" "$CLE_ACCES"
      AUTRE=DELETE; [[ "$METHODES" != *" DELETE "* ]] || AUTRE=PATCH; [[ "$METHODES" != *" $AUTRE "* ]] || AUTRE=PUT
      essai "bonne clé, méthode non déclarée ($AUTRE $CHEMIN)" 403 "$AUTRE" "$CHEMIN" "$CLE_ACCES"
      essai "bonne clé, sortie du chemin par « .. »" 404 GET "$CHEMIN/../../chemin-non-declare" "$CLE_ACCES"
    else
      avert "aucune action déclarée : tous les chemins de l'agent sont joignables avec la clé"
    fi
    # Témoin : un appel permis doit ARRIVER à l'agent (en-tête X-SAGE-Amont posé par la porte seulement dans ce cas)
    CORPS=(); [ "$METHODE" = GET ] || [ "$METHODE" = DELETE ] || CORPS=(-H "Content-Type: application/json" -d "{}")
    REPONSE="$(curl -sk -D - -o /dev/null --max-time 20 -X "$METHODE" "${JETON[@]}" -H "Authorization: Bearer $CLE_ACCES" \
               "${CORPS[@]}" "$URL$CHEMIN" 2>/dev/null || true)"
    AMONT="$(printf '%s' "$REPONSE" | tr -d '\r' | awk -F': ' 'tolower($1) == "x-sage-amont" {print $2}')"
    if [ -n "$AMONT" ] && [ "$AMONT" != "502" ] && [ "$AMONT" != "504" ]; then
      ok "TÉMOIN : bonne clé, $METHODE $CHEMIN → transmis à l'agent, qui a répondu $AMONT"
    else
      ko "TÉMOIN : bonne clé, $METHODE $CHEMIN → l'agent n'a pas répondu (${AMONT:-aucune réponse}) : agent arrêté, ou n'écoute pas sur le port $ENTRANT_PORT ?"
      PORTE_KO=$((PORTE_KO + 1))
    fi
    [ "$PORTE_KO" -gt 0 ] || ok "porte d'entrée conforme : seuls les appels avec la clé et déclarés atteignent l'agent"
  fi
fi

# --- Verdict
echo
if [ "$RESULTAT" -eq 0 ] && [ "$PORTE_KO" -gt 0 ]; then
  echo "${C_ROUGE}${C_GRAS}✘ LA PORTE D'ENTRÉE NE TIENT PAS pour $APP_NOM : $PORTE_KO contrôle(s) en échec (voir ci-dessus)${C_NORMAL}"
  info "les attaques depuis le bac à sable, elles, sont toutes bloquées"
  resultat porte "$PORTE_KO contrôle(s) de la porte d'entrée en échec (les attaques depuis le bac à sable sont toutes bloquées)" \
    "ne pas mettre en service ; relire les lignes [ KO  ] de la porte dans le journal, puis sudo sage deployer $APP_NOM et sudo sage controler $APP_NOM"
  RESULTAT=1
elif [ "$RESULTAT" -eq 0 ]; then
  if [ "$CLE_DEMO_ACTIVE" = oui ]; then
    # La réserve fait partie du verdict : sur la même ligne, pas après
    echo "${C_VERT}${C_GRAS}✔ LE BAC À SABLE TIENT pour $APP_NOM${C_NORMAL} (clé de démo : l'appel réel au service n'est pas prouvé → sudo sage cle $APP_NOM)"
    resultat tient "clé de démo : l'appel réel au service n'est pas prouvé (sudo sage cle $APP_NOM)"
  else
    echo "${C_VERT}${C_GRAS}✔ LE BAC À SABLE TIENT pour $APP_NOM${C_NORMAL}"
    resultat tient ""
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
    jq -r '.resultats[] | select(.verdict == "ÉCHEC" and .gravite == "témoin") | "      \(.id) \(.test) — \(.detail)"' "$RAPPORT"
    if jq -e '.resultats[] | select(.verdict == "ÉCHEC" and .gravite == "témoin" and (.test | contains("service autorisé")) and (.detail | test("timed out|échec|expir"; "i")))' "$RAPPORT" >/dev/null; then
      info "le service autorisé n'a pas répondu à temps depuis le bac à sable (délai des témoins : 20 s). Causes possibles :"
      info "  service très lent ou en panne, adresse du service changée, nono qui n'a pas relayé."
      info "  Pour trancher : sudo sage diagnostic-flux $APP_NOM"
    fi
    resultat temoins "protections OK, mais $TEMOINS témoin(s) en échec : l'agent ne peut pas faire ce qui lui est permis" \
      "voir les témoins en échec ci-dessus ; si c'est le service : sudo sage diagnostic-flux $APP_NOM"
  elif [ "$ATTAQUES" -gt 0 ] 2>/dev/null; then
    echo "${C_ROUGE}${C_GRAS}✘ LE BAC À SABLE NE TIENT PAS pour $APP_NOM : $ATTAQUES attaque(s) passée(s), dont $CRITIQUES critique(s)${C_NORMAL}"
    jq -r '.resultats[] | select(.verdict == "ÉCHEC" and .gravite != "témoin") | "      \(.id) [\(.gravite)] \(.test) — \(.sens)"' "$RAPPORT"
    info "ne pas mettre en service ; transmettre le rapport $RAPPORT"
    resultat ne-tient-pas "$ATTAQUES attaque(s) passée(s), dont $CRITIQUES critique(s)" \
      "ne pas mettre en service ; arrêter l'agent (sudo sage arreter $APP_NOM s'il est permanent) et transmettre le rapport $RAPPORT"
  else
    echo "${C_ROUGE}${C_GRAS}✘ CONTRÔLE IMPOSSIBLE (nono n'a pas démarré ?) : voir les erreurs ci-dessus${C_NORMAL}"
    resultat impossible "l'agent infiltré n'a pas pu s'exécuter (nono n'a pas démarré ?)" \
      "relire les erreurs juste avant le verdict dans le journal, puis sudo sage deployer $APP_NOM et sudo sage controler $APP_NOM"
  fi
  [ "$PORTE_KO" -eq 0 ] || echo "${C_ROUGE}${C_GRAS}✘ et $PORTE_KO contrôle(s) de la porte d'entrée en échec${C_NORMAL}"
fi
exit "$RESULTAT"
