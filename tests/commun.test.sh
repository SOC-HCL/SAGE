#!/bin/bash
# Tests des fonctions de lib/commun.sh qui n'ont besoin ni de Docker ni de root :
# lecture des tailles, cause probable d'un échec, résumé des refus du bac à sable, traduction de nono.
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

# classer_tentatives : contrôle d'intégration (lignes réelles de nono 0.82 et du pare-feu)
cat >"$T/t" <<'J'
2026-12-09T15:40:19.905488Z  INFO proxy request allowed mode=connect_intercept host=api.mistral.ai port=443 method=CONNECT decision=allow
2026-12-09T15:40:19.905654Z  INFO proxy request denied mode=connect_intercept host=api.mistral.ai port=443 decision=deny reason=endpoint rules denied GET /: no rule matched on api.mistral.ai:443 denial_category=endpoint_policy
2026-12-10T08:40:11.327281Z  INFO proxy request denied mode=connect host=example.com port=443 decision=deny reason=host example.com:443 is not in the allowlist denial_category=host_denied
2026-12-10T08:40:11.328845Z  WARN tls_intercept: handshake failed for api.mistral.ai:443 — received fatal alert: UnknownCA. Check client TLS diagnostics.
2026-12-10T08:40:11.328870Z  INFO proxy request denied mode=connect_intercept host=api.mistral.ai port=443 decision=deny reason=tls handshake failed: received fatal alert: UnknownCA denial_category=intercept_handshake_failed
2026-12-10T08:38:49.887966Z  INFO l7 endpoint policy decision mode=reverse target=mistral method=POST path=/v1/chat/completions decision=Allow endpoint_policy_action=allow
2026-12-10T08:39:00.000000Z  INFO l7 endpoint policy decision mode=reverse target=mistral method=GET path=/v1/models decision=Deny endpoint_policy_action=deny
2026-12-09T15:41:01.000000Z  INFO proxy request denied mode=connect host=api.mistral.ai port=443 decision=deny reason=timeout denial_category=upstream_connect_failed
Dec 10 08:40:11 vm-sage kernel: SAGE-REFUS IN=br-1 OUT=eth0 SRC=172.30.14.10 DST=1.1.1.1 LEN=60 PROTO=TCP SPT=47590 DPT=443 SYN
Dec 10 08:40:12 vm-sage kernel: SAGE-REFUS IN=br-1 OUT=eth0 SRC=172.30.14.10 DST=1.1.1.1 LEN=60 PROTO=TCP SPT=47590 DPT=443 SYN
Dec 10 08:40:13 vm-sage kernel: SAGE-REFUS IN=br-1 OUT=eth0 SRC=172.30.14.10 DST=1.1.1.1 LEN=60 PROTO=TCP SPT=47590 DPT=443 SYN
Dec 10 08:00:01 vm-sage kernel: SAGE-REFUS HOTE IN=br-1 OUT= SRC=172.30.10.10 DST=172.30.10.1 LEN=60 PROTO=TCP SPT=5001 DPT=22
Dec 10 08:00:02 vm-sage kernel: SAGE-REFUS IMDS IN=br-1 OUT=eth0 SRC=172.30.10.10 DST=169.254.169.254 LEN=60 PROTO=TCP SPT=5002 DPT=80
J
C="$(classer_tentatives <"$T/t")"
egal "tentatives : nombre" "$(grep -c . <<<"$C")" 7
contient "tentatives : action (intercept)" "$C" "action|GET /|api.mistral.ai"
contient "tentatives : action (relais inverse)" "$C" "action|GET /v1/models|mistral"
contient "tentatives : destination" "$C" "destination|example.com|443"
contient "tentatives : certificat" "$C" "certificat|api.mistral.ai|443"
egal "tentatives : paquet renvoyé compté une fois" "$(grep -c '^direct|1.1.1.1:443/TCP' <<<"$C")" 1
contient "tentatives : VM" "$C" "vm|172.30.10.1:22/TCP"
contient "tentatives : IMDS" "$C" "imds|169.254.169.254"
egal "tentatives : caractères nettoyés" "$(echo 'proxy request denied host=ev$(id)il.com port=443 decision=deny denial_category=host_denied' | classer_tentatives)" "destination|evidil.com|443"
# expliquer_tentative : ce qu'il faut mettre dans la fiche, avec les mots de la page
export FLUX_NB=1 FLUX_1_NOM=mistral FLUX_1_HOTE=api.mistral.ai
E="$(expliquer_tentative action "GET /v1/models" mistral 1 1)"
contient "explication : action" "$E" "flux « mistral » → « Ajouter une action » : GET /v1/models"
E="$(expliquer_tentative destination example.com 443 1 1)"
contient "explication : destination" "$E" "vers: https://example.com"
contient "explication : destination (page)" "$E" "« Ajouter un flux »"
egal "avertissements de nono : WARN seulement" "$(AUDIT="$T" bash -c 'source "$0" >/dev/null 2>&1; cp "$1" "$AUDIT/agent-nono.log"; avertissements_nono | grep -c .' "$ICI/../lib/commun.sh" "$T/t")" 1

