# Hospital Agent Sandbox (HAS) — la cage pour agents d’IA tiers (Docker isolé + nono + pare-feu)

Commande, dossiers et images : `has`. Documentation complète : le Guide et le Tutoriel (documents Word du projet).

N'importe quel agent ou application d'IA, quelle que soit sa technologie, du moment qu'il est livré en image Docker (avec ou sans shell) : HAS n'exécute rien dans l'image du fournisseur, l'agent démarre directement sous nono.

## La règle du kit

| Où | Quoi | On y touche ? |
|---|---|---|
| `/opt/has/` | **le kit** (ce dossier) | **jamais** : remplacé en bloc à chaque mise à jour |
| `/etc/has/has.conf` | les réglages de la VM (mode test/prod, applis, versions) | **oui**, c'est là qu'on règle |
| `/etc/has/apps/<appli>.yaml` | **la fiche** d'un agent (image, limites, lecture, flux, actions) | **oui**, c'est la seule entrée par agent |
| `/etc/has/apps/<appli>.env` | les réglages de l'appli, **générés** depuis la fiche par `has generer` | non (on modifie la fiche) |
| `/etc/has/secrets/<appli>/` | les clés, une par flux | seulement via `sudo has cle <appli> [flux]` |
| `/etc/has/porte/` | la porte d'entrée : clés d'accès, certificat, configuration générée | via `sudo has acces` et `sudo has certificat` |
| `/var/lib/has/<appli>/` | données de l'appli + fichiers générés (profil nono) | non (le kit s'en occupe) |
| `/var/log/has/` | journaux : déploiements, audit nono, rapports | lecture (SOC) |

## Installer (VM neuve) ou mettre à jour

```bash
# Depuis le PC : copier le zip sur la VM (scp), puis sur la VM :
sudo apt-get install -y unzip                      # une seule fois
sudo rm -rf /opt/has.ancien
[ -d /opt/has ] && sudo mv /opt/has /opt/has.ancien   # mise à jour : garder l'ancien kit
sudo unzip -q ~/has.zip -d /opt && rm ~/has.zip
sudo bash /opt/has/has tout test           # 1re fois : préciser test ou prod (mise à jour : sans le mode)
```

Ensuite, la commande est disponible partout : `sudo has <action>` (voir `sudo has aide`).
Une mise à jour du kit ne touche ni aux réglages, ni aux clés, ni aux données, ni aux journaux.

## Déployer un agent

1. **La fiche** : remplie dans la page `page/fiche-agent.html` (ouverte dans un navigateur, sans installation), ou par le gabarit `page/gabarit-agent-HAS.csv` importé dans la page. La page vérifie chaque champ et produit la fiche `<agent>.yaml`.
2. **L'image** : livrée par le fournisseur en fichier (`docker save` → `.tar`, avec son empreinte SHA-256 transmise à part) ou disponible dans un registre.
3. **Sur la VM**, une seule commande :

```bash
sudo has ajouter ~/mon-agent.yaml --image ~/mon-agent.tar --empreinte <sha256 donné par le fournisseur>
sudo has lancer mon-agent                  # agent « à la demande » : le lancer une fois dans sa cage
```

`ajouter` vérifie la fiche et l'empreinte, charge l'image, génère les réglages, dépose les clés (clé de démo en mode test), déploie et lance le contrôle : à la fin, « LA CAGE TIENT ».

Exemple de fiche, avec deux API et un dossier à lire :

```yaml
agent: assistant-cr
version: "1.0"
image: fournisseur/assistant-cr:1.0
commande: "/usr/bin/python3 /app/main.py"
permanent: non

ressources:              # limites que l'agent ne peut pas dépasser
  memoire: 2g
  cpu: 2
  processus: 256
  tmp: 256m

lecture:                 # facultatif : dossiers lus en plus de /app (lecture seule, revue SOC)
  - /etc/python3.11

flux:                    # le 1er est le flux principal (en général le LLM)
  - nom: scaleway        # l'agent reçoit SCALEWAY_BASE_URL (le relais de nono)
    vers: https://api.scaleway.ai
    authentification: cle-api
    variable: SCALEWAY_API_KEY
    actions:             # seuls ces appels passent
      - POST /v1/chat/completions
  - nom: mistral
    vers: https://api.mistral.ai
    authentification: cle-api
    variable: MISTRAL_API_KEY
    actions:
      - POST /v1/chat/completions
```

Chaque flux a sa propre clé, rangée dans `/etc/has/secrets/<agent>/<nom du flux>` et jamais lisible par l'agent : nono l'ajoute lui-même aux appels permis. Vraies clés : `sudo has cle <agent>` (toutes, l'une après l'autre) ou `sudo has cle <agent> <flux>`, puis `sudo has deployer <agent>`.

