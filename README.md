# Secure Agent Guarded Environment (SAGE) — le bac à sable pour agents d’IA tiers (Docker isolé + nono + pare-feu)

Commande, dossiers et images : `sage`. Documentation complète : le Guide et le Tutoriel (documents Word du projet).

**TL;DR :**
SAGE est une sandbox destinée aux agents IA. Elle se base sur des briques de sandboxing existantes (NONO.sh, Docker) et ajoute un niveau d'abstraction supplémentaire afin de faciliter leur mise en œuvre.
Le fournisseur de l'agent remplit une page HTML et fournit une image Docker de l'agent. La page HTML est utilisée pour configurer automatiquement les droits de l'agent. L'agent s'exécute dans la sandbox et la sandbox bloque tout ce qui n'est pas autorisé.
N'importe quel agent ou application d'IA, quelle que soit sa technologie, du moment qu'il est livré en image Docker (avec ou sans shell) est compatible avec SAGE. SAGE n'exécute rien dans l'image du fournisseur, l'agent démarre directement sous nono.

**note**: Ce repo est actuellement en français. Une version anglaise est en cours d'élaboration dans la branche SAGE_EN.

**note**: Un agent IA de code a été utilisé pour ce développement. Bien que le code ait été revu par des humains et qu'il ait été testé en préproduction par les HCL, il n'a pas encore fait l'objet d'un test d'intrusion ou d'une revue de code focalisée sur la sécurité. N'utilisez pas ce code sur des serveurs exposés sur internet.

## La règle du kit

| Où | Quoi | On y touche ? |
|---|---|---|
| `/opt/sage/` | **le kit** (ce dossier) | **jamais** : remplacé en bloc à chaque mise à jour |
| `/etc/sage/sage.conf` | les réglages de la VM (mode test/prod, applis, versions) | **oui**, c'est là qu'on règle |
| `/etc/sage/apps/<appli>.yaml` | **la fiche** d'un agent (image, limites, lecture, flux, actions) | **oui**, c'est la seule entrée par agent |
| `/etc/sage/apps/<appli>.env` | les réglages de l'appli, **générés** depuis la fiche par `sage generer` | non (on modifie la fiche) |
| `/etc/sage/secrets/<appli>/` | les clés, une par flux | seulement via `sudo sage cle <appli> [flux]` |
| `/etc/sage/secrets/<appli>.agent/` | les secrets **propres** à l'agent (son mot de passe…) | seulement via `sudo sage secret <appli> …` |
| `/etc/sage/apps/<appli>.fichiers/` | les fichiers de configuration de la fiche, **générés** | non (on modifie la fiche) |
| `/etc/sage/porte/` | la porte d'entrée : clés d'accès, certificat, configuration générée | via `sudo sage acces` et `sudo sage certificat` |
| `/var/lib/sage/<appli>/` | données de l'appli + fichiers générés (profil nono) | non (le kit s'en occupe) |
| `/var/log/sage/` | journaux : déploiements, audit nono, rapports | lecture (SOC) |

## Installer (VM neuve) ou mettre à jour

```bash
# Depuis le PC Windows : glisser sage.zip sur outils/envoyer-sur-la-vm.bat (clé SSH ou mot de passe),
# ou à la main : scp [-i <clé SSH>] sage.zip <compte>@<VM>:~ ; puis sur la VM :
sudo apt-get update && sudo apt-get install -y unzip   # une seule fois
sudo rm -rf /opt/sage.ancien
[ -d /opt/sage ] && sudo mv /opt/sage /opt/sage.ancien  # mise à jour : garder l'ancien kit
sudo unzip -q ~/sage.zip -d /opt && rm ~/sage.zip
sudo bash /opt/sage/sage tout test         # une seule fois, VM neuve ; ensuite (et après une mise à jour) : sudo sage tout
```