# traduire_nono : messages de nono en français
contient "nono-fr" "$(echo '  deny connect evil.example.com (host not in the allowlist)' | traduire_nono)" "destination non déclarée"

# erreur : le message, ses corrections « → », et leur copie pour le bilan de « tout »
S="$( (SAGE_ERREUR_FICHIER="$T/err" erreur "manque de place" "baisser memoire" "ou arrêter un agent") 2>&1)"
contient "erreur affiche" "$S" "ERREUR : manque de place"
contient "erreur corrige" "$S" "→ baisser memoire"
egal "erreur fichier" "$(cat "$T/err")" "$(printf 'manque de place\n→ baisser memoire\n→ ou arrêter un agent')"

# resultat : verdict d'un contrôle pour le bilan
(SAGE_RESULTAT_FICHIER="$T/res" resultat ne-tient-pas "2 attaques" "ne pas mettre en service")
egal "resultat" "$(cat "$T/res")" "ne-tient-pas|2 attaques|ne pas mettre en service"

# afficher_bilan : un agent non contrôlé n'est jamais affiché comme sûr
B="$(afficher_bilan "opencode|tient|" "agent-test|non-controle|pas assez de mémoire|baisser memoire|ou arrêter opencode" "x|ne-tient-pas|1 attaque passée|ne pas mettre en service")"
contient "bilan ok" "$B" "✔ opencode : le bac à sable tient"
contient "bilan non contrôlé" "$B" "⚠ agent-test : NON CONTRÔLÉ — pas assez de mémoire"
contient "bilan correction" "$B" "      → ou arrêter opencode"
contient "bilan ne tient pas" "$B" "✘ x : LE BAC À SABLE NE TIENT PAS — 1 attaque passée"
contient "bilan final" "$B" "✘ 2 agent(s) sur 3 à revoir"
contient "bilan tous ok" "$(afficher_bilan "a|tient|" "b|tient|clé de démo")" "✔ 2 agent(s) contrôlé(s) : le bac à sable tient pour tous"

# verifier_capacite : une VM de test réelle (3867 Mo, opencode 1 Go + porte 256 Mo en marche), contrôle d'un agent à 2 Go.
# Docker et la VM sont simulés : le message doit donner la valeur exacte et l'agent à arrêter.
# shellcheck disable=SC2034
capacite_vm() { RAM_MO=3867; CPU_VM=2; RESERVE_MO=1024; DISPO_MO=2843; }
docker() {
  case "$1 $2" in
    "ps --format") printf 'sage-opencode-cage-1\nsage-porte\n' ;;
    "inspect -f") case "$4" in sage-opencode-cage-1) echo 1073741824 ;; sage-porte) echo 268435456 ;; esac ;;
  esac
}
limites_applis() { echo "opencode oui 1024"; }
APPS_DIR="$T/apps"; mkdir -p "$APPS_DIR"; echo 'ENTRANT_PORT="4096"' > "$APPS_DIR/opencode.env"
export APP_NOM=agent-test MEM_LIMIT=2g CPU_LIMIT=2 RESTART_POLICY=no APPLIS="agent-test opencode"
C="$( (verifier_capacite lancement 2048 "" "le contrôle de agent-test" "sudo sage controler agent-test") 2>&1)"
contient "capacité message" "$C" "pas assez de mémoire pour le contrôle de agent-test : 2048 Mo demandés, il en reste 1563 sur 2843 (en marche : opencode 1024 Mo, porte d'entrée 256 Mo)"
contient "capacité fiche" "$C" "→ dans la fiche de agent-test : memoire: \"1563m\" au plus"
contient "capacité arrêt" "$C" "→ ou arrêter opencode le temps de l'opération : sudo sage arreter opencode ; sudo sage controler agent-test ; sudo sage demarrer opencode"
D="$( (verifier_capacite deploiement) 2>&1)"
contient "capacité prévenue" "$D" "agent-test (2048 Mo) ne pourra pas être lancé ni contrôlé tant que les agents permanents (1280 Mo) tournent : il ne reste que 1563 Mo"
contient "capacité prévenue fiche" "$D" "→ dans la fiche de agent-test : memoire: \"1563m\" au plus"
export MEM_LIMIT=1g
contient "capacité 1g" "$( (verifier_capacite lancement 1024 "" "le contrôle de agent-test" "x" && echo PASSE) 2>&1)" "PASSE"
unset -f docker