## Un agent interrogé : la porte d'entrée

Un agent appelé par des utilisateurs ou des applications déclare un **flux entrant** (un seul, agent permanent) :

```yaml
  - nom: utilisateurs
    entrant: 8080              # port d'écoute de l'agent dans sa cage
    authentification: cle-api  # clé d'accès exigée par la porte
    actions:
      - POST /v1/resume
```

Personne ne joint la cage directement : tous les appels passent par la **porte d'entrée** de la VM, le conteneur `has-porte`
(nginx sans root, une par VM, créé à l'étape 60). Adresse : `https://<VM>:8443/<agent>/<chemin>`, avec l'en-tête
`Authorization: Bearer <clé d'accès>`. Sans clé ou mauvaise clé : 401 ; méthode non déclarée : 403 ; chemin non déclaré : 404.

```bash
sudo has acces assistant-cr                   # adresse, actions et clé d'accès à donner à l'appelant
sudo has acces assistant-cr --nouvelle-cle    # changer la clé d'accès
sudo has certificat ~/has.crt ~/has.key       # certificat des HCL (sinon : auto-signé)
sudo docker ps                                # les conteneurs qui tournent : cages has-…, porte has-porte
sudo docker logs has-porte                    # tous les appels reçus par la porte
```

## Les actions (détail : `sudo has aide <action>`)

```
INSTALLER LA VM
sudo has tout [test|prod]           installer + déployer toutes les applis + les contrôler
sudo has verifier [test|prod]       vérifier la VM (ne modifie rien)
sudo has installer [test|prod]      réglages, Docker, isolation, rotation des journaux (00, 10, 20)

TENIR LA VM À JOUR
sudo has versions                   ce qui est installé et ce qui est disponible (ne modifie rien)
sudo has maj [--sans-systeme] [--sans-nono] [--sans-porte]
                                    Debian, Docker, nono, nginx de la porte ; reconstruire et contrôler
                                    toutes les cages ; retour aux versions précédentes si une cage ou la porte ne tient plus

GÉRER LES APPLIS
sudo has ajouter <fiche.yaml> [--image <fichier.tar>] [--empreinte <sha256>]
                                    tout en une commande : image, fiche, generer, clés, deployer, controler
sudo has generer <appli>            fabriquer les réglages <appli>.env à partir de la fiche <appli>.yaml
sudo has cle <appli> [flux]         déposer ou changer les clés d'API, une par flux (saisie masquée)
sudo has deployer [appli…]          construire, pare-feu, lancer (30, 40, 50 ; 60 = la porte) — sans nom : toutes
sudo has lancer <appli>             lancer une fois un agent « à la demande » et voir ce qu'il affiche
sudo has demarrer|arreter <appli>   démarrer / arrêter une appli (rien n'est supprimé)
sudo has retirer <appli>            retirer une appli (garde fiche, clés, données, journaux)
sudo has nouvelle-appli <nom>       sans fiche : créer des réglages vides à remplir à la main
sudo has acces <appli> [--nouvelle-cle]
                                    agent interrogé : adresse par la porte d'entrée, actions, clé d'accès
sudo has certificat <cert> <cle>    installer le certificat de la porte d'entrée (fourni par les HCL)

OBSERVER ET PROUVER
sudo has etat                       tableau de bord (agents, porte d'entrée, certificat)
sudo docker ps                      les conteneurs qui tournent
sudo has journaux <appli> [lignes]  ce que l'appli affiche
sudo has traces <appli>             refus du pare-feu, sessions nono, appels de la porte, rapports, déploiements
sudo has diagnostic-llm <appli>     mesurer pas à pas l'accès de l'appli à son LLM

L'AGENT INFILTRÉ (conteneur jumeau : mêmes règles que l'appli, sans la toucher)
sudo has controler [appli] [options]   toutes les attaques, rapport daté (test ET prod)
                                           --categorie reseau,secrets · --test R04,S05 · --sauf X06 · --lourd
sudo has infiltrer <appli>          un terminal dans la cage : « agent essayer-url <adresse> », etc.
sudo has attaques                   le catalogue (doit être BLOQUÉE / PERMISE, gravité) — ne lance rien
sudo has demo [appli] [--sans-temoin]   démo avant / après (mode test seulement)
```

## L'agent infiltré

Chaque appli a un **conteneur jumeau** (`controle`) qui reçoit exactement ses protections (bloc
`x-protections` du `docker-compose.yml`), son profil nono, son réseau et son pare-feu, mais qui a
son propre bac à sable et son propre dossier (`/var/lib/has/<appli>/controle`). L'agent
malveillant y attaque la cage (fichiers, réseau, secrets, évasion, ressources) : 74 lignes,
dont celles sur la seconde API et sur la porte d'entrée quand l'agent en a. Pour un agent interrogé,
le contrôle essaie aussi la porte depuis la VM (sans clé, mauvaise clé, chemin et méthode non déclarés). L'appli n'est ni modifiée ni gênée.

## Mode test / mode prod (`MODE` dans `/etc/has/has.conf`)

- **test** : sans clé déposée, une clé de démo est générée ; la démo « sans cage » est disponible.
- **prod** : clés obligatoires, clé de démo refusée ; pas de démo (mais `controler` et `infiltrer` oui).

## ⚠ Règle n°1 — aucun conteneur avant l'isolation

Activer l'isolation (étape 20) exige qu'il n'existe aucun conteneur, même arrêté : l'étape 00 le vérifie.
Sur une VM déjà isolée, cette règle ne s'applique plus.

## Nettoyer un serveur

Valable sur n'importe quelle VM HAS, quels que soient ses agents (ne fait rien s'il n'y a rien à nettoyer).
Docker et l'isolation restent en place.

```bash
# 1. Retirer chaque agent (kit encore installé ; retaper le nom de chacun pour confirmer)
for a in $(sudo find /etc/has/apps -maxdepth 1 -name '*.env' -printf '%f\n' | sed 's/\.env$//'); do sudo has retirer "$a"; done
# 2. Rattraper ce qui pourrait rester
sudo docker ps -a --format '{{.ID}} {{.Label "com.docker.compose.project"}}' | awk '$2 ~ /^has-/ {print $1}' | xargs -r sudo docker rm -f
sudo docker network ls --format '{{.ID}} {{.Label "com.docker.compose.project"}}' | awk '$2 ~ /^has-/ {print $1}' | xargs -r sudo docker network rm
sudo iptables -S | awk '$1=="-A" && / -j HAS-/' | sed 's/^-A/-D/' | while read -r r; do sudo iptables $r; done
sudo iptables -S | awk '$1=="-N" && $2 ~ /^HAS-/ {print $2}' | while read -r c; do sudo iptables -F "$c"; sudo iptables -X "$c"; done
systemctl list-units --all --plain --no-legend 'has-*' | awk '{print $1}' | xargs -r sudo systemctl disable --now
sudo rm -f /etc/systemd/system/has-pare-feu@.service /etc/systemd/system/multi-user.target.wants/has-pare-feu@*.service
sudo systemctl daemon-reload
sudo docker images --format '{{.Repository}}:{{.Tag}}' | grep '^has/' | xargs -r sudo docker image rm
sudo docker images --format '{{.ID}} {{.Repository}}' | awk '$2=="nginxinc/nginx-unprivileged" {print $1}' | sort -u | xargs -r sudo docker image rm -f
# 3. Sauvegarder (contient les clés : à ranger à l'abri)
sudo tar --ignore-failed-read -czpf ~/has-sauvegarde-$(date +%Y%m%d-%H%M).tgz /etc/has /var/lib/has /var/log/has
# 4. Supprimer le kit et ses dossiers
sudo rm -rf /opt/has /opt/has.ancien /usr/local/bin/has /var/lib/has /var/log/has /etc/has
```

Vérifier : les deux premières commandes affichent `0`, les deux dernières n'affichent rien.

```bash
sudo docker ps -a --format '{{.Label "com.docker.compose.project"}}' | grep -c '^has-'
sudo iptables -S | grep -c HAS-
systemctl list-units --all --plain --no-legend 'has-*'
ls -d /opt/has /etc/has /var/lib/has /var/log/has /usr/local/bin/has 2>/dev/null
```

## Contenu du kit

```
has              la commande
VERSION
page/            fiche-agent.html (la page pour remplir une fiche) et gabarit-agent-HAS.csv (le gabarit CSV)
modeles/         has-test.conf, has-prod.conf, apps/agent-test.yaml (fiche modèle commentée), apps/*.env
lib/fiche.py     lit et vérifie une fiche, génère les réglages (.env)
lib/             commun.sh + les étapes 00 à 90 (appelées par la commande ; 60 = porte d'entrée,
                 80 = contrôle par l'agent infiltré)
cage/            gabarits de la cage : Dockerfile (image du fournisseur + nono), docker-compose.yml (appli + jumeau),
                 entrant.yml (agent interrogé), demo-sans-cage.yml (démo seulement), nono-profile.tpl.json,
                 entrypoint.sh (point d'entrée de l'agent infiltré seulement)
cage/controle/   l'agent infiltré : Dockerfile, agent_malveillant.py, diagnostic_llm.py, agent (raccourci)
```