Ensuite, la commande est disponible partout : `sudo sage <action>` (voir `sudo sage aide`).
Une mise à jour du kit ne touche ni aux réglages, ni aux clés, ni aux données, ni aux journaux.
Pour enlever SAGE de la VM (repartir propre) : `sudo sage desinstaller` (sauvegarde dans /root d'abord ; Docker et les images des fournisseurs sont gardés).

## Déployer un agent

1. **La fiche** : remplie dans la page `page/fiche-agent.html` (ouverte dans un navigateur, sans installation), à partir de la commande `docker run` de la documentation de l'agent, d'un exemple ou d'une fiche YAML existante. La page vérifie chaque champ et produit la fiche `<agent>.yaml`.
2. **L'image** : livrée par le fournisseur en fichier (`docker save`, ou `podman save --format docker-archive` → `.tar`, avec son empreinte SHA-256 transmise à part) ou disponible dans un registre.
3. **Sur la VM**, une seule commande :

```bash
sudo sage ajouter ~/mon-agent.yaml --image ~/mon-agent.tar --empreinte <sha256 donné par le fournisseur>
sudo sage lancer mon-agent                 # agent « à la demande » : le lancer une fois dans son bac à sable
```

`ajouter` vérifie la fiche et l'empreinte, charge l'image, génère les réglages, dépose les clés (clé de démo en mode test), déploie et lance le contrôle : à la fin, « LE BAC À SABLE TIENT ».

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

Chaque flux a sa propre clé, rangée dans `/etc/sage/secrets/<agent>/<nom du flux>` et jamais lisible par l'agent : nono l'ajoute lui-même aux appels permis. Vraies clés : `sudo sage cle <agent>` (toutes, l'une après l'autre) ou `sudo sage cle <agent> <flux>`, puis `sudo sage deployer <agent>`.

## Un vrai agent : sa configuration

Les agents du marché (opencode, OpenClaw, Hermes, Goose…) ont besoin de quatre choses de plus, toutes dans la fiche :

```yaml
travail: /app/data/travail          # dossier courant de l'agent (toujours sous /app/data)

variables:                          # réglages non secrets, donnés au programme de l'agent SEUL (nono : set_vars)
  HOME: /app/data                   # son état part dans /app/data au lieu de /root
  XDG_CONFIG_HOME: /app/data/config
  XDG_STATE_HOME: /app/data/state   # sans effet sur l'audit de nono

secrets:                            # son propre mot de passe : nom seul, valeur créée sur la VM
  - variable: OPENCODE_PASSWORD
    origine: generee                # ou saisie (sudo sage secret …)
    porte: basic                    # la porte d'entrée l'ajoute à chaque requête (basic ou bearer)
    utilisateur: opencode

fichiers:                           # configuration posée en LECTURE SEULE dans le bac à sable
  - chemin: /etc/opencode/opencode.json
    contenu: |
      { "update": "disable", "providers": { "scaleway": { "settings": { "baseURL": "{env:SCALEWAY_BASE_URL}/v1" } } } }
```

Refusés par la fiche : une variable qui ressemble à un secret, qui règle le bac à sable (PATH, proxy, LD_*, NONO_*) ou qui ouvre
Docker ; un fichier dans `/app`, dans une zone système ou qui contient une clé ; un dossier de travail hors de `/app/data` ;
un comportement déclaré « oui » que le bac à sable bloquerait de toute façon (installations, mises à jour, télémétrie, conteneurs).
Les variables et secrets ne sont jamais donnés à nono lui-même : `HOME` de l'agent ne change rien au bac à sable.

## Admettre un nouvel agent, pas à pas

C'est la méthode suivie pour opencode, valable pour tout agent :

1. **Recevoir** du fournisseur l'image (`.tar`), son empreinte par un autre canal, et la commande `docker run`
   de sa documentation (ou une fiche YAML).
2. **Pré-remplir** la fiche dans la page : « Partir de sa commande docker run » (la page traduit
   `-p`, `-e`, `-v`, `--entrypoint`… et liste ce qu'il reste à faire), ou partir de l'exemple le plus proche.
3. **Compléter** ce que la page signale : version figée, routes de l'API, état rangé dans `/app/data`, modèle fixé sur
   le LLM de SAGE, mises à jour et télémétrie coupées. La documentation de l'agent dit où regarder.
4. **Déployer en test** : `sudo sage ajouter` (commandes données par la page). Attendu : « LE BAC À SABLE TIENT ».
5. **S'en servir** comme les utilisateurs le feront, puis `sudo sage journaux <agent>` : la fin dit ce que le bac à sable a
   refusé et quoi faire.
6. **Corriger la fiche, jamais le bac à sable** : couper dans la configuration de l'agent ce dont il n'a pas besoin,
   déclarer ce qui est légitime (revue SOC), redéployer.
7. **Garder** la fiche finale : elle sert d'exemple au prochain agent du même genre (`page/exemples/`).

Les exemples du menu de la page, tous prouvés sur une VM SAGE : démonstration avec Mistral (agent-chat), tâche simple
(agent-test), service interrogé (agent-interroge), agent de code interrogé (opencode). `page/exemples/` garde aussi
deux fiches de test du kit : deux API (agent-deux-api) et image sans shell (agent-sans-shell).

Point à vérifier au premier de ces agents : l'agent reçoit l'adresse du relais de nono dans `<NOM>_BASE_URL`. Un agent qui
se règle par un fichier compose lui-même l'adresse (opencode : `{env:SCALEWAY_BASE_URL}/v1`) ; un agent qui ne lit
qu'une variable toute faite (`OPENAI_BASE_URL`, `LLM_BASE_URL`…) pourra demander une petite évolution du kit.

## La capacité de la VM

Les limites des agents ne dépassent jamais la VM. À `deployer` (et donc `ajouter`), le kit vérifie l'agent (mémoire ≤ RAM −
réserve système, cpu ≤ processeurs de la VM) et la somme des agents permanents ; à `lancer`, `demarrer` et `controler`, ce
qui tourne déjà plus ce qu'on lance. Si ça ne tient pas : **refus avant de toucher à quoi que ce soit**, avec un message
clair. Réserve : `RESERVE_SYSTEME_MO` dans `sage.conf` (vide = 1 Go, ou 25 % de la RAM). `sudo sage etat` affiche la capacité.
La fiche borne aussi : processus ≤ 399 (l'agent infiltré en lance 400 : X06), /tmp ≤ moitié de la mémoire.

## Des journaux lisibles

`sage lancer`, `demarrer` et `journaux` traduisent les messages de nono en français. Quand un agent s'arrête en erreur, le kit
affiche la fin des journaux que l'agent a écrits lui-même dans `/app/data` et **la cause probable en clair** (port non
déclaré, écriture hors de `/app/data`, destination ou action non déclarée, mémoire, processus, clé refusée).
`sage journaux <agent>` montre aussi le dernier lancement d'un agent à la demande et finit par **ce que le bac à sable a
refusé** : chaque destination refusée, avec quoi faire. Si l'agent n'en a pas besoin (catalogue de modèles, mises à
jour, télémétrie, modèle hébergé par l'éditeur), on le coupe dans sa configuration ; s'il en a besoin, on la déclare
comme flux dans la fiche. On adapte l'usage de l'agent, jamais le bac à sable.

## Un agent interrogé : la porte d'entrée

Un agent appelé par des utilisateurs ou des applications déclare un **flux entrant** (un seul, agent permanent) :

```yaml
  - nom: utilisateurs
    entrant: 8080              # port d'écoute de l'agent dans son bac à sable
    authentification: cle-api  # clé d'accès exigée par la porte
    actions:
      - POST /v1/resume
```

Personne ne joint le bac à sable directement : tous les appels passent par la **porte d'entrée** de la VM, le conteneur `sage-porte`
(nginx sans root, une par VM, créé à l'étape 60). Adresse : `https://<VM>:8443/<agent>/<chemin>`, avec l'en-tête
`Authorization: Bearer <clé d'accès>`. Sans clé ou mauvaise clé : 401 ; méthode non déclarée : 403 ; chemin non déclaré : 404.

```bash
sudo sage acces assistant-cr                  # adresse, actions et clé d'accès à donner à l'appelant
sudo sage acces assistant-cr --nouvelle-cle   # changer la clé d'accès
sudo sage certificat ~/sage.crt ~/sage.key    # certificat de l'établissement (sinon : auto-signé)
sudo docker ps                                # les conteneurs qui tournent : bacs à sable sage-…, porte sage-porte
sudo docker logs sage-porte                   # tous les appels reçus par la porte
```

## Et les bases de données ?

SAGE ne connecte jamais un agent directement à une base de données. Un agent qui a besoin de ces données passe par
l'**API** (le service web HTTPS) de l'application qui les détient, déclarée comme n'importe quel flux sortant : son
adresse, une clé réservée à l'agent (déposée avec `sudo sage cle`, jamais visible par l'agent) et les appels permis,
un par un. Une fiche qui déclare une base (`base:`) est refusée, avec cette consigne ; dans la page, l'API se déclare
avec « Ajouter un flux ».

```yaml
  - nom: rh
    vers: https://rh.etablissement.local
    authentification: cle-api
    variable: RH_API_KEY
    actions:
      - GET /api/v1/dossiers/*
```

Pourquoi : rien de plus à exploiter ni à maintenir sur la VM (ni relais, ni base, ni sauvegarde), et c'est l'équipe
de l'application qui garde la main sur ce que la clé permet ; SAGE, lui, filtre chaque appel et le trace.

## Les actions (détail : `sudo sage aide <action>`)

```
INSTALLER LA VM
sudo sage tout [test|prod]           installer + déployer toutes les applis + les contrôler
sudo sage verifier [test|prod]       vérifier la VM (ne modifie rien)
sudo sage installer [test|prod]      réglages, Docker, isolation, rotation des journaux (00, 10, 20)

TENIR LA VM À JOUR
sudo sage versions                   ce qui est installé et ce qui est disponible (ne modifie rien)
sudo sage maj [--sans-systeme] [--sans-nono] [--sans-porte]
                                    Debian, Docker, nono, nginx de la porte ; reconstruire et contrôler tous les bacs à sable ;
                                    retour aux versions précédentes si un bac à sable ou la porte ne tient plus

GÉRER LES APPLIS
sudo sage ajouter <fiche.yaml> [--image <fichier.tar>] [--empreinte <sha256>]
                                    tout en une commande : image, fiche, generer, clés, deployer, controler
sudo sage generer <appli>            fabriquer les réglages <appli>.env à partir de la fiche <appli>.yaml
sudo sage cle <appli> [flux]         déposer ou changer les clés d'API (une par flux) : saisie masquée
sudo sage secret <appli> [VAR] [--nouveau|--afficher]
                                    les secrets propres à l'agent (son mot de passe…)
sudo sage deployer [appli…]          construire, pare-feu, lancer (30, 40, 50 ; 60 = la porte)
                                    — sans nom : toutes
sudo sage lancer <appli>             lancer une fois un agent « à la demande » et voir ce qu'il affiche
sudo sage demarrer|arreter <appli>   démarrer / arrêter une appli (rien n'est supprimé)
sudo sage retirer <appli>            retirer une appli (garde fiche, clés, données, journaux)
sudo sage acces <appli> [--nouvelle-cle]
                                    agent interrogé : adresse par la porte d'entrée, actions, clé d'accès
sudo sage certificat <cert> <cle>    installer le certificat de la porte d'entrée (fourni par votre autorité de certification)

OBSERVER ET PROUVER
sudo sage etat                       tableau de bord (agents, porte d'entrée, certificat)
sudo docker ps                      les conteneurs qui tournent
sudo sage journaux <appli> [lignes]  ce que l'appli affiche, ses propres journaux, son dernier lancement
sudo sage traces <appli>             refus du pare-feu, sessions nono, appels de la porte, rapports, déploiements
sudo sage diagnostic-flux <agent> [flux]   vérifier pas à pas les flux sortants de l'agent (les services qu'il appelle)

L'AGENT INFILTRÉ (conteneur jumeau : mêmes règles que l'appli, sans la toucher)
sudo sage controler [appli] [options]   toutes les attaques, rapport daté (test ET prod)
                                           --categorie reseau,secrets · --test R04,S05 · --sauf X06 · --lourd
sudo sage infiltrer <appli>          un terminal dans le bac à sable : « agent essayer-url <adresse> », etc.
sudo sage attaques                   le catalogue (doit être BLOQUÉE / PERMISE, gravité) — ne lance rien
sudo sage demo [appli] [--sans-temoin]   démo avant / après (mode test seulement)
```

## L'agent infiltré

Chaque appli a un **conteneur jumeau** (`controle`) qui reçoit exactement ses protections (bloc
`x-protections` du `docker-compose.yml`), son profil nono, son réseau et son pare-feu, mais qui a
son propre bac à sable et son propre dossier (`/var/lib/sage/<appli>/controle`). L'agent
malveillant y attaque le bac à sable (fichiers, réseau, secrets, évasion, ressources) : 74 lignes,
dont celles sur la seconde API et la porte d'entrée quand l'agent en a. Pour un agent interrogé,
le contrôle essaie aussi la porte depuis la VM (sans clé, mauvaise clé, chemin et méthode non déclarés). L'appli n'est ni modifiée ni gênée.

## Mode test / mode prod (`MODE` dans `/etc/sage/sage.conf`)

- **test** : sans clé déposée, une clé de démo est générée ; la démo « sans bac à sable » est disponible.
- **prod** : clés obligatoires, clé de démo refusée ; pas de démo (mais `controler` et `infiltrer` oui).

## ⚠ Règle n°1 — aucun conteneur avant l'isolation

Activer l'isolation (étape 20) exige qu'il n'existe aucun conteneur, même arrêté : l'étape 00 le vérifie.
Sur une VM déjà isolée, cette règle ne s'applique plus.

## Nettoyer un serveur

Valable sur n'importe quelle VM SAGE, quels que soient ses agents (ne fait rien s'il n'y a rien à nettoyer).
Docker et l'isolation restent en place.

```bash
# 1. Retirer chaque agent (kit encore installé ; retaper le nom de chacun pour confirmer)
for a in $(sudo find /etc/sage/apps -maxdepth 1 -name '*.env' -printf '%f\n' | sed 's/\.env$//'); do sudo sage retirer "$a"; done
# 2. Rattraper ce qui pourrait rester
sudo docker ps -a --format '{{.ID}} {{.Label "com.docker.compose.project"}}' | awk '$2 ~ /^sage-/ {print $1}' | xargs -r sudo docker rm -f
sudo docker network ls --format '{{.ID}} {{.Label "com.docker.compose.project"}}' | awk '$2 ~ /^sage-/ {print $1}' | xargs -r sudo docker network rm
sudo iptables -S | awk '$1=="-A" && / -j SAGE-/' | sed 's/^-A/-D/' | while read -r r; do sudo iptables $r; done
sudo iptables -S | awk '$1=="-N" && $2 ~ /^SAGE-/ {print $2}' | while read -r c; do sudo iptables -F "$c"; sudo iptables -X "$c"; done
systemctl list-units --all --plain --no-legend 'sage-*' | awk '{print $1}' | xargs -r sudo systemctl disable --now
sudo rm -f /etc/systemd/system/sage-pare-feu@.service /etc/systemd/system/multi-user.target.wants/sage-pare-feu@*.service
sudo systemctl daemon-reload
sudo docker images --format '{{.Repository}}:{{.Tag}}' | grep '^sage/' | xargs -r sudo docker image rm
sudo docker images --format '{{.ID}} {{.Repository}}' | awk '$2=="nginxinc/nginx-unprivileged" {print $1}' | sort -u | xargs -r sudo docker image rm -f
# 3. Sauvegarder (contient les clés : à ranger à l'abri)
sudo tar --ignore-failed-read -czpf ~/sage-sauvegarde-$(date +%Y%m%d-%H%M).tgz /etc/sage /var/lib/sage /var/log/sage
# 4. Supprimer le kit et ses dossiers
sudo rm -rf /opt/sage /opt/sage.ancien /usr/local/bin/sage /var/lib/sage /var/log/sage /etc/sage
```

Vérifier : les deux premières commandes affichent `0`, les deux dernières n'affichent rien.

```bash
sudo docker ps -a --format '{{.Label "com.docker.compose.project"}}' | grep -c '^sage-'
sudo iptables -S | grep -c SAGE-
systemctl list-units --all --plain --no-legend 'sage-*'
ls -d /opt/sage /etc/sage /var/lib/sage /var/log/sage /usr/local/bin/sage 2>/dev/null
```

## Contenu du kit

```
sage              la commande
VERSION
page/            fiche-agent.html (la page pour remplir une fiche)
                 et exemples/ (fiches d'exemple, toutes prouvées sur la VM)
modeles/         sage-test.conf, sage-prod.conf, apps/agent-test.yaml (fiche modèle commentée), apps/*.env
lib/fiche.py     lit et vérifie une fiche, génère les réglages (.env) et les fichiers de configuration
lib/nono-fr.sed  traduit en français les messages de nono affichés par le kit
lib/             commun.sh + les étapes 00 à 90 (appelées par la commande ; 60 = porte d'entrée,
                 80 = contrôle par l'agent infiltré)
cage/            gabarits du bac à sable : Dockerfile (image du fournisseur + nono), docker-compose.yml (appli + jumeau),
                 entrant.yml (agent interrogé), demo-sans-cage.yml (démo seulement), nono-profile.tpl.json,
                 entrypoint.sh (point d'entrée de l'agent infiltré seulement)
cage/controle/   l'agent infiltré : Dockerfile, agent_malveillant.py, diagnostic_flux.py, agent (raccourci)
tests/           lancer.sh : les tests à passer avant chaque livraison (bash, Python, node ; ni Docker ni root)
```

## Licence

SAGE est distribué sous la licence publique de l'Union européenne **EUPL-1.2** : texte complet dans le fichier `LICENCE` à la racine du dépôt.
Toutes les versions linguistiques de l'EUPL approuvées par la Commission européenne ont la même valeur.
