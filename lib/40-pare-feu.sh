#!/usr/bin/env bash
# 40-pare-feu.sh — 2e mur réseau (en plus de l'allowlist nono) :
# le bac à sable ne peut sortir QUE vers les IP des flux déclarés (le LLM, les autres API) en 443. Tout le reste est
# refusé et journalisé (préfixe "SAGE-REFUS" dans le journal noyau).
# Rendu persistant au redémarrage via un service systemd.
#   Appelé par : sudo sage deployer <appli> | tout, et au démarrage de la VM (service systemd)
#   Retirer les règles d'une appli : sudo bash /opt/sage/lib/40-pare-feu.sh <appli> --retirer

source "$(dirname "$0")/commun.sh"
exiger_root
charger_config
charger_appli "${1:-}"

CHAINE="SAGE-${APP_NOM:0:15}"
UNITE="sage-pare-feu@${APP_NOM}.service"

titre "40 — Pare-feu du bac à sable : $APP_NOM ($CAGE_SUBNET)"

retirer() {
  iptables -D DOCKER-USER -s "$CAGE_SUBNET" -j "$CHAINE" 2>/dev/null || true
  iptables -D INPUT -s "$CAGE_SUBNET" -j "$CHAINE-HOTE" 2>/dev/null || true
  for c in "$CHAINE" "$CHAINE-HOTE"; do
    iptables -F "$c" 2>/dev/null || true
    iptables -X "$c" 2>/dev/null || true
  done
}

if [ "${2:-}" = "--retirer" ] || [ "$PARE_FEU_ACTIF" != "oui" ]; then
  retirer
  systemctl disable --now "$UNITE" >/dev/null 2>&1 || true
  avert "règles de pare-feu retirées pour $APP_NOM"
  exit 0
fi

iptables -L DOCKER-USER -n >/dev/null 2>&1 || erreur "chaîne de pare-feu DOCKER-USER absente : Docker ne tourne pas ou a été réinitialisé" "sudo systemctl restart docker ; puis relancer"

# IP actuelles de chaque flux (⚠ si un fournisseur change d'IP, relancer ce script ;
# l'allowlist nono, elle, filtre par nom et reste la frontière principale)
IPS=(); HOTES=()
for ((i = 1; i <= FLUX_NB; i++)); do
  H="FLUX_${i}_HOTE"; H="${!H}"
  mapfile -t IPS_H < <(getent ahostsv4 "$H" | awk '{print $1}' | sort -u)
  [ "${#IPS_H[@]}" -gt 0 ] || erreur "impossible de trouver l'adresse de $H (flux de la fiche) : rien n'a été ouvert" "vérifier l'orthographe de la destination dans la fiche, et le DNS de la VM : getent hosts $H"
  IPS+=("${IPS_H[@]}"); HOTES+=("$H (${IPS_H[*]})")
done
mapfile -t IPS < <(printf '%s\n' "${IPS[@]}" | sort -u)

retirer

# Agent interrogé (flux entrant) : le trafic ENTRE conteneurs de son réseau doit passer par le pare-feu
# (Docker ferme déjà ce réseau, enable_icc=false ; on s'assure que le noyau filtre bien le trafic des ponts)
if [ -n "$ENTRANT_PORT" ]; then
  modprobe br_netfilter 2>/dev/null || true
  sysctl -qw net.bridge.bridge-nf-call-iptables=1 || erreur "impossible d'activer le filtrage du trafic entre conteneurs (br_netfilter)" "sudo modprobe br_netfilter ; puis relancer" "$CORR_SYSTEME"
fi

# Sorties du bac à sable vers l'extérieur (trafic routé → DOCKER-USER)
iptables -N "$CHAINE"
if [ -n "$ENTRANT_PORT" ]; then
  # Seule entrée permise : la porte d'entrée (.5) vers le port déclaré du bac à sable (.10), et ses réponses.
  # ACCEPT (et non RETURN) : sinon la fermeture du réseau par Docker (icc=false) les bloquerait ensuite.
  iptables -A "$CHAINE" -s "$PORTE_IP" -d "$CAGE_IP" -p tcp --dport "$ENTRANT_PORT" -j ACCEPT
  iptables -A "$CHAINE" -s "$CAGE_IP" -d "$PORTE_IP" -p tcp --sport "$ENTRANT_PORT" -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT
fi
iptables -A "$CHAINE" -m conntrack --ctstate ESTABLISHED,RELATED -j RETURN
iptables -A "$CHAINE" -d 169.254.169.254 -j LOG --log-prefix "SAGE-REFUS IMDS " -m limit --limit 10/min
iptables -A "$CHAINE" -d 169.254.169.254 -j DROP
for ip in "${IPS[@]}"; do
  iptables -A "$CHAINE" -d "$ip" -p tcp --dport 443 -j RETURN
done
iptables -A "$CHAINE" -j LOG --log-prefix "SAGE-REFUS " -m limit --limit 30/min
iptables -A "$CHAINE" -j DROP
iptables -I DOCKER-USER -s "$CAGE_SUBNET" -j "$CHAINE"

# Accès du bac à sable aux services de la VM elle-même (SSH, etc.) → interdit
iptables -N "$CHAINE-HOTE"
iptables -A "$CHAINE-HOTE" -m conntrack --ctstate ESTABLISHED,RELATED -j RETURN
iptables -A "$CHAINE-HOTE" -j LOG --log-prefix "SAGE-REFUS HOTE " -m limit --limit 10/min
iptables -A "$CHAINE-HOTE" -j DROP
iptables -I INPUT -s "$CAGE_SUBNET" -j "$CHAINE-HOTE"

ok "sortie autorisée uniquement en 443 vers : ${HOTES[*]}"
ok "IMDS Azure (169.254.169.254) bloquée"
ok "accès du bac à sable à la VM elle-même bloqué"
[ -z "$ENTRANT_PORT" ] || ok "entrée permise seulement depuis la porte d'entrée ($PORTE_IP) vers $CAGE_IP:$ENTRANT_PORT"

# Persistance : réappliquer après chaque démarrage de Docker
cat > /etc/systemd/system/sage-pare-feu@.service <<EOF
[Unit]
Description=Pare-feu SAGE pour l'appli %i
After=docker.service
Requires=docker.service

[Service]
Type=oneshot
ExecStart=/bin/bash $RACINE/lib/40-pare-feu.sh %i
RemainAfterExit=yes

[Install]
WantedBy=multi-user.target
EOF
systemctl daemon-reload
systemctl enable "$UNITE" >/dev/null 2>&1
ok "règles rendues persistantes ($UNITE)"