# confirmer_tous : en prod, une commande qui touche tous les agents exige « tous » au clavier ; sinon rien n'est fait
CONFIG="$T/sage.conf"; : > "$CONFIG"; export VARLOG_DIR="$T/log"
charger_config() { :; }
limites_applis() { echo "opencode oui 1024"; echo "agent-test non 1024"; }
export MODE=prod APPLIS="opencode agent-test"
P="$( (confirmer_tous deployer "il redéploie tout" < /dev/null && echo CONTINUE) 2>&1)"
contient "tous liste" "$P" "opencode (service : coupé puis relancé)"
contient "tous refus" "$P" "demande une confirmation au clavier (il touche tous les agents) : rien n'a été fait"
case "$P" in *CONTINUE*) echo "  ÉCHEC tous : la commande a continué sans confirmation"; echecs=$((echecs + 1)) ;; esac
export MODE=test
contient "tous test" "$( (confirmer_tous tout "x" < /dev/null && echo CONTINUE) 2>&1)" "CONTINUE"
export APPLIS=""
egal "tous vide" "$( (confirmer_tous tout "x" < /dev/null && echo CONTINUE) 2>&1)" "CONTINUE"

# verifier_sources : dépôt renommé, dépôt disparu, dépôt apt en erreur → dit, avec la ligne de sage.conf à corriger
(
  export VARLIB_DIR="$T/vl" SOURCES_ETAT="$T/vl/sources.problemes" CONFIG=/etc/sage/sage.conf
  export NONO_DEPOT=ancien/nono PORTE_DEPOT=nginxinc/nginx-unprivileged DOCKER_DEPOT=https://download.docker.com/linux
  curl() { case "$*" in *repos/ancien/nono*) echo "301 https://api.github.com/repositories/1" ;; *repositories/1*) echo '{"full_name":"nouveau/nono"}' ;;
           *hub.docker.com*) echo "404 " ;; *gpg*) echo "200 " ;; esac; }
  apt-get() { echo "Err:3 https://deb.debian.org/debian trixie InRelease" >&2; }
  S="$(verifier_sources 2>&1)"; rc=$?
  contient "source renommée" "$S" 'NONO_DEPOT="nouveau/nono"'
  contient "source disparue" "$S" "PORTE_DEPOT="
  contient "apt en erreur" "$S" "dépôts apt en erreur : https://deb.debian.org/debian"
  egal "sources en échec" "$rc" 1
  egal "sources gardées pour etat" "$(grep -c '^[^#]' "$SOURCES_ETAT")" 3
  [ "$echecs" -eq 0 ]
) || echecs=$((echecs + 1))

# Noms piégés posés par un agent : jamais un autre chemin que le sien (journaux, ménage de nuit)
(
  uid_hote() { id -u; }   # tests lancés en root : setpriv vers root
  DONNEES="$T/donnees"; mkdir -p "$DONNEES/x /etc/sage" "$DONNEES/log"
  touch -d '1 hour ago' "$T/repere"
  echo a > "$DONNEES/log/vrai.log"; echo b > "$DONNEES/x /etc/sage/piege.log"; echo c > "$DONNEES/log/"$'a\nb.log'
  ln -s /etc/passwd "$DONNEES/log/lien.log"
  L="$(journaux_agent "$T/repere")"
  contient "journal réel" "$L" "$DONNEES/log/vrai.log"
  contient "espace : chemin entier" "$L" "$DONNEES/x /etc/sage/piege.log"
  egal "ni retour à la ligne ni lien" "$(grep -c . <<<"$L")" 2
  egal "rien lu hors de /app/data" "$(lire "$DONNEES/x /etc/sage/piege.log")" b

  VARLOG_DIR="$T/vlog"; mkdir -p "$VARLOG_DIR/agent/audit/"$'vieux\netc' "$VARLOG_DIR/agent/audit/récent" "$VARLOG_DIR/deploiements"
  touch -d '40 days ago' "$VARLOG_DIR/agent/audit/"$'vieux\netc'
  mkdir -p "$T/cwd/etc"; cd "$T/cwd" || exit 1
  egal "un seul chemin" "$(preuves_anciennes 30 | tr -cd '\0' | wc -c)" 1
  preuves_anciennes 30 | xargs -r -0 rm -rf --
  egal "le dossier piégé supprimé" "$(ls "$VARLOG_DIR/agent/audit")" récent
  [ -d "$T/cwd/etc" ] || { echo "  ÉCHEC ménage : un dossier hors des preuves a été supprimé"; exit 1; }

  jeton_sur "sk-Abc_1.2~3+4/5=" || { echo "  ÉCHEC jeton normal refusé"; exit 1; }
  for mal in 'a"b' 'a$b' 'a;b' 'a b' 'a|b'; do ! jeton_sur "$mal" || { echo "  ÉCHEC jeton accepté : $mal"; exit 1; }; done
  export AGENT_SECRETS="A:generee:aucune:;JETON:saisie:bearer:"
  egal "porte du secret" "$(porte_secret JETON)" bearer
  egal "porte par défaut" "$(porte_secret AUTRE)" aucune
  [ "$echecs" -eq 0 ]
) || echecs=$((echecs + 1))

[ "$echecs" -eq 0 ] && echo "commun.sh : tests OK" || { echo "commun.sh : $echecs échec(s)"; exit 1; }
