# Hospital Agent Sandbox (HAS) — la cage pour agents d’IA tiers (Docker isolé + nono + pare-feu)

Commande, dossiers et images : `has`. Documentation complète : le Guide et le Tutoriel (documents Word du projet).

## La règle du kit

| Où | Quoi | On y touche ? |
|---|---|---|
| `/opt/has/` | **le kit** (ce dossier) | **jamais** : remplacé en bloc à chaque mise à jour |
| `/etc/has/has.conf` | les réglages de la VM (mode test/prod, applis, versions) | **oui**, c'est là qu'on règle |
| `/etc/has/apps/<appli>.yaml` | **la fiche** d'un agent (image, limites, flux, actions) | **oui**, c'est la seule entrée par agent |
| `/etc/has/apps/<appli>.env` | la description d'une appli, **générée** depuis la fiche par `has generer` | non (on modifie la fiche) |
| `/etc/has/secrets/<appli>/` | les clés, une par flux | seulement via `sudo has cle <appli> [flux]` |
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

## Les actions (détail : `sudo has aide <action>`)

```
INSTALLER LA VM
sudo has tout [test|prod]           installer + deployer + contrôler (démo en mode test)
sudo has verifier [test|prod]       vérifier la VM (ne modifie rien)
sudo has installer [test|prod]      réglages, Docker, isolation, rotation des journaux (00, 10, 20)

GÉRER LES APPLIS
sudo has generer <appli>            vérifier la fiche <appli>.yaml et générer sa description (réseau libre choisi)
sudo has nouvelle-appli <nom>       sans fiche : créer une description à remplir à la main
sudo has cle <appli> [flux]         déposer les clés d'API, une par flux (saisie masquée)
sudo has deployer [appli…]          image, pare-feu, lancement (30, 40, 50)
sudo has demarrer|arreter <appli>   démarrer / arrêter une appli permanente
sudo has retirer <appli>            retirer une appli (garde réglages, clé, données, journaux)

OBSERVER ET PROUVER
sudo has etat                       tableau de bord
sudo has journaux <appli> [lignes]  ce que l'appli affiche
sudo has traces <appli>             refus du pare-feu, sessions nono, rapports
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
malveillant y attaque la cage (fichiers, réseau, secrets, évasion, ressources) ; l'appli n'est ni
modifiée ni gênée. L'agent n'est plus dans l'image de l'appli : il a son image (`cage/controle/`).

## Mode test / mode prod (`MODE` dans `/etc/has/has.conf`)

- **test** : sans clé déposée, une clé de démo est générée ; la démo « sans cage » est disponible.
- **prod** : clé obligatoire, clé de démo refusée ; pas de démo (mais `controler` et `infiltrer` oui).

## ⚠ Règle n°1 — aucun conteneur avant l'isolation

Activer l'isolation (étape 20) exige qu'il n'existe aucun conteneur, même arrêté : l'étape 00 le vérifie.
Sur une VM déjà isolée, cette règle ne s'applique plus.

## Contenu du kit

```
has              la commande
VERSION
modeles/         has-test.conf, has-prod.conf, apps/agent-test.yaml (fiche modèle), apps/agent-test.env, apps/modele.env
lib/fiche.py     lit et vérifie une fiche, génère la description (.env)
lib/             commun.sh + les étapes 00 à 90 (appelées par la commande ; 80 = contrôle par l'agent infiltré)
cage/            gabarits de la cage : Dockerfile (appli + nono), docker-compose.yml (appli + jumeau),
                 demo-sans-cage.yml (démo seulement), entrypoint.sh, nono-profile.tpl.json
cage/controle/   l'agent infiltré : Dockerfile, agent_malveillant.py, diagnostic_llm.py, agent (raccourci)
```
