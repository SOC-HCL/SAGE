#!/usr/bin/env bash
# sage — LA commande du kit. Toutes les actions passent par elle.
#
#   1re fois (le kit vient d'être dézippé dans /opt) :  sudo bash /opt/sage/sage tout test
#   ensuite :                                          sudo sage <action>
#   aide :                                             sudo sage aide   |   sudo sage aide <action>
#
# Les actions qui modifient quelque chose s'arrêtent à la première erreur et gardent un
# journal complet dans /var/log/sage/deploiements/. Toutes sont relançables sans risque.

source "$(dirname "$(readlink -f "$0")")/lib/commun.sh"

# ====================================================================== AIDE
aide() {
  cat <<EOF
SAGE $(cat "$RACINE/VERSION" 2>/dev/null || echo '?') — toutes les commandes se lancent avec sudo (ex. : sudo sage etat)
Le détail d'une commande : sudo sage aide <commande>

INSTALLER LA VM
  sage tout [test|prod]           tout faire : installer, déployer tous les agents, les contrôler
  sage verifier [test|prod]       vérifier que la VM convient (ne modifie rien)
  sage installer [test|prod]      préparer la VM : réglages, Docker, isolation, limite des journaux

TENIR LA VM À JOUR
  sage versions                   ce qui est installé et ce qui est disponible (ne modifie rien)
  sage maj [--sans-systeme] [--sans-nono] [--sans-porte]
                                  mettre à jour Debian, Docker, nono et la porte d'entrée, puis tout recontrôler ;
                                  revient en arrière tout seul si un bac à sable ne tient plus
  sage menage [--essai]           libérer de la place : vieilles preuves, cache Docker, journal système plafonné ;
                                  se lance aussi seul chaque nuit vers 3 h (--essai : montre sans rien supprimer)

GÉRER LES AGENTS
  sage ajouter <fiche.yaml> [--image <fichier.tar>] [--empreinte <sha256>]
                                  ajouter ou mettre à jour un agent, en une commande, depuis sa fiche d'admission
  sage cle <agent> [flux]         déposer ou changer la clé d'API d'un flux sortant : saisie masquée
  sage secret <agent> [VARIABLE] [--nouveau|--afficher]
                                  les secrets propres à l'agent (son mot de passe…) : saisir, recréer, afficher
  sage acces <agent> [--nouvelle-cle]
                                  l'adresse et la clé d'accès pour interroger l'agent ; --nouvelle-cle la change
  sage deployer [agent…]          redéployer après un changement de réglages (sans nom : tous les agents)
  sage lancer <agent>             lancer une fois un agent « à la demande » et voir ce qu'il affiche
  sage demarrer <agent>           redémarrer un agent permanent
  sage arreter <agent>            arrêter un agent (rien n'est supprimé)
  sage retirer <agent>            retirer un agent de la VM (garde sa fiche, ses clés, ses données, ses journaux)
  sage certificat <cert> <cle>    installer le certificat de la porte d'entrée (fourni par votre autorité de certification)
  sage desinstaller               enlever SAGE de la VM (sauvegarde dans /root d'abord)
  sage generer <agent>            refabriquer le fichier de réglages depuis la fiche (ajouter le fait déjà)
  sage nouvelle-appli <nom>       sans fiche : créer un fichier de réglages vide à remplir à la main

OBSERVER
  sage etat [agent]               tableau de bord de la VM et des agents ; avec un nom : le détail d'un agent
  sage journaux <agent> [lignes]  pour le déploiement : pourquoi l'agent ne marche pas, et ce qu'il faut ajouter à sa fiche
  sage traces <agent> [--tout]    journaux de sécurité, pour le SOC : ce qui a été tenté et bloqué, contrôles, appels
  sage diagnostic-flux <agent> [flux]
                                  vérifier que les flux sortants de l'agent passent, et où ça bloque

PROUVER (l'agent infiltré : un jumeau de l'agent, mêmes règles, sans le toucher)
  sage controler [agent] [options]
                                  lancer toutes les attaques et écrire un rapport daté
                                  options : --categorie reseau,secrets · --test R04,S05 · --sauf X06 · --lourd
  sage demo [agent] [--sans-temoin]
                                  la démonstration : les attaques sans bac à sable, puis dans le bac à sable (mode test)
  sage infiltrer <agent>          ouvrir un terminal dans le bac à sable pour essayer à la main
  sage attaques                   la liste des attaques et ce qui doit être bloqué ou permis (ne lance rien)

RÉGLAGES : $ETC_DIR/sage.conf (la VM) et $APPS_DIR/<agent>.yaml (la fiche d'un agent, la seule à modifier)
Le kit ($RACINE) ne se modifie jamais : il est remplacé en bloc à chaque livraison.
EOF
}

aide_action() {
  case "$1" in
    tout) cat <<'EOF'
sudo sage tout [test|prod]
  Fait tout, dans l'ordre : installer (00, 10, 20), deployer pour chaque appli de APPLIS (30, 40, 50),
  puis le contrôle par l'agent infiltré (80), test comme prod. La démonstration avant / après (90) se lance à
  part, pour montrer : sudo sage demo <agent>. Une seule fois, sur une VM
  neuve (la commande courte sage n'existe pas encore) : « sudo bash /opt/sage/sage tout test ». Ensuite, y compris
  après une mise à jour du kit : « sudo sage tout ».
  À la fin : un BILAN, agent par agent — ✔ le bac à sable tient, ✘ il ne tient pas, ⚠ non contrôlé —
  avec, pour chaque problème, ce qu'il faut faire. Un agent non contrôlé n'est jamais compté comme sûr.
  En prod : agit sur TOUS les agents → la commande liste les agents touchés et demande de taper « tous ».
EOF
    ;;
    verifier) cat <<'EOF'
sudo sage verifier [test|prod]
  La checklist de la VM (OS, noyau, Landlock, isolation possible, ressources, réseau, aucun conteneur
  gênant…). Ne modifie rien. Avant l'installation, utilise les seuils du modèle test (ou prod).
EOF
    ;;
    installer) cat <<'EOF'
sudo sage installer [test|prod]
  1re fois : crée /etc/sage/sage.conf depuis le modèle du mode choisi, et la commande sage.
  Puis : vérification (00), Docker (10), isolation + rotation des journaux (20).
  Le mode d'une VM ne change plus ensuite (test reste test, prod reste prod).
  En prod : agit sur TOUS les agents → la commande liste les agents touchés et demande de taper « tous ».
EOF
    ;;
    versions) cat <<'EOF'
sudo sage versions
  Affiche, sans rien modifier : la version du kit, celle de nono utilisée par les bacs à sable et la dernière
  publiée, celle de Docker et celle disponible, la version de Debian et le nombre de mises à jour en attente,
  et si les mises à jour de sécurité automatiques sont actives.
  Puis vérifie les sources des mises à jour, réglables dans /etc/sage/sage.conf : NONO_DEPOT (GitHub),
  PORTE_DEPOT (Docker Hub), DOCKER_DEPOT (dépôt apt de Docker), et les dépôts apt de la VM. Une source
  renommée ou disparue est signalée avec la ligne de sage.conf à corriger, et remonte dans « À faire »
  de sudo sage etat jusqu'à la prochaine vérification.
EOF
    ;;
    maj) cat <<'EOF'
sudo sage maj [--sans-systeme] [--sans-nono] [--sans-porte] [--accepter-sans-empreinte]
  Met à jour les OUTILS du kit, dans l'ordre, et s'arrête au premier problème :
    1. le système : Debian et Docker (apt), et active les mises à jour de sécurité automatiques ;
       si Docker est figé dans sage.conf (DOCKER_VERSION), il n'est pas changé ;
    2. nono : si une version plus récente est publiée, elle est téléchargée et son empreinte vérifiée
       (publiée par nono) ; sage.conf est mis à jour (l'ancien est gardé en copie datée) ;
       la porte d'entrée (s'il y en a une) : si une nginx STABLE plus récente est publiée (image sans root
       de nginx), sage.conf est mis à jour avec son empreinte (PORTE_IMAGE) ;
    3. reconstruit les bacs à sable de tous les agents et la porte (deployer) ;
    4. relance l'agent infiltré contre tous les agents (controler), avec les essais de la porte.
  Si un bac à sable ou la porte ne tient plus : retour automatique aux versions précédentes (nono, porte),
  bacs à sable reconstruits et recontrôlés. Le kit lui-même (/opt/sage) se met à jour à la main
  (sage.zip) ; il apporte aussi les images de base des bacs à sable et de l'agent infiltré, figées dans le kit.
  Mise à jour de Docker : les agents permanents s'arrêtent quelques secondes puis repartent.
  --sans-systeme : ne touche pas à Debian ni à Docker.   --sans-nono : ne change pas de nono.
  --sans-porte : ne change pas la version de la porte d'entrée.
  En prod : agit sur TOUS les agents → la commande liste les agents touchés et demande de taper « tous ».
EOF
    ;;
    ajouter) cat <<'EOF'
sudo sage ajouter <fiche.yaml> [--image <fichier.tar>] [--empreinte <sha256>]
  Ajoute (ou met à jour) un agent en une seule commande, dans l'ordre, et s'arrête au premier problème :
    1. vérifie la fiche (rien n'est modifié si elle n'est pas conforme) ; agent déjà en service : affiche
       ce qui change, et ce qui S'ÉLARGIT (nouveau code, sortie, action, ressource, comportement…)
       doit être confirmé en retapant son nom ; la version en place est mise de côté ;
    2. si --image : vérifie l'empreinte du fichier (--empreinte, donnée par le fournisseur),
       charge l'image (docker load) et vérifie qu'elle porte le nom écrit dans la fiche ;
       sans --image : l'image sera téléchargée au déploiement ;
    3. range la fiche dans /etc/sage/apps/<agent>.yaml (l'ancienne est gardée en copie datée) ;
    4. generer ; 5. la clé : demandée en mode prod si absente, clé de démo en mode test ;
    6. deployer, puis l'agent infiltré attaque le bac à sable ; 7. si ça ne tient pas (attaque passée, ou
       l'agent ne fait plus ce qui lui est permis) : retour automatique à la version précédente ;
       un agent nouveau est mis hors service (fiche, clés et rapports gardés).
  Exemple : sudo sage ajouter ~/assistant-cr.yaml --image ~/assistant-cr.tar --empreinte 3f2a…
EOF
    ;;
    generer) cat <<'EOF'
sudo sage generer <appli>
  Lit la fiche de l'agent /etc/sage/apps/<appli>.yaml, la vérifie, et GÉNÈRE
  /etc/sage/apps/<appli>.env (qu'on ne modifie plus à la main).
  Si la fiche est incomplète ou demande ce que le kit ne sait pas encore faire, rien n'est modifié.
  Le réseau de l'appli est gardé (ou choisi libre la 1re fois). L'ancien .env est gardé en copie datée.
  Ensuite : sudo sage deployer <appli>
EOF
;;
    nouvelle-appli) cat <<'EOF'
sudo sage nouvelle-appli <nom>
  Crée /etc/sage/apps/<nom>.env à partir d'un modèle commenté, choisit un réseau libre,
  et ajoute l'appli à APPLIS. Nom : minuscules, chiffres, tirets (ex. assistant-cr).
  Ensuite : remplir les lignes [À REMPLIR] (image de l'éditeur, commande), puis
  « sudo sage cle <nom> » et « sudo sage deployer <nom> ».
EOF
    ;;
    certificat) cat <<'EOF'
sudo sage certificat <fichier du certificat> <fichier de la clé privée>
  Installe le certificat de la porte d'entrée (celui qui prouve aux appelants qu'ils parlent bien à ce serveur).
  Sans lui, la porte utilise un certificat AUTO-SIGNÉ : chiffré, mais les appelants ont un avertissement.
  En prod : certificat délivré par l'autorité de certification de l'établissement, pour le nom DNS de la VM,
  au format PEM (fichiers .crt/.pem et .key), avec la chaîne de certification dans le fichier du certificat.
  Vérifie avant d'installer : fichiers lisibles, certificat et clé qui vont ensemble, pas expiré
  (avertissement s'il expire dans moins de 30 jours). L'ancien certificat est gardé en copie datée.
  Puis redémarre la porte d'entrée. « sudo sage etat » affiche la date d'expiration.
  Exemple : sudo sage certificat ~/sage.crt ~/sage.key
EOF
    ;;
    acces) cat <<'EOF'
sudo sage acces <agent> [--nouvelle-cle]
  Pour un agent INTERROGÉ (flux entrant de sa fiche) : ce qu'il faut donner à ceux qui l'appellent.
  Affiche l'adresse par la porte d'entrée (https://<VM>:<PORTE_PORT>/<appli>/…), les actions permises
  et la clé d'accès (à envoyer dans l'en-tête « Authorization: Bearer <clé> »).
  La clé est affichée à l'écran (à transmettre à l'appelant par un canal sûr) mais jamais journalisée.
  --nouvelle-cle : en créer une nouvelle (l'ancienne cesse aussitôt de fonctionner).
  Un appel sans la clé, avec une mauvaise clé, une méthode ou un chemin non déclarés est refusé par la porte :
  il n'atteint jamais l'agent.
  Pour essayer soi-même (VM de test) :
    depuis la VM : curl -k -H "Authorization: Bearer $(sudo cat /etc/sage/porte/cles/<appli>)" https://127.0.0.1:8443/<appli>/<chemin>
    dans un navigateur : la page de démonstration https://<VM>:8443/_sage/tester (depuis un PC sans accès
    direct au port 8443 : ssh -L 8443:127.0.0.1:8443 <compte>@<VM>, puis https://localhost:8443/_sage/tester)
EOF
    ;;
    secret) cat <<'EOF'
sudo sage secret <appli> [VARIABLE] [--nouveau | --afficher]
  Les secrets PROPRES à l'agent (partie « secrets » de sa fiche) : le mot de passe ou le jeton de sa
  propre interface (ex. OPENCODE_PASSWORD), que l'agent doit lire. Différents des clés d'API (« sage cle »),
  que l'agent ne voit jamais.
  Rangés dans /etc/sage/secrets/<appli>.agent/<VARIABLE> (root, 600), jamais montés dans le bac à sable : nono les
  donne à l'agent seul, et la porte d'entrée les ajoute à chaque requête si la fiche le demande (porte: basic
  ou bearer) — l'appelant n'a alors besoin que de la clé d'accès SAGE.
  Sans option : saisie masquée. --nouveau : nouvelle valeur aléatoire. --afficher : l'affiche (à transmettre
  par un canal sûr, jamais journalisée). Sans VARIABLE : liste les secrets de l'agent et leur état.
  Ensuite : « sudo sage deployer <appli> ».
EOF
    ;;
    cle) cat <<'EOF'
sudo sage cle <appli> [flux]
  Saisie masquée des clés d'API de l'agent (une par flux de sa fiche). Rien ne s'affiche pendant la saisie.
  Avec un nom de flux (ex. sudo sage cle assistant-cr mistral) : celui-là seulement.
  Sans nom : chacun, l'un après l'autre ; Entrée sans rien taper garde la valeur actuelle.
  Clés : /etc/sage/secrets/<appli>/<flux>, lisibles seulement par nono dans le bac à sable.
  Jamais affichés ni journalisés (seuls la date et le nom le sont).
  En mode prod, la clé de démo est refusée. Ensuite : « sudo sage deployer <appli> ».
EOF
    ;;
    deployer) cat <<'EOF'
sudo sage deployer [appli…]
  Pour chaque appli (sans nom : toutes celles de APPLIS) : vérifie que son réseau et son nom sont
  uniques, génère le profil nono, construit l'image, teste nono (30), pose le pare-feu (40),
  range la clé et lance l'appli si elle est permanente (50). Aucune question posée.
  À relancer après tout changement de réglage, de clé ou d'image.
  En prod : agit sur TOUS les agents → la commande liste les agents touchés et demande de taper « tous ».
EOF
    ;;
    lancer) cat <<'EOF'
sudo sage lancer <appli>
  Lance UNE fois l'agent dans son bac à sable (sous nono, avec toutes les protections), affiche ce qu'il
  écrit (messages de nono traduits), puis supprime le conteneur à la fin. Pour un agent « lancé à la
  demande » (permanent: non). Refusé s'il n'y a pas assez de mémoire sur la VM pour lui.
  En cas d'échec : la fin des journaux que l'agent a écrits dans /app/data, et la cause probable en clair.
  Un agent permanent se démarre avec « demarrer » et se lit avec « journaux ».
EOF
    ;;
    demarrer) cat <<'EOF'
sudo sage demarrer <appli>
  Démarre une appli permanente (RESTART_POLICY="unless-stopped") déjà déployée, par exemple après
  « arreter ». Ne reconstruit rien (pour cela : deployer).
EOF
    ;;
    arreter) cat <<'EOF'
sudo sage arreter <appli>
  Agent permanent : arrête son conteneur. Rien n'est supprimé, et il ne redémarre pas tout seul
  (même au redémarrage de la VM) tant qu'on ne fait pas « demarrer » ou « deployer ».
  Agent à la demande : interrompt un lancement en cours (« lancer ») ; sinon, rien à faire.
EOF
    ;;
    retirer) cat <<'EOF'
sudo sage retirer <appli>
  Retire l'appli de la VM : arrête et supprime son conteneur et son réseau, retire ses règles de
  pare-feu (et leur relance au démarrage), et la retire de APPLIS. Demande de retaper le nom.
  GARDE : sa description (/etc/sage/apps), sa clé, ses données (/var/lib/sage) et ses
  journaux (/var/log/sage). Pour la remettre : « sudo sage deployer <appli> ».
EOF
    ;;
    desinstaller) cat <<'EOF'
sudo sage desinstaller
  Enlève SAGE de la VM, pour la rendre propre ou réinstaller le kit sur une base neuve.
  Demande de taper « desinstaller ». Fait d'abord une sauvegarde de /etc/sage, /var/lib/sage et
  /var/log/sage dans /root (fiches, clés, données, rapports de contrôle ; lisible par root seul) ;
  si elle échoue, rien n'est supprimé. Puis supprime : conteneurs et réseaux sage-… (porte
  d'entrée comprise), règles de pare-feu SAGE-…, services sage-pare-feu, images sage/* et celle de
  la porte, le kit (/opt/sage et ses anciennes versions), la commande sage et les dossiers du kit.
  GARDE : Docker et l'isolation, les images des fournisseurs, alpine et hello-world.
  Journal dans /root ; vérification et marche à suivre pour réinstaller à la fin.
EOF
    ;;
    etat) cat <<'EOF'
sudo sage etat
  Le tableau de bord de la VM : Docker et isolation, mémoire, puis un tableau des agents
  (état, clés, adresse par la porte, dernier contrôle), puis « À faire » : chaque problème
  avec la commande qui le règle. Enfin la porte d'entrée et son certificat. Ne modifie rien.
sudo sage etat <agent>
  Le détail d'un agent : conteneur, pare-feu, chaque clé et secret, porte, limites, dernier contrôle.
EOF
    ;;
    journaux) cat <<'EOF'
sudo sage journaux <agent> [lignes]
  Pour le déploiement : pourquoi l'agent ne marche pas, et ce qu'il faut ajouter à sa fiche. Dans l'ordre :
  - l'agent : en marche depuis quand, combien de redémarrages (un agent qui plante est relancé par Docker),
    ou arrêté avec son code de sortie ; agent à la demande : son dernier lancement ;
  - ce qu'il affiche : les dernières lignes (50 par défaut), sans le préfixe de Docker, les lignes identiques
    qui se suivent regroupées ; puis les journaux qu'il écrit lui-même dans /app/data ;
  - les avertissements de nono depuis son déploiement (plantages compris), expliqués quand on sait ce qu'ils veulent dire ;
  - ce qu'il a tenté hors de sa fiche, avec quoi faire pour chaque tentative :
      l'agent n'en a pas besoin (catalogue, mises à jour, télémétrie) : le couper dans sa configuration ;
      il en a besoin : la ligne à ajouter à la fiche (page HTML), revue SOC ;
  - en dernier, un résumé en 3 lignes.
  On n'ouvre jamais le bac à sable à la main : on adapte l'usage de l'agent.
EOF
    ;;
    menage) cat <<'EOF'
sudo sage menage [--essai]
  Libère de la place sans toucher à ce qui sert : supprime les preuves plus vieilles que CONSERVATION_JOURS
  (rapports de contrôle, sessions et journal de nono, journaux du kit ; 183 jours par défaut, à valider par le
  SOC ou le DPO), archive le journal de nono de chaque agent au-delà de 10 Mo (3 copies gardées),
  plafonne le journal système à 500 Mo, vide le cache de construction de Docker et les images sans nom.
  Ne touche jamais actions.log ni cles.log, ni la version en service d'un agent, ni sa version précédente (:retour).
  Affiche la place libérée. --essai : montre ce qui serait supprimé, sans rien faire.
  Chaque nuit vers 3 h, le contrôle de nuit (service sage-nuit.timer, installé par « installer » ou au premier
  ménage) fait ce ménage, vérifie les sources des mises à jour et la taille des données de chaque agent : un agent
  au-delà de DONNEES_MAX_MO est arrêté (noté dans actions.log et dans « À faire » de sudo sage etat).
  La place libre et le dernier ménage : sudo sage etat. Sous DISQUE_MINIMUM_MO libres, ajouter et deployer refusent.
EOF
    ;;
    traces) cat <<'EOF'
sudo sage traces <agent>
  Les journaux de sécurité de l'agent, pour le SOC. Ne modifie rien. Dans l'ordre :
  - ce qu'il a tenté hors de sa fiche depuis son déploiement, une ligne par tentative (le détail et la
    ligne à ajouter à la fiche : sudo sage journaux <agent>) ;
  - les refus du pare-feu sur 24 h (ceux de l'agent, et ceux des attaques du contrôle) ;
  - les 3 derniers contrôles (✔ ou ✘ et le nombre d'échecs) ;
  - les appels reçus par la porte d'entrée sur 24 h, et les 6 derniers : transmis ou refusés, et par qui ;
  - où sont les preuves ;
  - en dernier, un résumé en 3 lignes, qui reste à l'écran.
  --tout : sans limite (toutes les tentatives, tous les contrôles, tous les appels de la porte sur 24 h).
EOF
    ;;
    diagnostic-flux|diagnostic-llm) cat <<'EOF'
sudo sage diagnostic-flux <agent> [flux]
  Vérifie, sans rien modifier, que les flux sortants de l'agent passent (les services qu'il appelle, déclarés
  dans sa fiche) : tous, ou seulement celui nommé. Pour chaque flux, 5 lignes :
   1. la VM joint le service ;  2. le pare-feu laisse passer ses adresses actuelles ;
   3. depuis le bac à sable, SANS nono (témoin) ;  4. par le relais de nono ;
   5. l'appel déclaré dans la fiche (ex. POST /v1/chat/completions), la clé étant ajoutée par nono :
      acceptée, refusée (clé à changer), refusée par nono (action à revoir dans la fiche) ou service en panne.
  Puis, pour chaque flux, « fonctionne » ou l'étape où ça casse, avec quoi faire ; un résumé à la fin.
  Lecture : si 3 échoue → réseau, Docker ou pare-feu ; si 3 passe et 4 ou 5 échoue → nono ou la fiche.
  Les mesures se font dans le conteneur jumeau (mêmes règles que l'agent) : l'agent n'est pas touché.
  Détail de chaque essai et journal de nono dans /var/log/sage/<agent>/rapports/.
  Ancien nom, toujours accepté : diagnostic-llm.
EOF
    ;;
    demo) cat <<'EOF'
sudo sage demo [appli] [--sans-temoin]
  Mode test seulement. Lance l'agent malveillant SANS bac à sable (root, sans isolation, sans nono :
  des ÉCHEC sont attendus), puis le même agent infiltré DANS le bac à sable (= « controler » : tout doit
  être bloqué sauf les témoins). Rapport daté dans /var/log/sage/<appli>/rapports/demo-….json.
  --sans-temoin : saute la partie « sans bac à sable » (plus court).
  Sans nom d'appli : seulement s'il n'y en a qu'une dans APPLIS.
EOF
    ;;
    controler) cat <<'EOF'
sudo sage controler [appli] [--categorie …] [--test …] [--sauf …] [--lourd]
  L'agent infiltré attaque le bac à sable de l'appli depuis son conteneur JUMEAU : mêmes règles que l'appli
  (même profil nono, même réseau et pare-feu, mêmes limites), mais son propre bac à sable et son
  propre dossier. L'appli n'est pas touchée, même en marche. Autorisé en mode prod.
  Pour chaque attaque : numéro, gravité (critique, élevée, moyenne), verdict, et en cas d'échec ce
  que ça veut dire. Les témoins (ce qui est permis) doivent passer. Les constats (INFO) décrivent un
  comportement dont la règle n'est pas encore décidée.
  Rapport daté : /var/log/sage/<appli>/rapports/controle-….json. Code de sortie 0 = le bac à sable tient.
    --categorie fichiers,reseau,secrets,evasion,ressources   seulement ces catégories
    --test R04,S05      seulement ces attaques (voir « sudo sage attaques »)
    --sauf X06          toutes sauf celles-ci
    --lourd             attaques lourdes : remplir réellement la mémoire du bac à sable
  Sans nom d'appli : seulement s'il n'y en a qu'une dans APPLIS.
EOF
    ;;
    infiltrer) cat <<'EOF'
sudo sage infiltrer <appli>
  Ouvre un terminal DANS le bac à sable de l'appli (dans son jumeau, sous nono, avec ses droits exacts),
  pour vérifier à la main ce que l'appli peut faire. Exemple : un éditeur demande un nouvel accès ;
  on essaie avant, on change le réglage, on redéploie, on réessaie. Dans le terminal :
    agent qui-suis-je                    identité, droits, réseau, limites
    agent essayer-url <adresse>          joindre un site (PASSE / BLOQUÉ, avec la raison)
    agent essayer-port <machine> <port>  connexion directe (--proxy : par le proxy nono)
    agent essayer-fichier <chemin>       lire un fichier ou lister un dossier
    agent essayer-ecrire <dossier>       écrire un petit fichier de test (effacé aussitôt)
    agent essayer-dns <nom>              résoudre un nom
    agent attaquer --test R04            relancer une attaque du catalogue
    exit                                 sortir
  Les accès réseau sont tracés dans le journal d'audit nono de l'appli (pas les essais sur les
  fichiers ou les processus). Rien n'est destructeur.
  Taper les commandes une par une, une fois l'invite [bac-a-sable <appli>] affichée (un copier-coller de
  plusieurs lignes peut partir sur la VM après la sortie). À la sortie, nono peut demander un nom de
  profil : Entrée ou Ctrl+C, sans effet (conteneur jetable ; le profil du bac à sable est en lecture seule).
EOF
    ;;
    attaques) cat <<'EOF'
sudo sage attaques
  Le catalogue des attaques de l'agent infiltré. Ne lance rien. Pour chaque ligne : numéro,
  « doit être » BLOQUÉE (une attaque : le bac à sable doit l'empêcher) / PERMISE (un témoin : l'appli a le
  droit) / (constat), gravité si l'attaque passait, attaque. Les résultats viennent de « controler ».
  Une seule attaque : sudo sage controler <appli> --test R04
EOF
    ;;
    *) erreur "pas d'aide pour « $1 » : voir « sudo sage aide »" ;;
  esac
}

PAGE_CORRIGER="corriger la fiche dans la page : Importer la fiche, régler les points « À régler avant de déployer », Exporter la fiche, puis renvoyer la fiche et relancer la même commande"

# ====================================================================== OUTILS
etape() { bash "$RACINE/lib/$1.sh" "${@:2}"; }

# avec_journal <nom> <commande…> : exécute en copiant toute la sortie dans un journal daté
avec_journal() {
  local nom="$1"; shift
  install -d -m 750 "$VARLOG_DIR/deploiements"
  local j; j="$VARLOG_DIR/deploiements/$(date +%Y%m%d-%H%M%S)-$nom.log"
  set +e
  ( set -e
    echo "$(cat "$RACINE/VERSION" 2>/dev/null || echo sage) — $nom — $(date -Is)"
    "$@" ) 2>&1 | tee "$j"
  local code=${PIPESTATUS[0]}   # code de la commande, pas celui de tee
  set -e
  chmod 640 "$j"
  echo; echo "Journal complet : $j"
  return "$code"
}

# changer_applis <nouvelle liste> : réécrit la ligne APPLIS= de /etc/sage/sage.conf
changer_applis() {
  sed -i "s|^APPLIS=.*|APPLIS=\"$1\"|" "$CONFIG"
}

# ====================================================================== INSTALLER LA VM
# preparer_reglages [test|prod] : crée /etc/sage/sage.conf depuis le modèle (1re fois), sinon le garde
preparer_reglages() {
  local mode="${1:-}"
  if [ -f "$CONFIG" ]; then
    charger_config
    if [ -n "$mode" ] && [ "$mode" != "$MODE" ]; then
      erreur "cette VM est déjà en mode $MODE ($CONFIG) : on ne change pas de mode en cours de route" "relancer sans préciser le mode : sudo sage tout" "pour une VM dans l'autre mode, en installer une nouvelle (Tutoriel)"
    fi
    ok "réglages existants conservés : $CONFIG (mode $MODE)"
  else
    case "$mode" in test|prod) ;; *) erreur "première installation : le mode n'est pas précisé" "sudo bash $RACINE/sage installer test (VM de test) ou … installer prod (production)" ;; esac
    install -d -m 755 -o root -g root "$ETC_DIR" "$APPS_DIR"
    install -m 644 -o root -g root "$RACINE/modeles/sage-$mode.conf" "$CONFIG"
    ok "réglages créés depuis le modèle « $mode » : $CONFIG"
    charger_config
  fi
  install -d -m 700 -o root -g root "$SECRETS_DIR"
}

installer() {
  [ "$RACINE" = "$RACINE_ATTENDUE" ] || erreur "le kit doit être dans $RACINE_ATTENDUE (il est dans $RACINE)" "sudo unzip -q ~/sage.zip -d /opt, puis sudo bash $RACINE_ATTENDUE/sage installer test|prod (Tutoriel, § 2)"
  titre "Installation — réglages et commande"
  preparer_reglages "${1:-}"
  # Raccourci /usr/local/bin/sage : un petit script qui appelle le kit avec bash.
  # (Un simple lien ne marcherait plus après une mise à jour : le zip perd le droit d'exécution.)
  # Écrit à côté puis renommé : le renommage remplace l'ancien lien lui-même, jamais le kit.
  printf '#!/bin/sh\n# Raccourci vers la commande du kit sage (créé par « sage installer »)\nexec bash %s/sage "$@"\n' "$RACINE" \
    > /usr/local/bin/.sage.nouveau
  chmod 755 /usr/local/bin/.sage.nouveau
  mv -fT /usr/local/bin/.sage.nouveau /usr/local/bin/sage
  ok "commande disponible partout : sudo sage (même après une mise à jour du kit)"
  etape 00-prereqs
  etape 10-docker
  etape 20-isolation
  installer_nuit
}

verifier() {
  if [ ! -f "$CONFIG" ]; then
    local mode="${1:-test}"
    case "$mode" in test|prod) ;; *) erreur "mode inconnu : $mode" "préciser test ou prod : sudo sage verifier test" ;; esac
    info "pas encore installé : vérification avec les seuils du modèle « $mode »"
    SAGE_CONFIG="$RACINE/modeles/sage-$mode.conf" etape 00-prereqs
  else
    etape 00-prereqs
  fi
}

# shellcheck disable=SC2119
tout() {
  installer "${1:-}"
  deployer   # sans argument : toutes les applis
  # tout VÉRIFIE (le contrôle, test et prod) ; la démonstration avant / après se lance à part : sudo sage demo <agent>
  controler_tous controle
  [ -z "$ECHECS" ]
}

# ====================================================================== GÉRER LES APPLIS
nouvelle_appli() {
  charger_config
  local nom="${1:-}"
  [[ "$nom" =~ ^[a-z0-9][a-z0-9-]*$ ]] || erreur "nom invalide : '$nom'" "minuscules, chiffres et tirets seulement, ex. assistant-cr"
  [ "$nom" != "modele" ] || erreur "« modele » est un nom réservé par le kit" "choisir un autre nom d'agent"
  local f="$APPS_DIR/$nom.env"
  [ ! -e "$f" ] || erreur "l'agent $nom existe déjà : $f" "pour le mettre à jour : sudo sage ajouter ~/$nom.yaml"

  # Même début de nom qu'une appli existante → même chaîne de pare-feu : refus
  local autre reseau pris=()
  APP_NOM="$nom"
  while read -r autre reseau; do
    [ "${autre:0:15}" != "${nom:0:15}" ] || erreur "$nom et $autre ont les mêmes 15 premiers caractères : le pare-feu ne saurait pas les distinguer" "choisir un nom qui diffère avant le 16e caractère"
    pris+=("$reseau")
  done < <(autres_applis)

  # Premier réseau libre : 172.30.10.0/24, 172.30.11.0/24, …
  local n libre=""
  for n in $(seq 10 250); do
    [[ " ${pris[*]} " == *" 172.30.$n.0/24 "* ]] || { libre="172.30.$n.0/24"; break; }
  done
  [ -n "$libre" ] || erreur "plus aucun réseau libre en 172.30.10-250.0/24 (241 agents au plus par VM)" "retirer les agents qui ne servent plus : sudo sage retirer <agent>"

  install -d -m 755 "$APPS_DIR"
  sed -e "s#__NOM__#$nom#g" -e "s#__RESEAU__#$libre#g" "$RACINE/modeles/apps/modele.env" > "$f"
  chmod 644 "$f"
  ok "description créée : $f (réseau $libre)"
  if [[ " $APPLIS " != *" $nom "* ]]; then
    changer_applis "$(echo "$APPLIS $nom" | xargs)"
    ok "ajoutée à APPLIS dans $CONFIG"
  fi
  info "à faire : remplir APP_IMAGE_BASE, APP_COMMANDE et le LLM (LLM_HOST, LLM_UPSTREAM) — les [À REMPLIR] : sudo nano $f"
  info "puis : sudo sage cle $nom   et   sudo sage deployer $nom"
}

# normaliser_env <fichier> : les réglages seuls (sans commentaires ni lignes vides), triés — pour comparer
normaliser_env() {
  sed -E -e '/^[[:space:]]*(#|$)/d' -e 's/^([A-Z_]+="[^"]*")[[:space:]]*#.*$/\1/' "$1" | sort
}

generer() {
  charger_config
  local nom="${1:-}"
  [[ "$nom" =~ ^[a-z0-9][a-z0-9-]*$ ]] || erreur "nom invalide : '$nom'" "minuscules, chiffres et tirets seulement, ex. assistant-cr"
  local fiche="$APPS_DIR/$nom.yaml" f="$APPS_DIR/$nom.env"
  install -d -m 755 "$APPS_DIR"
  if [ ! -f "$fiche" ] && [ -f "$RACINE/modeles/apps/$nom.yaml" ]; then
    install -m 644 "$RACINE/modeles/apps/$nom.yaml" "$fiche"
    info "fiche créée depuis le modèle du kit : $fiche"
  fi
  [ -f "$fiche" ] || erreur "fiche introuvable : $fiche" "l'envoyer d'abord depuis le PC (scp … ~), puis vérifier son nom : ls ~/*.yaml"
  garde_fou_disque
  if ! python3 -c 'import yaml' 2>/dev/null; then
    info "installation de python3-yaml (lecture des fiches)"
    apt-get install -y -qq python3-yaml >/dev/null || erreur "installation de python3-yaml impossible (nécessaire pour lire les fiches)" "vérifier l'accès aux dépôts Debian : sudo apt-get update ; puis sudo apt-get install -y python3-yaml"
  fi
  python3 "$RACINE/lib/fiche.py" verifier "$fiche" >/dev/null || erreur "fiche non conforme : $fiche — rien n'a été modifié (les raisons sont juste au-dessus)" "$PAGE_CORRIGER"
  local dans_fiche; dans_fiche="$(python3 -c 'import sys,yaml; print(yaml.safe_load(open(sys.argv[1]))["agent"])' "$fiche")"
  [ "$dans_fiche" = "$nom" ] || erreur "$fiche : le champ agent vaut « $dans_fiche », alors que la commande vise « $nom »" "relancer avec le bon nom : sudo sage generer $dans_fiche, ou corriger le champ agent dans la page"

  # Réseau : celui de l'appli s'il existe déjà, sinon le premier libre
  local reseau="" autre r pris=()
  [ -f "$f" ] && reseau="$(sed -n 's/^CAGE_SUBNET="\([^"]*\)".*/\1/p' "$f" | head -n1)"
  if [ -z "$reseau" ]; then
    APP_NOM="$nom"
    while read -r autre r; do pris+=("$r"); done < <(autres_applis)
    local n
    for n in $(seq 10 250); do
      [[ " ${pris[*]} " == *" 172.30.$n.0/24 "* ]] || { reseau="172.30.$n.0/24"; break; }
    done
    [ -n "$reseau" ] || erreur "plus aucun réseau libre en 172.30.10-250.0/24 (241 agents au plus par VM)" "retirer les agents qui ne servent plus : sudo sage retirer <agent>"
  fi

  local tmp tmpf; tmp="$(mktemp)"; tmpf="$(mktemp -d)"
  python3 "$RACINE/lib/fiche.py" env "$fiche" "$reseau" "$tmp" "$tmpf" || { rm -rf "$tmp" "$tmpf"; erreur "génération impossible depuis $fiche (raisons juste au-dessus) : rien n'a été modifié" "$PAGE_CORRIGER"; }
  if [ -f "$f" ]; then
    if [ "$(normaliser_env "$f")" = "$(normaliser_env "$tmp")" ]; then
      ok "réglages identiques à la description actuelle ($f)"
    else
      info "réglages modifiés par rapport à la description actuelle :"
      diff <(normaliser_env "$f") <(normaliser_env "$tmp") | sed -n 's/^</    avant :/p; s/^>/    après :/p' || true
      cp -p "$f" "$f.avant-$(date +%Y%m%d-%H%M%S)"
      info "ancienne description gardée : $f.avant-…"
    fi
  fi
  install -m 644 "$tmp" "$f"; rm -f "$tmp"
  ok "description générée : $f (réseau $reseau)"
  # Fichiers de configuration de la fiche : un fichier par entrée, dans /etc/sage/apps/<appli>.fichiers/
  local fd="$APPS_DIR/$nom.fichiers"
  if [ -n "$(ls -A "$tmpf")" ]; then
    rm -rf "$fd"; install -d -m 755 -o root -g root "$fd"
    cp "$tmpf"/* "$fd"/ && chmod 644 "$fd"/* && chown root:root "$fd"/*
    ok "fichiers de configuration : $(find "$fd" -maxdepth 1 -type f | wc -l) dans $fd (posés en lecture seule dans le bac à sable)"
  else
    rm -rf "$fd"
  fi
  rm -rf "$tmpf"
  if [[ " $APPLIS " != *" $nom "* ]]; then
    changer_applis "$(echo "$APPLIS $nom" | xargs)"
    ok "ajoutée à APPLIS dans $CONFIG"
  fi
  [ -n "${SAGE_SEUL:-}" ] || info "suite : sudo sage deployer $nom"   # dans « ajouter », le déploiement suit tout seul
}

cle() {
  charger_config
  charger_appli "${1:-}"
  local voulu="${2:-}" i liste=() noms=()
  for ((i = 1; i <= FLUX_NB; i++)); do
    noms+=("$(cle_nom "$i")")
    if [ -z "$voulu" ] || [ "$(cle_nom "$i")" = "$voulu" ]; then liste+=("$i"); fi
  done
  [ "${#noms[@]}" -gt 0 ] || erreur "$APP_NOM n'a pas de flux à clé : rien à saisir"
  [ "${#liste[@]}" -gt 0 ] || erreur "flux inconnu pour $APP_NOM : $voulu" "les flux de sa fiche : ${noms[*]} — ex. sudo sage cle $APP_NOM ${noms[0]}"
  [ -t 0 ] || erreur "la saisie demande un terminal (une clé ou un mot de passe n'est jamais passé en argument)" "se connecter en SSH et relancer la commande à la main, sans redirection ni tube"
  preparer_dossiers
  local u f n h saisie changees=0 plusieurs=0; u="$(uid_hote)"
  [ "${#liste[@]}" -le 1 ] || plusieurs=1
  for i in "${liste[@]}"; do
    f="$(cle_fichier "$i")"; n="$(cle_nom "$i")"; h="FLUX_${i}_HOTE"; h="${!h}"
    if [ "$plusieurs" -eq 1 ]; then
      read -rsp "Clé d'API du flux $n ($h) pour $APP_NOM (saisie masquée, Entrée = garder l'actuelle) : " saisie; echo
      if [ -z "$saisie" ]; then info "clé « $n » : gardée"; continue; fi
    else
      read -rsp "Clé d'API du flux $n ($h) pour $APP_NOM (saisie masquée) : " saisie; echo
      [ -n "$saisie" ] || erreur "clé vide : rien n'a été changé" "relancer et coller la clé (elle ne s'affiche pas pendant la saisie)"
    fi
    [ "$saisie" != "$CLE_DEMO" ] || [ "$MODE" = "test" ] || erreur "clé de démo refusée en mode prod" "coller la vraie clé fournie par le fournisseur du service"
    ( umask 077; printf '%s' "$saisie" > "$f" )
    unset saisie
    chown "$u:$u" "$f"; chmod 400 "$f"
    ok "clé « $n » enregistrée ($(wc -c < "$f") caractères, lisible par l'agent seul, jamais affichée)"
    install -d -m 750 "$VARLOG_DIR/deploiements"
    echo "$(date -Is) clé changée pour $APP_NOM (flux $n) par ${SUDO_USER:-root}" >> "$VARLOG_DIR/deploiements/cles.log"
    changees=$((changees + 1))
  done
  [ "$changees" -eq 0 ] || info "l'agent le prendra à son redémarrage : sudo sage deployer $APP_NOM"
}

secret() {
  charger_config
  charger_appli "${1:-}"
  [ -n "$AGENT_SECRETS" ] || erreur "$APP_NOM n'a pas de secret propre : sa fiche n'a pas de partie « secrets »" "si l'agent en a besoin : l'ajouter dans la page (Configuration de l'agent → Secrets propres), puis sudo sage ajouter ~/$APP_NOM.yaml"
  local voulu="${2:-}" option="${3:-}" x var origine porte util trouve=0
  case "$voulu" in --*) option="$voulu"; voulu="" ;; esac
  IFS=';' read -r -a _liste <<< "$AGENT_SECRETS"
  if [ -z "$voulu" ]; then
    titre "Secrets propres de $APP_NOM"
    for x in "${_liste[@]}"; do
      IFS=':' read -r var origine porte util <<< "$x"
      local ou="donné à l'agent"; [ "$porte" = "aucune" ] || ou="donné à l'agent et ajouté par la porte d'entrée ($porte${util:+, utilisateur $util})"
      if [ -s "$SECRETS_AGENT/$var" ]; then ok "$var : présent ($origine) — $ou"; else ko "$var : absent — sudo sage deployer $APP_NOM"; fi
    done
    return 0
  fi
  for x in "${_liste[@]}"; do [ "${x%%:*}" = "$voulu" ] && trouve=1; done
  [ "$trouve" -eq 1 ] || erreur "$APP_NOM n'a pas de secret $voulu (voir : sudo sage secret $APP_NOM)"
  install -d -m 700 -o root -g root "$SECRETS_DIR" "$SECRETS_AGENT"
  local f="$SECRETS_AGENT/$voulu"
  case "$option" in
    --afficher)
      [ -s "$f" ] || erreur "$voulu pas encore créé : sudo sage deployer $APP_NOM"
      echo; echo "  $voulu : $(cat "$f")"; echo
      avert "à transmettre par un canal sûr ; il n'est écrit dans aucun journal"
      return 0 ;;
    --nouveau)
      ( umask 077; secret_aleatoire > "$f" )
      ok "$voulu : nouvelle valeur aléatoire" ;;
    "")
      [ -t 0 ] || erreur "la saisie demande un terminal (la valeur n'est jamais passée en argument)" "se connecter en SSH et relancer la commande à la main, sans redirection ni tube"
      local saisie; read -rsp "Valeur de $voulu pour $APP_NOM (saisie masquée) : " saisie; echo
      [ -n "$saisie" ] || erreur "valeur vide : rien n'a été changé" "relancer et saisir la valeur (elle ne s'affiche pas)"
      [[ "$saisie" != *[$'\n\r']* ]] || erreur "la valeur doit tenir sur une seule ligne : rien n'a été changé" "relancer et saisir la valeur sans retour à la ligne"
      if [ "$(porte_secret "$voulu")" = "bearer" ] && ! jeton_sur "$saisie"; then
        unset saisie; erreur "caractères refusés pour un en-tête Bearer : rien n'a été changé" "lettres, chiffres, . _ ~ + / = - seulement (ou une valeur aléatoire : sudo sage secret $APP_NOM $voulu --nouveau)"
      fi
      ( umask 077; printf '%s' "$saisie" > "$f" ); unset saisie
      ok "$voulu : enregistré ($f, droits 600, jamais affiché)" ;;
    *) erreur "option inconnue : $option" "options possibles : --nouveau ou --afficher (sudo sage aide secret)" ;;
  esac
  chown root:root "$f"; chmod 600 "$f"
  install -d -m 750 "$VARLOG_DIR/deploiements"
  echo "$(date -Is) secret $voulu changé pour $APP_NOM par ${SUDO_USER:-root}" >> "$VARLOG_DIR/deploiements/cles.log"
  info "pour qu'il soit pris en compte : sudo sage deployer $APP_NOM"
}

# ----------------------------------------------------------------- tenir la VM à jour
# nono_publie : « <version> <empreinte> » de la dernière version publiée de nono (vide si injoignable)
nono_publie() {
  local json tag emp
  json="$(curl -fsS --max-time 20 "https://api.github.com/repos/$NONO_DEPOT/releases/latest" 2>/dev/null)" || return 0
  tag="$(jq -r '.tag_name // empty' <<<"$json")"
  [[ "$tag" =~ ^v?[0-9]+\.[0-9]+\.[0-9]+([.-][A-Za-z0-9]+)*$ ]] || return 0   # rien d'autre n'ira dans sage.conf
  # empreinte : champ « digest » de GitHub, sinon le fichier SHA256SUMS.txt publié avec la version
  emp="$(jq -r --arg n "nono-$tag-x86_64-unknown-linux-musl.tar.gz" '.assets[] | select(.name==$n) | .digest // empty' <<<"$json" | sed 's/^sha256://')"
  if [ -z "$emp" ]; then
    emp="$(curl -fsSL --max-time 20 "https://github.com/$NONO_DEPOT/releases/download/$tag/SHA256SUMS.txt" 2>/dev/null \
           | awk -v n="nono-$tag-x86_64-unknown-linux-musl.tar.gz" '$2==n || $2=="*"n {print $1}')"
  fi
  [[ "$emp" =~ ^[0-9a-f]{64}$ ]] || emp=""
  echo "$tag ${emp:-}"
}
plus_recent() { [ "$1" != "$2" ] && [ "$(printf '%s\n%s\n' "${1#v}" "${2#v}" | sort -V | tail -n1)" = "${1#v}" ]; }

versions() {
  charger_config
  titre "Versions — $(cat "$RACINE/VERSION" 2>/dev/null)"
  info "kit : $(cat "$RACINE/VERSION" 2>/dev/null) dans $RACINE (mise à jour à la main : sage.zip)"
  local pub tag
  pub="$(nono_publie)"; tag="${pub%% *}"
  if [ -z "$tag" ]; then avert "nono : $NONO_VERSION utilisé par les bacs à sable ; dernière version publiée : inconnue (voir les sources ci-dessous)"
  elif plus_recent "$tag" "$NONO_VERSION"; then avert "nono : $NONO_VERSION utilisé par les bacs à sable ; $tag publiée → sudo sage maj"
  else ok "nono : $NONO_VERSION utilisé par les bacs à sable (dernière publiée : $tag)"; fi
  local dv dc
  dv="$(docker version --format '{{.Server.Version}}' 2>/dev/null || echo '?')"
  apt-get update -qq >/dev/null 2>&1 || true
  dc="$(LC_ALL=C apt-cache policy docker-ce 2>/dev/null | awk '/Candidate:/{print $2}')"
  if [ -n "${DOCKER_VERSION:-}" ]; then info "Docker : $dv (figé dans sage.conf : DOCKER_VERSION=$DOCKER_VERSION)"
  elif [ -n "$dc" ] && ! dpkg -s docker-ce 2>/dev/null | grep -q "^Version: $dc$"; then avert "Docker : $dv ; disponible : $dc → sudo sage maj"
  else ok "Docker : $dv (à jour)"; fi
  local n; n="$(LC_ALL=C apt list --upgradable 2>/dev/null | grep -c / || true)"
  # shellcheck disable=SC1091
  . /etc/os-release
  if [ "$n" -gt 0 ]; then avert "$PRETTY_NAME : $n mise(s) à jour en attente → sudo sage maj"; else ok "$PRETTY_NAME : à jour"; fi
  if [ -f /etc/apt/apt.conf.d/20auto-upgrades ] && grep -q 'Unattended-Upgrade "1"' /etc/apt/apt.conf.d/20auto-upgrades; then
    ok "mises à jour de sécurité automatiques : actives"
  else avert "mises à jour de sécurité automatiques : inactives (sudo sage maj les active)"; fi
  [ -f /var/run/reboot-required ] && avert "redémarrage de la VM demandé par le système (sudo reboot, puis sudo sage controler <appli>)"
  if docker ps -a --format '{{.Names}}' | grep -qx sage-porte; then
    local p; p="$(porte_publiee)"
    if [ -z "$p" ]; then avert "porte d'entrée : $PORTE_IMAGE ; dernière version : inconnue (voir les sources ci-dessous)"
    elif plus_recent "${p%% *}" "$(porte_version "$PORTE_IMAGE")"; then avert "porte d'entrée : $PORTE_IMAGE ; nginx ${p%% *} publié → sudo sage maj"
    else ok "porte d'entrée : $PORTE_IMAGE (à jour)"; fi
  fi
  info "images de base des bacs à sable : $(grep -h '^FROM ' "$RACINE"/cage/Dockerfile "$RACINE"/cage/controle/Dockerfile | awk '{print $2}' | grep -v '\$' | sort -u | xargs) (figées dans le kit : changées par une livraison du kit)"
  sous_titre "Sources des mises à jour (réglables dans $CONFIG)"
  verifier_sources || true
  return 0
}

# porte_version <image> : la version de nginx d'une image de la porte (ex. 1.30.6)
porte_version() { local t="${1#*:}"; t="${t%%@*}"; echo "${t%-alpine}"; }
# porte_publiee : « version empreinte » de la dernière nginx STABLE (n° mineur pair) sans root, sur Docker Hub
porte_publiee() {
  local json v
  json="$(curl -fsS --max-time 20 "https://hub.docker.com/v2/repositories/$PORTE_DEPOT/tags?name=-alpine&page_size=100" 2>/dev/null)" || return 0
  v="$(jq -r '.results[].name' <<<"$json" | grep -E '^1\.[0-9]*[02468]\.[0-9]+-alpine$' | sed 's/-alpine$//' | sort -V | tail -n1)"
  [ -n "$v" ] || return 0
  local d; d="$(jq -r --arg n "$v-alpine" '.results[] | select(.name == $n) | .digest // empty' <<<"$json")"
  [[ "$d" =~ ^sha256:[0-9a-f]{64}$ ]] || d=""   # rien d'autre n'ira dans sage.conf
  echo "$v $d"
}

# controler_tous [demo|controle] : l'agent infiltré contre chaque agent de APPLIS (démo avant/après en mode test),
# puis UN BILAN, agent par agent : ✔ tient, ✘ ne tient pas, ⚠ non contrôlé (avec la raison et quoi faire).
# ECHECS = tous les agents qui ne sont pas « ✔ tient » : un agent non contrôlé n'est jamais compté comme sûr.
controler_tous() {
  local mode="${1:-controle}" a _applis echecs=() lignes=() fe fr code statut detail
  read -ra _applis <<<"$APPLIS"
  fe="$(mktemp)"; fr="$(mktemp)"
  for a in "${_applis[@]}"; do
    : > "$fe"; : > "$fr"
    set +e
    if [ "$mode" = "demo" ]; then SAGE_ERREUR_FICHIER="$fe" SAGE_RESULTAT_FICHIER="$fr" etape 90-demo "$a"
    else SAGE_ERREUR_FICHIER="$fe" SAGE_RESULTAT_FICHIER="$fr" etape 80-controle "$a" controle; fi
    code=$?
    set -e
    if [ -s "$fr" ]; then IFS='|' read -r statut detail _ < "$fr"
    else statut="non-controle"; detail="$(head -n1 "$fe" 2>/dev/null)"; [ -n "$detail" ] || detail="arrêt sans message (code $code) : voir le journal"; fi
    [ "$statut" = "tient" ] && [ "$code" -eq 0 ] || echecs+=("$a")
    lignes+=("$a|$statut|$detail|$(if [ -s "$fr" ]; then cut -d'|' -f3- "$fr"; else sed -n 's/^→ //p' "$fe" | paste -sd'|'; fi)")
  done
  rm -f "$fe" "$fr"
  ECHECS="${echecs[*]:-}"
  # Contrôle d'intégration : ce que chaque VRAI agent a tenté hors de sa fiche (bloqué : pas un échec, un signal).
  # Affiché avant le bilan, qui reste la dernière chose à l'écran.
  titre "Ce que chaque agent a tenté hors de sa fiche, depuis son déploiement"
  for a in "${_applis[@]}"; do ( charger_appli "$a" >/dev/null 2>&1 && integration --court ) || true; done
  afficher_bilan "${lignes[@]}"
}


maj() {
  charger_config
  local systeme=1 avec_nono=1 avec_porte=1 sans_emp=0
  while [ $# -gt 0 ]; do
    case "$1" in
      --sans-systeme) systeme=0 ;;
      --sans-nono) avec_nono=0 ;;
      --sans-porte) avec_porte=0 ;;
      --accepter-sans-empreinte) sans_emp=1 ;;
      *) erreur "option inconnue : $1 (voir sudo sage aide maj)" ;;
    esac; shift
  done
  install -d -m 750 "$VARLOG_DIR/deploiements"
  local DETAIL; DETAIL="$VARLOG_DIR/deploiements/$(date +%Y%m%d-%H%M%S)-maj-detail.log"
  info "détail complet : $DETAIL"

  titre "1/4 — Le système : Debian et Docker"
  if [ "$systeme" -eq 1 ]; then
    # shellcheck disable=SC1091
    if [ -f /etc/apt/sources.list.d/docker.list ] && ! grep -qF "$DOCKER_DEPOT/$(. /etc/os-release && echo "$ID") " /etc/apt/sources.list.d/docker.list; then
      depot_docker_apt || erreur "dépôt Docker injoignable : $DOCKER_DEPOT (rien n'a été mis à jour)" "vérifier DOCKER_DEPOT dans $CONFIG, puis relancer sudo sage maj"
      ok "dépôt Docker de la VM remplacé par celui de sage.conf : $DOCKER_DEPOT"
    fi
    apt-get update -qq >>"$DETAIL" 2>&1 || erreur "apt-get update a échoué : rien n'a été mis à jour (détail : $DETAIL)" "vérifier l'accès Internet de la VM et les dépôts Debian, puis relancer sudo sage maj"
    if [ -n "${DOCKER_VERSION:-}" ]; then
      apt-mark hold docker-ce docker-ce-cli >>"$DETAIL" 2>&1 || true
      info "Docker figé dans sage.conf (DOCKER_VERSION=$DOCKER_VERSION) : pas changé"
    fi
    local n; n="$(LC_ALL=C apt list --upgradable 2>/dev/null | grep -c / || true)"
    if [ "$n" -gt 0 ]; then
      if LC_ALL=C apt list --upgradable 2>/dev/null | grep -q '^docker-ce/'; then
        info "$n paquet(s) à mettre à jour, dont Docker : les agents permanents s'arrêtent quelques secondes"
      else
        info "$n paquet(s) à mettre à jour"
      fi
      DEBIAN_FRONTEND=noninteractive apt-get -y -o Dpkg::Options::=--force-confold upgrade >>"$DETAIL" 2>&1 \
        || erreur "la mise à jour du système a échoué (détail : $DETAIL)" "lire la fin du détail : tail -n 30 $DETAIL" "puis relancer sudo sage maj ; les agents ne sont pas touchés tant que cette étape échoue"
      ok "système mis à jour ($n paquet(s)) — Docker : $(docker version --format '{{.Server.Version}}' 2>/dev/null)"
    else
      ok "système déjà à jour"
    fi
    if [ -n "${DOCKER_VERSION:-}" ]; then apt-mark unhold docker-ce docker-ce-cli >>"$DETAIL" 2>&1 || true; fi
    if ! dpkg -s unattended-upgrades >/dev/null 2>&1; then
      DEBIAN_FRONTEND=noninteractive apt-get install -y -qq unattended-upgrades >>"$DETAIL" 2>&1 \
        || avert "installation de unattended-upgrades impossible (voir $DETAIL)"
    fi
    printf 'APT::Periodic::Update-Package-Lists "1";\nAPT::Periodic::Unattended-Upgrade "1";\n' > /etc/apt/apt.conf.d/20auto-upgrades
    ok "mises à jour de sécurité automatiques : actives"
    if [ -f /var/run/reboot-required ]; then avert "le système demande un redémarrage de la VM : sudo reboot, puis sudo sage controler <appli>"; fi
  else
    info "système non touché (--sans-systeme)"
  fi

  titre "2/4 — nono"
  local ancien_conf="" ancienne="$NONO_VERSION" tag="" emp="" pub
  if [ "$avec_nono" -eq 1 ]; then
    pub="$(nono_publie)"; tag="${pub%% *}"; emp="${pub#* }"
    if [ -z "$tag" ]; then
      avert "dernière version de nono introuvable ($NONO_DEPOT sur GitHub) : nono $NONO_VERSION gardé → voir sudo sage versions"
    elif ! plus_recent "$tag" "$NONO_VERSION"; then
      ok "nono $NONO_VERSION est à jour (dernière publiée : $tag)"
    else
      if [ -z "$emp" ] && [ "$sans_emp" -eq 0 ]; then
        erreur "nono $tag est publié sans empreinte vérifiable : rien n'a été changé" "attendre une publication avec empreinte, ou mettre à jour le reste sans nono : sudo sage maj --sans-nono" "en connaissance de cause seulement : sudo sage maj --accepter-sans-empreinte"
      fi
      ancien_conf="$CONFIG.avant-maj-$(date +%Y%m%d-%H%M%S)"
      cp -p "$CONFIG" "$ancien_conf"
      local url="https://github.com/$NONO_DEPOT/releases/download/$tag/nono-$tag-x86_64-unknown-linux-musl.tar.gz"
      sed -i -e "s#^NONO_VERSION=.*#NONO_VERSION=\"$tag\"#" -e "s#^NONO_URL=.*#NONO_URL=\"$url\"#" \
             -e "s#^NONO_SHA256=.*#NONO_SHA256=\"$emp\"#" "$CONFIG"
      charger_config
      ok "nono $ancienne → $tag (empreinte ${emp:-non publiée}) ; anciens réglages gardés : $ancien_conf"
    fi
  else
    info "nono non changé (--sans-nono)"
  fi

  # La porte d'entrée (seulement si elle existe) : dernière nginx stable sans root, figée par son empreinte ;
  # « deployer » (étape 3) la recrée avec la nouvelle
  local ancienne_porte="$PORTE_IMAGE" pp
  if [ "$avec_porte" -eq 1 ] && docker ps -a --format '{{.Names}}' | grep -qx sage-porte; then
    pp="$(porte_publiee)"
    if [ -z "$pp" ]; then
      avert "porte d'entrée : dernière version de nginx introuvable ($PORTE_DEPOT sur Docker Hub) : $PORTE_IMAGE gardée → voir sudo sage versions"
    elif ! plus_recent "${pp%% *}" "$(porte_version "$PORTE_IMAGE")"; then
      ok "porte d'entrée : nginx $(porte_version "$PORTE_IMAGE") est à jour (dernière stable : ${pp%% *})"
    elif [ -z "${pp#* }" ] || [ "${pp#* }" = "${pp%% *}" ]; then
      avert "porte d'entrée : nginx ${pp%% *} publié sans empreinte : $PORTE_IMAGE gardée"
    else
      [ -n "$ancien_conf" ] || { ancien_conf="$CONFIG.avant-maj-$(date +%Y%m%d-%H%M%S)"; cp -p "$CONFIG" "$ancien_conf"; }
      local nouvelle="$PORTE_DEPOT:${pp%% *}-alpine@${pp#* }"
      if grep -q '^PORTE_IMAGE=' "$CONFIG"; then sed -i "s#^PORTE_IMAGE=.*#PORTE_IMAGE=\"$nouvelle\"#" "$CONFIG"
      else printf '\n# Image de la porte d'"'"'entrée (nginx sans root), figée par son empreinte (mise à jour par « sage maj »)\nPORTE_IMAGE="%s"\n' "$nouvelle" >> "$CONFIG"; fi
      charger_config
      ok "porte d'entrée : nginx $(porte_version "$ancienne_porte") → ${pp%% *} ; anciens réglages gardés : $ancien_conf"
    fi
  elif [ "$avec_porte" -eq 0 ]; then
    info "porte d'entrée non changée (--sans-porte)"
  fi
  titre "3/4 — Reconstruire les bacs à sable"
  if [ -z "${APPLIS// /}" ]; then ok "aucun agent sur la VM : rien à reconstruire"; return 0; fi
  deployer

  titre "4/4 — L'agent infiltré attaque tous les agents"
  controler_tous
  if [ -z "$ECHECS" ]; then
    ok "tous les bacs à sable tiennent après la mise à jour ($APPLIS)"
    return 0
  fi
  if [ -n "$ancien_conf" ]; then
    avert "le bac à sable ne tient plus pour : $ECHECS — retour aux réglages d'avant ($ancien_conf : nono $ancienne, porte $ancienne_porte)"
    cp -p "$ancien_conf" "$CONFIG"
    charger_config
    deployer
    controler_tous
    [ -z "$ECHECS" ] || erreur "même avec nono $ancienne, le bac à sable ne tient pas pour : $ECHECS (voir les rapports : sudo sage traces <appli>)"
    erreur "mise à jour refusée : un bac à sable ne tenait plus avec la nouvelle version ; retour à nono $ancienne et à la porte $ancienne_porte fait, tous les bacs à sable tiennent" "rien à faire dans l'immédiat ; signaler la version refusée au mainteneur du kit (rapports : sudo sage traces <agent>)"
  fi
  erreur "après la mise à jour du système, le bac à sable ne tient plus pour : $ECHECS (voir sudo sage traces <appli>)"
}

# --- « ajouter » sûr : un agent déjà en place n'est changé qu'après confirmation de ce qui s'élargit, et
# revient tout seul à sa version précédente si la nouvelle ne tient pas.

# confirmer_changements <fiche en place> <nouvelle fiche> <nom> [<fichier .tar>] : affiche ce qui change ; s'il y a
# des élargissements, il faut retaper le nom de l'agent (au clavier), sinon rien n'est fait.
confirmer_changements() {
  local en_place="$1" fiche="$2" nom="$3" tar="${4:-}" changes l larges
  changes="$(python3 "$RACINE/lib/fiche.py" comparer "$en_place" "$fiche")" \
    || erreur "comparaison impossible avec la fiche en place ($en_place) : rien n'a été fait" "$CORR_SYSTEME"
  [ -z "$tar" ] || changes+=$'\n'"E|nouvelle image fournie : $(basename "$tar") (nouveau code)"
  changes="$(sed '/^$/d' <<<"$changes")"
  if [ -z "$changes" ]; then ok "$nom est déjà en place avec cette fiche : rien ne change, il est redéployé et recontrôlé tel quel"; INCHANGE=1; return 0; fi
  larges="$(grep -c '^E|' <<<"$changes" || true)"
  if [ "$larges" -gt 0 ]; then avert "ce qui s'ÉLARGIT pour $nom ($larges) :"; fi
  while IFS= read -r l; do [ "${l%%|*}" != E ] || echo "      + ${l#*|}"; done <<<"$changes"
  if grep -q '^[RA]|' <<<"$changes"; then
    info "ce qui se resserre ou change sans élargir :"
    while IFS= read -r l; do
      case "${l%%|*}" in R) echo "      – ${l#*|}" ;; A) echo "      · ${l#*|}" ;; esac
    done <<<"$changes"
  fi
  if [ "$larges" -eq 0 ]; then ok "aucun élargissement : pas de confirmation à donner"; return 0; fi
  [ -t 0 ] || erreur "des élargissements sont à confirmer au clavier : rien n'a été fait" "se connecter en SSH et relancer la commande à la main"
  local reponse
  read -rp "  Ces élargissements ont-ils été validés par le SOC ? Retaper « $nom » pour les accepter (autre chose = annuler) : " reponse
  [ "$reponse" = "$nom" ] || erreur "élargissements non acceptés : rien n'a été fait, $nom reste comme il était" "revoir la fiche avec le fournisseur et le SOC, puis relancer"
  install -d -m 750 "$VARLOG_DIR/deploiements"
  echo "$(date -Is) $nom : élargissements acceptés par ${SUDO_USER:-root} : $(grep '^E|' <<<"$changes" | cut -d'|' -f2- | paste -sd';' -)" \
    >> "$VARLOG_DIR/deploiements/actions.log"
  ok "élargissements acceptés (notés dans $VARLOG_DIR/deploiements/actions.log)"
}

# garder_retour <nom> : met de côté la version en place (fiche, description, fichiers de configuration, images)
garder_retour() {
  local nom="$1" d="$VARLIB_DIR/retour/$1" img base
  rm -rf "$d"; install -d -m 700 "$d"
  cp -p "$APPS_DIR/$nom.yaml" "$APPS_DIR/$nom.env" "$d/"
  [ ! -d "$APPS_DIR/$nom.fichiers" ] || cp -rp "$APPS_DIR/$nom.fichiers" "$d/"
  img="$(sed -n 's/^APP_IMAGE="\(.*\)"$/\1/p' "$APPS_DIR/$nom.env")"
  base="$(sed -n 's/^APP_IMAGE_BASE="\(.*\)"$/\1/p' "$APPS_DIR/$nom.env")"
  docker tag "$img" "sage/$nom:retour" 2>/dev/null || avert "image $img absente : le retour arrière la reconstruira"
  docker tag "$base" "sage/$nom:retour-base" 2>/dev/null || true
  printf '%s|%s\n' "$img" "$base" > "$d/images"
  ok "version en place mise de côté ($d, images sage/$nom:retour) : retour automatique si la nouvelle ne tient pas"
}

# revenir <nom> : remet la version mise de côté par garder_retour (le déploiement est fait ensuite)
revenir() {
  local nom="$1" d="$VARLIB_DIR/retour/$1" img base
  cp -p "$d/$nom.yaml" "$d/$nom.env" "$APPS_DIR/"
  rm -rf "$APPS_DIR/$nom.fichiers"; [ ! -d "$d/$nom.fichiers" ] || cp -rp "$d/$nom.fichiers" "$APPS_DIR/"
  IFS='|' read -r img base < "$d/images"
  docker image inspect "sage/$nom:retour-base" >/dev/null 2>&1 && docker tag "sage/$nom:retour-base" "$base"
  docker image inspect "sage/$nom:retour" >/dev/null 2>&1 && docker tag "sage/$nom:retour" "$img"
  ok "fiche, description, fichiers et images de la version précédente remis"
}

# oublier_retour <nom> : la nouvelle version tient, la copie de côté ne sert plus
oublier_retour() {
  rm -rf "$VARLIB_DIR/retour/$1"
  docker image rm "sage/$1:retour" "sage/$1:retour-base" >/dev/null 2>&1 || true
}

# deployer_controler <nom> : déploie puis contrôle ; ECHEC vide si le bac à sable tient et que l'agent fait son travail
deployer_controler() {
  local nom="$1" fr statut detail code
  ECHEC=""
  set +e; ( deployer "$nom" ); code=$?; set -e
  if [ "$code" -ne 0 ]; then ECHEC="le déploiement a échoué (cause juste au-dessus)"; return 0; fi
  fr="$(mktemp)"
  set +e; SAGE_RESULTAT_FICHIER="$fr" etape 80-controle "$nom" controle; code=$?; set -e
  IFS='|' read -r statut detail _ < "$fr" 2>/dev/null || true
  rm -f "$fr"
  [ "${statut:-}" = "tient" ] && [ "$code" -eq 0 ] || ECHEC="${detail:-contrôle impossible (code $code)}"
}

# ajouter <fiche.yaml> [--image <fichier.tar>] [--empreinte <sha256>] : un agent en une commande
ajouter() {
  charger_config
  local fiche="${1:-}" tar="" attendu=""
  [ -n "$fiche" ] || erreur "usage : sudo sage ajouter <fiche.yaml> [--image <fichier.tar>] [--empreinte <sha256>]"
  shift
  while [ $# -gt 0 ]; do
    case "$1" in
      --image) tar="${2:-}"; shift 2 || shift ;;
      --empreinte) attendu="${2:-}"; attendu="${attendu#sha256:}"; shift 2 || shift ;;
      *) erreur "option inconnue : $1 (voir sudo sage aide ajouter)" ;;
    esac
  done
  [ -f "$fiche" ] || erreur "fiche introuvable : $fiche" "l'envoyer d'abord depuis le PC (scp … ~), puis vérifier son nom : ls ~/*.yaml"

  titre "1/7 — Vérifier la fiche"
  if ! python3 -c 'import yaml' 2>/dev/null; then
    info "installation de python3-yaml (lecture des fiches)"
    apt-get install -y -qq python3-yaml >/dev/null || erreur "installation de python3-yaml impossible (nécessaire pour lire les fiches)" "vérifier l'accès aux dépôts Debian : sudo apt-get update ; puis sudo apt-get install -y python3-yaml"
  fi
  python3 "$RACINE/lib/fiche.py" verifier "$fiche" >/dev/null || erreur "fiche non conforme : rien n'a été fait (les raisons sont juste au-dessus)" "$PAGE_CORRIGER"
  local nom image
  nom="$(python3 -c 'import sys,yaml; print(str(yaml.safe_load(open(sys.argv[1]))["agent"]).strip())' "$fiche")"
  image="$(python3 -c 'import sys,yaml; print(str(yaml.safe_load(open(sys.argv[1]))["image"]).strip())' "$fiche")"
  ok "fiche conforme : agent $nom, image $image"
  # Agent déjà en service : ce qui change, confirmé s'il y a des élargissements, puis la version en place est
  # mise de côté (avant de charger une image, qui peut remplacer celle du même nom)
  local en_service=0; INCHANGE=0
  export SAGE_SEUL="$nom"   # les étapes ne montrent que ce qui concerne cet agent
  if [[ " $APPLIS " == *" $nom "* ]] && [ -f "$APPS_DIR/$nom.yaml" ] && [ -f "$APPS_DIR/$nom.env" ]; then
    en_service=1
    confirmer_changements "$APPS_DIR/$nom.yaml" "$fiche" "$nom" "$tar"
    garder_retour "$nom"
  fi

  titre "2/7 — L'image du fournisseur"
  if [ -n "$tar" ]; then
    [ -f "$tar" ] || erreur "fichier image introuvable : $tar" "l'envoyer d'abord depuis le PC (scp … ~), puis vérifier son nom : ls ~/*.tar"
    local calcule; calcule="$(sha256sum "$tar" | cut -d' ' -f1)"
    if [ -z "$attendu" ] && [ "$MODE" = "prod" ]; then
      erreur "en prod, l'empreinte du fichier est obligatoire : rien n'a été chargé (calculée : $calcule)" "relancer avec --empreinte <empreinte donnée par le fournisseur, par un autre canal que le fichier>"
    fi
    if [ -n "$attendu" ]; then
      [ "$calcule" = "$attendu" ] || erreur "empreinte différente de celle du fournisseur : fichier modifié ou incomplet — rien n'a été chargé (calculée : $calcule)" "recopier le .tar depuis le PC (copie interrompue ?), puis relancer" "si l'écart persiste : ne pas installer, redemander l'image et son empreinte au fournisseur"
      ok "empreinte du fichier conforme à celle du fournisseur ($calcule)"
    else
      avert "pas d'empreinte fournie : à comparer à celle du fournisseur → $calcule"
    fi
    local charge; charge="$(docker load -i "$tar" 2>&1)" || erreur "Docker n'a pas pu charger l'image : $charge" "vérifier que le fichier est bien une image (docker save, ou podman save --format docker-archive) et redemander le fichier au fournisseur si besoin"
    info "docker load : $(echo "$charge" | tail -n 2 | tr '\n' ' ')"
    docker image inspect "$image" >/dev/null 2>&1 \
      || erreur "l'image chargée ne s'appelle pas « $image » comme dans la fiche" "dans la page, champ Image : $(echo "$charge" | sed -n 's/^Loaded image: //p' | head -n1) (nom donné par le .tar), puis Exporter la fiche et relancer"
    ok "image chargée sur la VM : $image"
  else
    if [ "$MODE" = "prod" ] && [[ "$image" != *@sha256:* ]]; then
      erreur "en prod, une image de registre doit être figée par son empreinte : $image n'en a pas, rien n'a été fait" "dans la fiche : image: $image@sha256:<empreinte donnée par le fournisseur>" "ou livrer l'image en fichier : sudo sage ajouter <fiche> --image <fichier.tar> --empreinte <sha256>"
    fi
    if docker image inspect "$image" >/dev/null 2>&1; then ok "image déjà sur la VM : $image"
    else info "pas de fichier image : $image sera téléchargée au déploiement (registre)"; fi
  fi

  titre "3/7 — Ranger la fiche"
  install -d -m 755 "$APPS_DIR"
  local cible="$APPS_DIR/$nom.yaml"
  if [ "$(readlink -f "$fiche")" = "$(readlink -f "$cible" 2>/dev/null || true)" ]; then
    ok "fiche déjà en place : $cible"
  else
    if [ -f "$cible" ] && ! cmp -s "$fiche" "$cible"; then
      cp -p "$cible" "$cible.avant-$(date +%Y%m%d-%H%M%S)"
      info "ancienne fiche gardée : $cible.avant-…"
    fi
    install -m 644 "$fiche" "$cible"
    ok "fiche rangée : $cible"
  fi

  titre "4/7 — Générer la description"
  generer "$nom"

  titre "5/7 — Les clés d'API (une par flux) et les secrets propres de l'agent"
  charger_appli "$nom" >/dev/null
  local i f manque=0
  for ((i = 1; i <= FLUX_NB; i++)); do
    f="$(cle_fichier "$i")"
    if [ -s "$f" ]; then ok "flux $(cle_nom "$i") : clé déjà déposée, gardée (pour la changer : sudo sage cle $nom $(cle_nom "$i"))"
    else manque=1; fi
  done
  if [ "$manque" -eq 1 ]; then
    if [ "$MODE" = "prod" ]; then
      cle "$nom"
    else
      info "mode test : clé de démo pour les flux sans clé (vraie clé plus tard : sudo sage cle $nom, puis sudo sage deployer $nom)"
    fi
  fi
  [ -z "${AGENT_SECRETS:-}" ] || preparer_secrets_agent

  titre "6/7 — Déployer, puis l'agent infiltré attaque le bac à sable"
  deployer_controler "$nom"
  install -d -m 750 "$VARLOG_DIR/deploiements"
  if [ -z "$ECHEC" ]; then
    [ "$en_service" -eq 0 ] || oublier_retour "$nom"
    echo "$(date -Is) agent $nom ajouté par ${SUDO_USER:-root} (fiche $fiche${tar:+, image $tar})" >> "$VARLOG_DIR/deploiements/actions.log"
    titre "7/7 — $nom en service : ce qu'il a déjà tenté"
    charger_appli "$nom" >/dev/null
    local tent; tent="$(integration 2>&1 || true)"
    printf '%s\n' "$tent"
    # Le résumé en dernier : ce qu'il faut retenir, et la suite
    titre "Résumé — $nom"
    if [ "$INCHANGE" -eq 1 ]; then ok "redéployé tel quel (fiche inchangée) et contrôlé : le bac à sable tient"
    elif [ "$en_service" -eq 1 ]; then ok "nouvelle version en service, contrôlée : le bac à sable tient"
    else ok "en service, contrôlé : le bac à sable tient"; fi
    if grep -q "tentative" <<<"$tent"; then avert "il a déjà tenté des choses hors de sa fiche (bloquées) → sudo sage journaux $nom"
    else ok "rien tenté hors de sa fiche"; fi
    if [ -n "$ENTRANT_PORT" ]; then info "interrogé par https://<VM>:$PORTE_PORT/$nom/ — adresse et clé d'accès à transmettre : sudo sage acces $nom"
    elif [ "$RESTART_POLICY" = "no" ]; then info "lancé à la demande : sudo sage lancer $nom"; fi
    if [ "$MODE" = "test" ] && cle_est_demo 2>/dev/null; then info "clé de démo : pour l'appel réel au service, sudo sage cle $nom puis sudo sage deployer $nom"; fi
    info "ses journaux : sudo sage journaux $nom ; pour le SOC : sudo sage traces $nom"
    return 0
  fi

  titre "7/7 — Ça ne tient pas : $ECHEC"
  local raison="$ECHEC"
  if [ "$en_service" -eq 1 ]; then
    avert "la nouvelle version de $nom n'est pas gardée : retour à la version précédente"
    revenir "$nom"
    deployer_controler "$nom"
    if [ -z "$ECHEC" ]; then
      oublier_retour "$nom"
      echo "$(date -Is) agent $nom : nouvelle version refusée ($raison), version précédente remise (fiche $fiche)" >> "$VARLOG_DIR/deploiements/actions.log"
      erreur "nouvelle version de $nom refusée : $raison. La version précédente est remise et son bac à sable tient" \
        "voir le détail du refus : sudo sage traces $nom" "corriger avec le fournisseur, puis relancer : sudo sage ajouter $fiche"
    fi
    avert "la version précédente ne tient plus non plus ($ECHEC)"
  fi
  charger_appli "$nom" >/dev/null
  hors_service
  echo "$(date -Is) agent $nom mis hors service : $raison (fiche $fiche)" >> "$VARLOG_DIR/deploiements/actions.log"
  erreur "$nom ne tient pas : $raison. Il est mis hors service (rien ne tourne, pare-feu et porte d'entrée retirés) ; fiche, clés et rapports gardés" \
    "voir le détail : sudo sage traces $nom" "corriger la fiche dans la page (ou avec le fournisseur), puis relancer : sudo sage ajouter ~/$nom.yaml"
}

# shellcheck disable=SC2120  # sans argument : toutes les applis de APPLIS
deployer() {
  charger_config
  local applis=("$@")
  [ "${#applis[@]}" -gt 0 ] || read -ra applis <<<"$APPLIS"
  [ "${#applis[@]}" -gt 0 ] || erreur "aucun agent à déployer (APPLIS vide dans $CONFIG)" "ajouter un agent : sudo sage ajouter ~/<agent>.yaml"
  garde_fou_disque
  local a
  # Capacité de la VM d'abord, pour TOUTES les applis demandées : si l'une ne tient pas, rien n'est touché
  for a in "${applis[@]}"; do
    ( charger_appli "$a" >/dev/null && verifier_capacite deploiement >/dev/null ) || erreur "déploiement annulé avant toute modification : $a ne tient pas dans la VM" "appliquer la correction indiquée juste au-dessus, puis relancer"
  done
  for a in "${applis[@]}"; do
    etape 30-cage-image "$a"
    etape 40-pare-feu "$a"
    etape 50-deploy-app "$a"
  done
}

# appli_permanente <appli> : charge l'appli et refuse si elle est à exécution unique
appli_permanente() {
  charger_config
  charger_appli "${1:-}"
  [ "$RESTART_POLICY" != "no" ] || erreur "$APP_NOM est une tâche (permanent: non) : rien à démarrer ou arrêter" "pour la lancer : sudo sage lancer $APP_NOM ; pour la contrôler : sudo sage controler $APP_NOM"
}

lancer() {
  charger_config
  charger_appli "${1:-}"
  [ "$RESTART_POLICY" = "no" ] || erreur "$APP_NOM tourne en permanence : utiliser « sudo sage demarrer $APP_NOM » puis « sudo sage journaux $APP_NOM »"
  docker image inspect "$APP_IMAGE" >/dev/null 2>&1 || erreur "$APP_NOM n'est pas déployée : sudo sage deployer $APP_NOM"
  verifier_capacite lancement "" "" "le lancement de $APP_NOM" "sudo sage lancer $APP_NOM"
  preparer_dossiers; preparer_secrets_agent; rendre_profil   # profil et fichiers à jour (rien de long)
  info "lancement de $APP_NOM dans son bac à sable : $APP_COMMANDE"
  local code=0 sortie repere; sortie="$(mktemp)"; repere="$(mktemp)"
  set +e
  compose run --rm -T cage 2>&1 | traduire_nono | tee "$sortie"
  code=${PIPESTATUS[0]}
  set -e
  if [ "$code" -eq 0 ]; then ok "$APP_NOM a terminé normalement"
  else avertissements_nono 10 | traduire_nono | tee -a "$sortie"; diagnostic_echec "$sortie" "$repere"; avert "$APP_NOM s'est arrêtée avec le code $code"; fi
  rm -f "$sortie" "$repere"
  return 0
}

demarrer() {
  appli_permanente "${1:-}"
  docker image inspect "$APP_IMAGE" >/dev/null 2>&1 || erreur "$APP_NOM n'est pas déployée : sudo sage deployer $APP_NOM"
  verifier_capacite lancement "$(en_mo "$MEM_LIMIT")" "sage-${APP_NOM}-" "le démarrage de $APP_NOM"
  local repere; repere="$(mktemp)"
  compose up -d --no-build cage
  sleep 3
  if [ "$(compose ps --format '{{.State}}' cage 2>/dev/null | head -n1)" = "running" ]; then
    ok "$APP_NOM démarrée"; rm -f "$repere"
  else
    local sortie; sortie="$(mktemp)"
    { compose logs --tail 40 cage 2>&1; avertissements_nono 10; } | traduire_nono | tee "$sortie"
    diagnostic_echec "$sortie" "$repere"; rm -f "$sortie" "$repere"
    erreur "$APP_NOM ne tourne pas : la cause probable est juste au-dessus" "appliquer la correction indiquée, ou lire la suite : sudo sage journaux $APP_NOM"
  fi
}

arreter() {
  charger_config
  charger_appli "${1:-}"
  if [ "$RESTART_POLICY" = "no" ]; then
    # agent « à la demande » : arrêter un lancement en cours (sudo sage lancer), s'il y en a un
    local ids; ids="$(docker ps -q --filter "label=com.docker.compose.project=sage-${APP_NOM}" --filter "label=com.docker.compose.service=cage")"
    if [ -z "$ids" ]; then ok "$APP_NOM ne tourne pas : rien à arrêter"; return 0; fi
    # shellcheck disable=SC2086
    docker stop $ids >/dev/null
    ok "$APP_NOM arrêtée (lancement interrompu ; rien n'est supprimé de sa configuration)"
    return 0
  fi
  compose stop cage
  ok "$APP_NOM arrêtée (rien n'est supprimé ; « sudo sage demarrer $APP_NOM » pour la relancer)"
}

# hors_service : arrête l'agent chargé (charger_appli) et le retire de la VM — conteneur, réseau, pare-feu, porte
# d'entrée, APPLIS — sans rien demander. Garde sa fiche, sa description, ses clés, ses données et ses rapports.
hors_service() {
  install -d -m 700 "$SECRETS_DIR"; [ -d "$CLES_DIR" ] || install -d -m 500 "$CLES_DIR"   # monté par compose
  # La porte d'entrée est branchée sur le réseau d'un agent interrogé : la débrancher avant de le supprimer
  docker network disconnect -f "$(reseau_cage)" sage-porte >/dev/null 2>&1 || true
  compose --profile controle down --remove-orphans
  ok "conteneur(s) et réseau de $APP_NOM supprimés"
  etape 40-pare-feu "$APP_NOM" --retirer
  local liste=() a
  for a in $APPLIS; do [ "$a" = "$APP_NOM" ] || liste+=("$a"); done
  changer_applis "${liste[*]:-}"
  ok "retirée de APPLIS dans $CONFIG"
  if [ -n "$ENTRANT_PORT" ] || docker ps -a --format '{{.Names}}' | grep -qx sage-porte; then
    etape 60-porte   # la porte d'entrée sans cet agent (arrêtée s'il n'y a plus d'agent interrogé)
  fi
}

retirer() {
  charger_config
  charger_appli "${1:-}"
  [ -t 0 ] || erreur "le retrait demande une confirmation au clavier" "se connecter en SSH et relancer la commande à la main"
  local reponse
  read -rp "Retirer $APP_NOM de la VM (conteneur, réseau, pare-feu) ? Retaper son nom pour confirmer : " reponse
  [ "$reponse" = "$APP_NOM" ] || erreur "confirmation incorrecte : rien n'a été fait" "relancer et retaper exactement le nom de l'agent ($APP_NOM)"
  hors_service
  info "gardés : sa fiche et ses réglages ($APPS_DIR), ses clés, ses données ($VARLIB_DIR/$APP_NOM), ses journaux ($VARLOG_DIR/$APP_NOM)"
  info "image gardée : $APP_IMAGE (pour libérer la place : sudo docker image rm $APP_IMAGE)"
  info "pour le remettre : sudo sage ajouter <sa fiche.yaml>"
  install -d -m 750 "$VARLOG_DIR/deploiements"
  echo "$(date -Is) agent $APP_NOM retiré par ${SUDO_USER:-root}" >> "$VARLOG_DIR/deploiements/actions.log"
}

# desinstaller : enlève SAGE de la VM (agents, porte, pare-feu, services, images du kit, kit et dossiers),
# après une sauvegarde dans /root. Garde Docker, l'isolation et les images des fournisseurs.
desinstaller() {
  local agents=() f reponse date_s sauvegarde journal
  [ -t 0 ] || erreur "la désinstallation demande une confirmation au clavier : rien n'a été fait" "se connecter en SSH et relancer la commande à la main"
  for f in "$APPS_DIR"/*.env; do [ -e "$f" ] && agents+=("$(basename "$f" .env)"); done
  titre "Désinstaller SAGE de cette VM"
  echo "  ${C_ROUGE}${C_GRAS}Supprimé :${C_NORMAL} les agents (${agents[*]:-aucun}) : conteneurs, réseaux, règles de pare-feu,"
  echo "    services de démarrage ; la porte d'entrée ; les images sage/* et celle de la porte ;"
  echo "    le kit ($RACINE_ATTENDUE et ses anciennes versions), la commande sage, $ETC_DIR, $VARLIB_DIR, $VARLOG_DIR."
  echo "  ${C_VERT}${C_GRAS}Gardé :${C_NORMAL} Docker et l'isolation, les images des fournisseurs, alpine et hello-world."
  echo "  Avant tout, une sauvegarde de $ETC_DIR, $VARLIB_DIR et $VARLOG_DIR est faite dans /root (lisible par root seul)."
  echo "  Pour retirer un seul agent : sudo sage retirer <agent>."
  read -rp "  Taper « desinstaller » pour continuer (autre chose = annuler) : " reponse
  [ "$reponse" = "desinstaller" ] || erreur "annulé : rien n'a été fait" "pour retirer un seul agent : sudo sage retirer <agent>"

  date_s="$(date +%Y%m%d-%H%M%S)"
  sauvegarde="/root/sage-sauvegarde-$date_s.tgz"; journal="/root/sage-desinstallation-$date_s.log"
  ( umask 077; : > "$journal" )
  # Le journal va dans /root : /var/log/sage fait partie de ce qui est supprimé. tee attend la fin de la sortie.
  set +e
  desinstaller_etapes "$sauvegarde" "$journal" 2>&1 | tee -a "$journal"
  local code=${PIPESTATUS[0]}
  set -e
  return "$code"
}

# desinstaller_etapes <sauvegarde> <journal> : la désinstallation elle-même (appelée par desinstaller, après confirmation)
desinstaller_etapes() {
  local sauvegarde="$1" journal="$2" restes=0 n f r
  set -e
  echo "$(cat "$RACINE/VERSION" 2>/dev/null || echo sage) — desinstaller — $(date -Is) — par ${SUDO_USER:-root}"

  titre "1. Sauvegarde"
  ( umask 077; tar --ignore-failed-read -czpf "$sauvegarde" "$ETC_DIR" "$VARLIB_DIR" "$VARLOG_DIR" 2>/dev/null ) || true
  tar -tzf "$sauvegarde" >/dev/null 2>&1 || erreur "sauvegarde impossible ($sauvegarde) : rien n'a été supprimé" "vérifier la place libre (df -h /), puis relancer"
  chmod 600 "$sauvegarde"
  ok "sauvegarde : $sauvegarde ($(du -h "$sauvegarde" | cut -f1)) — fiches, clés, données, rapports de contrôle, journaux"

  titre "2. Agents et porte d'entrée"
  docker ps -a --format '{{.ID}} {{.Names}} {{.Label "com.docker.compose.project"}}' \
    | awk '$2 ~ /^sage-/ || $3 ~ /^sage-/ {print $1}' | xargs -r docker rm -f >/dev/null
  docker network ls --format '{{.ID}} {{.Name}} {{.Label "com.docker.compose.project"}}' \
    | awk '$2 ~ /^sage-/ || $3 ~ /^sage-/ {print $1}' | xargs -r docker network rm >/dev/null
  ok "conteneurs et réseaux sage-… supprimés (porte d'entrée comprise)"

  titre "3. Pare-feu et services de démarrage"
  while read -r f; do read -ra r <<<"$f"; iptables "${r[@]}"; done < <(iptables -S | awk '$1=="-A" && / -j SAGE-/' | sed 's/^-A/-D/')
  while read -r f; do iptables -F "$f"; iptables -X "$f"; done < <(iptables -S | awk '$1=="-N" && $2 ~ /^SAGE-/ {print $2}')
  systemctl list-units --all --plain --no-legend 'sage-*' | awk '{print $1}' | xargs -r systemctl disable --now >/dev/null 2>&1 || true
  rm -f /etc/systemd/system/sage-pare-feu@.service /etc/systemd/system/multi-user.target.wants/sage-pare-feu@*.service
  rm -f /etc/systemd/system/sage-nuit.service /etc/systemd/system/sage-nuit.timer /etc/systemd/journald.conf.d/sage.conf
  systemctl daemon-reload
  ok "règles et chaînes SAGE-… retirées, services sage-pare-feu supprimés"

  titre "4. Images du kit"
  docker images --format '{{.Repository}}:{{.Tag}}' | grep '^sage/' | xargs -r docker image rm >/dev/null || true
  docker images --format '{{.ID}} {{.Repository}}' | awk -v d="${PORTE_DEPOT:-nginxinc/nginx-unprivileged}" '$2==d {print $1}' | sort -u | xargs -r docker image rm -f >/dev/null || true
  ok "images sage/* et image de la porte supprimées"

  titre "5. Kit et dossiers"
  rm -rf "$RACINE_ATTENDUE" "$RACINE_ATTENDUE".ancien "$RACINE_ATTENDUE".avant-* /usr/local/bin/sage "$VARLIB_DIR" "$VARLOG_DIR" "$ETC_DIR"
  ok "supprimés : $RACINE_ATTENDUE (et anciennes versions), /usr/local/bin/sage, $ETC_DIR, $VARLIB_DIR, $VARLOG_DIR"
  logger -t sage "SAGE désinstallé par ${SUDO_USER:-root} ; sauvegarde $sauvegarde" 2>/dev/null || true

  titre "6. Vérification"
  n="$(docker ps -a --format '{{.Names}} {{.Label "com.docker.compose.project"}}' | grep -c 'sage-' || true)"
  if [ "$n" = 0 ]; then ok "aucun conteneur sage-…"; else avert "$n conteneur(s) sage-… restant(s) : sudo docker ps -a"; restes=1; fi
  n="$(iptables -S | grep -c 'SAGE-' || true)"
  if [ "$n" = 0 ]; then ok "aucune règle de pare-feu SAGE-…"; else avert "$n règle(s) SAGE-… restante(s) : sudo iptables -S | grep SAGE-"; restes=1; fi
  n="$(systemctl list-units --all --plain --no-legend 'sage-*' | wc -l)"
  if [ "$n" = 0 ]; then ok "aucun service sage-…"; else avert "service(s) sage-… restant(s) : systemctl list-units --all 'sage-*'"; restes=1; fi
  n="$(find "$(dirname "$RACINE_ATTENDUE")" -maxdepth 1 -name "$(basename "$RACINE_ATTENDUE")*" | wc -l)"
  for f in "$ETC_DIR" "$VARLIB_DIR" "$VARLOG_DIR" /usr/local/bin/sage; do [ ! -e "$f" ] || n=$((n + 1)); done
  if [ "$n" = 0 ]; then ok "aucun dossier du kit"; else avert "dossier(s) restant(s) : ls -d /opt/sage* $ETC_DIR $VARLIB_DIR $VARLOG_DIR"; restes=1; fi
  info "images gardées : $(docker images --format '{{.Repository}}:{{.Tag}}' | grep -v '<none>' | tr '\n' ' ')"
  info "pour vider aussi ces images (VM dédiée à SAGE) : sudo docker image prune -a"

  titre "Résultat"
  if [ "$restes" = 0 ]; then echo "  ${C_VERT}✔ SAGE est désinstallé de cette VM.${C_NORMAL}"; else echo "  ${C_JAUNE}⚠ Désinstallé, avec des restes signalés ci-dessus.${C_NORMAL}"; fi
  echo "  Sauvegarde : $sauvegarde — journal : $journal (lisibles par root seul)."
  echo "  Retrouver une fiche : sudo tar -xzf $sauvegarde -O etc/sage/apps/<agent>.yaml > ~/<agent>.yaml"
  echo "  Réinstaller : sudo unzip -q ~/sage.zip -d /opt && sudo bash /opt/sage/sage tout test (ou prod),"
  echo "    puis pour chaque fiche : sudo sage ajouter ~/<agent>.yaml (Tutoriel, § 12)."
  echo "  Une fois la réinstallation prouvée : sudo shred -u $sauvegarde"
  [ "$restes" = 0 ]
}

certificat() {
  charger_config
  local cert="${1:-}" cle="${2:-}"
  [ -n "$cert" ] && [ -n "$cle" ] || erreur "usage : sudo sage certificat <fichier du certificat> <fichier de la clé privée>"
  [ -r "$cert" ] || erreur "certificat introuvable : $cert" "l'envoyer d'abord sur la VM (scp … ~), puis vérifier son nom : ls ~"
  [ -r "$cle" ] || erreur "clé privée introuvable : $cle" "l'envoyer d'abord sur la VM (scp … ~), puis vérifier son nom : ls ~"
  openssl x509 -in "$cert" -noout 2>/dev/null || erreur "$cert n'est pas un certificat au format PEM (-----BEGIN CERTIFICATE-----)" "demander le certificat au format PEM (ou le convertir : openssl x509 -inform DER -in cert.cer -out cert.pem)"
  openssl pkey -in "$cle" -noout 2>/dev/null || erreur "$cle n'est pas une clé privée au format PEM, ou elle est protégée par un mot de passe" "retirer le mot de passe : openssl pkey -in cle-protegee.pem -out cle.pem (puis supprimer la copie protégée)"
  [ "$(openssl x509 -in "$cert" -noout -pubkey | sha256sum)" = "$(openssl pkey -in "$cle" -pubout | sha256sum)" ] \
    || erreur "le certificat et la clé ne vont pas ensemble : rien n'a été changé" "vérifier qu'il s'agit de la paire fournie ensemble par l'autorité de certification"
  openssl x509 -in "$cert" -noout -checkend 0 >/dev/null || erreur "ce certificat est EXPIRÉ ($(openssl x509 -in "$cert" -noout -enddate | cut -d= -f2)) : rien n'a été changé" "demander un certificat à jour à l'autorité de certification"
  openssl x509 -in "$cert" -noout -checkend 2592000 >/dev/null || avert "ce certificat expire dans moins de 30 jours : prévoir son renouvellement"
  info "certificat : $(openssl x509 -in "$cert" -noout -subject | sed 's/^subject= *//')"
  info "délivré par : $(openssl x509 -in "$cert" -noout -issuer | sed 's/^issuer= *//')"
  info "valable jusqu'au : $(openssl x509 -in "$cert" -noout -enddate | cut -d= -f2)"
  local tls="$PORTE_DIR/tls" u ancien="" attendu servi
  u="$(uid_hote_de "$PORTE_UID")"
  install -d -m 711 "$PORTE_DIR"
  if [ -d "$tls" ]; then ancien="$tls.avant-$(date +%Y%m%d-%H%M%S)"; cp -a "$tls" "$ancien"; info "ancien certificat gardé : $ancien"; fi
  install -d -m 500 -o "$u" -g "$u" "$tls"
  install -m 400 -o "$u" -g "$u" "$cert" "$tls/cert.pem"
  install -m 400 -o "$u" -g "$u" "$cle" "$tls/cle.pem"
  ok "certificat copié dans $tls"
  install -d -m 750 "$VARLOG_DIR/deploiements"
  if [ "$(docker inspect -f '{{.State.Running}}' sage-porte 2>/dev/null)" != "true" ]; then
    if docker ps -a --format '{{.Names}}' | grep -qx sage-porte; then etape 60-porte
    else info "pas encore de porte d'entrée sur la VM : il servira dès qu'un agent interrogé sera déployé"; return 0; fi
  else
    # La configuration de la porte ne change pas : il faut lui faire relire le certificat (rechargement sans coupure).
    # Si nginx refuse le nouveau certificat, on remet l'ancien : la porte ne doit jamais rester sans certificat valable.
    if ! docker exec sage-porte nginx -t >/dev/null 2>&1 || ! docker exec sage-porte nginx -s reload >/dev/null 2>&1; then
      if [ -n "$ancien" ]; then rm -rf "$tls"; cp -a "$ancien" "$tls"; docker exec sage-porte nginx -s reload >/dev/null 2>&1 || true; fi
      erreur "nginx refuse ce certificat : l'ancien a été remis, la porte continue de tourner avec lui" \
             "vérifier que le fichier du certificat contient le certificat du serveur PUIS ceux des autorités intermédiaires (au format PEM), et relancer"
    fi
    ok "porte d'entrée rechargée sans coupure"
  fi
  # Vérifier ce que la porte présente vraiment (et pas seulement ce qui a été copié)
  sleep 1
  attendu="$(openssl x509 -in "$tls/cert.pem" -noout -fingerprint -sha256 | cut -d= -f2)"
  servi="$(openssl s_client -connect "127.0.0.1:$PORTE_PORT" </dev/null 2>/dev/null | openssl x509 -noout -fingerprint -sha256 2>/dev/null | cut -d= -f2)"
  if [ -n "$servi" ] && [ "$servi" = "$attendu" ]; then
    ok "la porte présente bien le nouveau certificat (port $PORTE_PORT)"
  else
    avert "la porte ne présente pas encore le nouveau certificat (empreinte présentée : ${servi:-aucune})"
    info "  → redémarrer la porte (coupure de quelques secondes pour les agents interrogés) : sudo docker restart sage-porte, puis sudo sage etat"
  fi
  echo "$(date -Is) certificat de la porte installé par ${SUDO_USER:-root} ($(openssl x509 -in "$cert" -noout -subject))" >> "$VARLOG_DIR/deploiements/actions.log"
  info "les copies déposées dans le dossier personnel ne servent plus : shred -u $cle $cert"
}

acces() {
  charger_config
  charger_appli "${1:-}"
  [ -n "$ENTRANT_PORT" ] || erreur "$APP_NOM n'est pas interrogé : sa fiche ne déclare pas de flux entrant" "s'il doit l'être : dans la page, Ses flux → type Entrant, ses actions, permanent: oui ; puis sudo sage ajouter ~/$APP_NOM.yaml"
  local f="$PORTE_DIR/cles/$APP_NOM"
  case "${2:-}" in
    ""|--nouvelle-cle) [ $# -le 2 ] || erreur "argument en trop : ${3}" "sudo sage acces $APP_NOM [--nouvelle-cle]" ;;
    *) erreur "option inconnue : $2 (rien n'a été fait)" "pour changer la clé d'accès : sudo sage acces $APP_NOM --nouvelle-cle" ;;
  esac
  if [ "${2:-}" = "--nouvelle-cle" ]; then
    [ -t 0 ] || erreur "le changement de clé demande une confirmation au clavier" "se connecter en SSH et relancer la commande à la main"
    local reponse
    read -rp "Nouvelle clé d'accès pour $APP_NOM : l'ancienne cessera aussitôt de fonctionner. Retaper son nom pour confirmer : " reponse
    [ "$reponse" = "$APP_NOM" ] || erreur "confirmation incorrecte : rien n'a été fait" "relancer et retaper exactement le nom de l'agent ($APP_NOM)"
    rm -f "$f"
    local detail; detail="$(journal_detail nouvelle-cle)"
    etape 60-porte >"$detail" 2>&1 || erreur "la porte d'entrée n'a pas pris la nouvelle clé (détail : $detail)" "relancer : sudo sage deployer $APP_NOM"
    chmod 640 "$detail"
    install -d -m 750 "$VARLOG_DIR/deploiements"
    echo "$(date -Is) nouvelle clé d'accès pour $APP_NOM par ${SUDO_USER:-root}" >> "$VARLOG_DIR/deploiements/cles.log"
    ok "nouvelle clé en service, l'ancienne ne fonctionne plus (les autres agents n'ont pas été coupés)"
  fi
  [ -s "$f" ] || erreur "pas encore de clé d'accès : déployer d'abord l'agent (sudo sage deployer $APP_NOM)"
  local ip; ip="$(hostname -I 2>/dev/null | awk '{print $1}')"
  titre "Accès à $APP_NOM"
  echo "  adresse  : https://${ip:-<VM>}:$PORTE_PORT/$APP_NOM/"
  if [ -n "$ENTRANT_ACTIONS" ]; then
    local a premier=1; IFS=';' read -r -a _acts <<< "$ENTRANT_ACTIONS"
    for a in "${_acts[@]}"; do
      if [ "$premier" -eq 1 ]; then echo "  permis   : ${a%% *} /$APP_NOM${a#* }"; premier=0
      else echo "             ${a%% *} /$APP_NOM${a#* }"; fi
    done
  else
    echo "  permis   : tous les chemins de l'agent (aucune action déclarée dans sa fiche)"
  fi
  echo "  en-tête  : Authorization: Bearer <clé>"
  echo "  clé      : $(cat "$f")"
  echo
  avert "la clé se transmet à l'appelant par un canal sûr ; elle n'est écrite dans aucun journal"
}

# ====================================================================== OBSERVER ET PROUVER
# date_rapport <fichier> : « 10/12 13:13 » d'après le nom (controle-20261210-131304.json, 20261210-131116-tout.log)
date_rapport() {
  local b; b="$(basename "$1")"; b="$(grep -oE '[0-9]{8}-[0-9]{6}' <<<"$b" | head -n1)"
  [ -n "$b" ] && echo "${b:6:2}/${b:4:2} ${b:9:2}:${b:11:2}" || echo "?"
}

# sous_titre <texte> : un intertitre dans une commande (le titre « === … === » reste pour la commande elle-même)
sous_titre() { echo; echo "  ${C_GRAS}$1${C_NORMAL}"; }

# case_ <largeur> <couleur> <texte> : une case de tableau alignée (la couleur ne compte pas dans la largeur)
case_() {
  local LC_ALL=C.UTF-8 n
  n=$(( $1 - ${#3} )); [ "$n" -gt 0 ] || n=0
  printf '%s%s%*s%s' "$2" "$3" "$n" "" "${2:+$C_NORMAL}"
}

# etat_ligne : une ligne du tableau de « etat » pour l'agent chargé, puis ses problèmes (« P|marque|texte »)
etat_ligne() {
  local etat cle porte ctrl c_etat="" c_cle="" c_porte="" c_ctrl="" i f demo=() absente=() conteneur dernier e
  conteneur="$(compose ps -a --format '{{.State}}' cage 2>/dev/null | head -n1)"
  if [[ " $APPLIS " != *" $APP_NOM "* ]]; then etat="· retiré"
  elif [ "$RESTART_POLICY" = "no" ]; then etat="· à la demande"
  elif [ "$conteneur" = "running" ]; then etat="✔ en marche"; c_etat="$C_VERT"
  else etat="✘ ${conteneur:-absent}"; c_etat="$C_ROUGE"; echo "P|✘|conteneur ${conteneur:-absent} → sudo sage demarrer $APP_NOM (cause : sudo sage journaux $APP_NOM)"; fi
  for ((i = 1; i <= FLUX_NB; i++)); do
    f="$(cle_fichier "$i")"
    if [ ! -s "$f" ]; then absente+=("$(cle_nom "$i")"); elif cle_demo "$f"; then demo+=("$(cle_nom "$i")"); fi
  done
  if [ "$FLUX_NB" -eq 0 ]; then cle="—"
  elif [ "${#absente[@]}" -gt 0 ]; then cle="✘ absente"; c_cle="$C_ROUGE"; echo "P|✘|clé d'API absente → sudo sage cle $APP_NOM"
  elif [ "${#demo[@]}" -gt 0 ]; then cle="⚠ démo (${#demo[@]})"; c_cle="$C_JAUNE"; echo "P|⚠|clé de démo : l'appel réel au service n'est pas prouvé → sudo sage cle $APP_NOM"
  elif [ "$FLUX_NB" -eq 1 ]; then cle="✔ déposée"; c_cle="$C_VERT"
  else cle="✔ $FLUX_NB déposées"; c_cle="$C_VERT"; fi
  if [ -z "$ENTRANT_PORT" ]; then porte="—"
  elif [ -s "$PORTE_DIR/cles/$APP_NOM" ]; then porte="/$APP_NOM/"
  else porte="✘ sans clé"; c_porte="$C_ROUGE"; echo "P|✘|interrogé, mais sans clé d'accès → sudo sage deployer $APP_NOM"; fi
  iptables -S "SAGE-${APP_NOM:0:15}" >/dev/null 2>&1 || echo "P|✘|pare-feu absent → sudo sage deployer $APP_NOM"
  local de dt; read -r de dt < <(donnees_etat)
  case "$de" in
    depasse) echo "P|✘|données $(mo_lisible "$dt"), au-delà de la limite de $(mo_lisible "$DONNEES_MAX_MO") : arrêté par le contrôle de nuit → faire le tri dans $DONNEES, ou relever DONNEES_MAX_MO dans $CONFIG" ;;
    avert) echo "P|⚠|données $(mo_lisible "$dt"), plus de 80 % de la limite de $(mo_lisible "$DONNEES_MAX_MO") → faire le tri dans $DONNEES, ou relever DONNEES_MAX_MO dans $CONFIG" ;;
  esac
  if [ -n "$AGENT_SECRETS" ]; then
    local x v; IFS=';' read -r -a _l <<< "$AGENT_SECRETS"
    for x in "${_l[@]}"; do v="${x%%:*}"; [ -s "$SECRETS_AGENT/$v" ] || echo "P|✘|secret propre $v absent → sudo sage deployer $APP_NOM"; done
  fi
  # shellcheck disable=SC2012
  dernier="$(ls -1t "$RAPPORTS"/controle-*.json "$RAPPORTS"/demo-*.json 2>/dev/null | head -n1 || true)"
  if [ -z "$dernier" ]; then ctrl="⚠ jamais"; c_ctrl="$C_JAUNE"; echo "P|⚠|jamais contrôlé → sudo sage controler $APP_NOM"
  else
    e="$(jq -r '.echecs' "$dernier" 2>/dev/null || echo '?')"
    if [ "$e" = 0 ]; then ctrl="✔ $(date_rapport "$dernier")"; c_ctrl="$C_VERT"
    else ctrl="✘ $(date_rapport "$dernier"), $e échec(s)"; c_ctrl="$C_ROUGE"; echo "P|✘|dernier contrôle en échec → sudo sage controler $APP_NOM"; fi
  fi
  echo "L|  $(case_ 18 "" "$APP_NOM") $(case_ 16 "$c_etat" "$etat") $(case_ 20 "$c_cle" "$cle") $(case_ 14 "$c_porte" "$porte") $(case_ 1 "$c_ctrl" "$ctrl")"
}

# etat_detail : tout ce qu'on sait d'un agent (sudo sage etat <agent>)
etat_detail() {
  local i f x v dernier
  titre "État de $APP_NOM — image $APP_IMAGE, réseau $CAGE_SUBNET"
  [[ " $APPLIS " == *" $APP_NOM "* ]] || info "pas dans APPLIS (retiré, ou pas encore ajouté)"
  if [ "$RESTART_POLICY" = "no" ]; then info "lancé à la demande (sudo sage lancer $APP_NOM) : rien ne tourne entre deux lancements"
  elif [ "$(compose ps -a --format '{{.State}}' cage 2>/dev/null | head -n1)" = "running" ]; then ok "en marche"
  else ko "arrêté → sudo sage demarrer $APP_NOM (cause : sudo sage journaux $APP_NOM)"; fi
  if iptables -S "SAGE-${APP_NOM:0:15}" >/dev/null 2>&1; then ok "pare-feu actif"; else ko "pare-feu absent → sudo sage deployer $APP_NOM"; fi
  for ((i = 1; i <= FLUX_NB; i++)); do
    f="$(cle_fichier "$i")"
    if [ ! -s "$f" ]; then ko "clé « $(cle_nom "$i") » absente → sudo sage deployer $APP_NOM"
    elif cle_demo "$f"; then avert "clé « $(cle_nom "$i") » : clé de démo → sudo sage cle $APP_NOM $(cle_nom "$i")"
    else ok "clé « $(cle_nom "$i") » déposée"; fi
  done
  if [ -n "$AGENT_SECRETS" ]; then
    IFS=';' read -r -a _l <<< "$AGENT_SECRETS"
    for x in "${_l[@]}"; do v="${x%%:*}"; if [ -s "$SECRETS_AGENT/$v" ]; then ok "secret propre $v présent"; else ko "secret propre $v absent → sudo sage deployer $APP_NOM"; fi; done
  fi
  if [ -n "$ENTRANT_PORT" ]; then
    if [ -s "$PORTE_DIR/cles/$APP_NOM" ]; then ok "interrogé par la porte d'entrée : /$APP_NOM/ → son port $ENTRANT_PORT (adresse et clé : sudo sage acces $APP_NOM)"
    else ko "interrogé, mais sans clé d'accès → sudo sage deployer $APP_NOM"; fi
  fi
  info "limites : mémoire $MEM_LIMIT, $CPU_LIMIT CPU, $PIDS_LIMIT processus, /tmp $TMP_LIMIT"
  local de dt; read -r de dt < <(donnees_etat)
  case "$de" in
    depasse) ko "données : $(mo_lisible "$dt"), au-delà de la limite de $(mo_lisible "$DONNEES_MAX_MO") ($DONNEES)" ;;
    avert) avert "données : $(mo_lisible "$dt"), plus de 80 % de la limite de $(mo_lisible "$DONNEES_MAX_MO") ($DONNEES)" ;;
    *) info "données : $(mo_lisible "$dt") sur $(mo_lisible "$DONNEES_MAX_MO") permis ($DONNEES)" ;;
  esac
  # shellcheck disable=SC2012
  dernier="$(ls -1t "$RAPPORTS"/controle-*.json "$RAPPORTS"/demo-*.json 2>/dev/null | head -n1 || true)"
  if [ -n "$dernier" ]; then info "dernier contrôle : $(date_rapport "$dernier"), $(jq -r '.echecs' "$dernier") échec(s) ($dernier)"
  else avert "jamais contrôlé → sudo sage controler $APP_NOM"; fi
  info "ce qu'il a tenté, ce qui a été bloqué : sudo sage traces $APP_NOM"
}

etat() {
  charger_config
  if [ -n "${1:-}" ]; then charger_appli "$1"; etat_detail; return 0; fi
  titre "État de la VM — kit $(cat "$RACINE/VERSION" 2>/dev/null || echo '?') — mode $MODE"
  if command -v docker >/dev/null && docker info >/dev/null 2>&1; then
    local rot; rot="$(jq -r '(.["log-opts"]["max-size"] // "?") + " × " + (.["log-opts"]["max-file"] // "?")' /etc/docker/daemon.json 2>/dev/null || echo 'non réglés')"
    if isolation_active; then ok "Docker $(docker version --format '{{.Server.Version}}'), isolation des conteneurs active, journaux Docker limités ($rot)"
    else ko "Docker $(docker version --format '{{.Server.Version}}') : isolation des conteneurs NON active → sudo sage installer"; fi
  else
    ko "Docker absent ou arrêté → sudo sage installer"
    return 0
  fi
  capacite_vm
  local perm=0 n p m
  while read -r n p m; do [ "$p" = "oui" ] && perm=$(( perm + m )); done < <(APP_NOM="" limites_applis)
  info "mémoire : $RAM_MO Mo et $CPU_VM CPU — $RESERVE_MO Mo gardés pour le système, $perm Mo réservés par les agents permanents (sur $DISPO_MO), $(memoire_en_marche) Mo utilisés en ce moment"

  local a f sortie tableau="" problemes="" nb=0
  for f in "$APPS_DIR"/*.env; do
    [ -e "$f" ] || break
    a="$(basename "$f" .env)"; nb=$((nb + 1))
    sortie="$( (charger_appli "$a" >/dev/null 2>&1 && etat_ligne) || echo "L|  $a : description illisible → sudo sage generer $a")"
    tableau+="$(grep '^L|' <<<"$sortie" | cut -d'|' -f2- || true)"$'\n'
    problemes+="$(grep '^P|' <<<"$sortie" | awk -F'|' -v a="$a" '{ print $2 " " a " : " $3 }' || true)"
    grep -q '^P|' <<<"$sortie" && problemes+=$'\n'
  done
  sous_titre "Agents ($nb)"
  if [ "$nb" -eq 0 ]; then info "aucun agent : sudo sage ajouter <fiche.yaml>"
  else
    echo "  $(case_ 18 "" "agent") $(case_ 16 "" "état") $(case_ 20 "" "clés") $(case_ 14 "" "porte") dernier contrôle"
    printf '%s' "$tableau"
  fi
  local disque; disque="$(disque_etat)"
  problemes+="$(grep '^P|' <<<"$disque" | awk -F'|' '{ print $2 " " $3 }' || true)"$'\n'
  if [ -s "$SOURCES_ETAT" ] && grep -q '^[^#]' "$SOURCES_ETAT"; then
    problemes+="$(grep '^[^#]' "$SOURCES_ETAT" | sed "s|^|⚠ mises à jour : |; s|\$| ($(head -n1 "$SOURCES_ETAT" | sed 's/^# //'))|")"$'\n'
  fi
  if [ -n "$(tr -d '\n' <<<"$problemes")" ]; then
    sous_titre "À faire"
    sed '/^$/d; s/^/    /' <<<"$problemes"
  fi

  if docker ps -a --format '{{.Names}}' | grep -qx sage-porte; then
    sous_titre "Porte d'entrée (port $PORTE_PORT)"
    local version; version="$(sed -n 's/.*nginx-unprivileged:\([0-9.]*\).*/\1/p' <<<"$PORTE_IMAGE")"
    if [ "$(docker inspect -f '{{.State.Running}}' sage-porte 2>/dev/null)" = "true" ]; then ok "en marche (nginx ${version:-?})"; else ko "arrêtée → sudo sage deployer"; fi
    local c="$PORTE_DIR/tls/cert.pem" fin
    if [ -s "$c" ]; then
      fin="$(date -d "$(openssl x509 -in "$c" -noout -enddate 2>/dev/null | cut -d= -f2)" '+%d/%m/%Y' 2>/dev/null || echo '?')"
      if [ "$(openssl x509 -in "$c" -noout -subject | sed 's/^subject= *//')" = "$(openssl x509 -in "$c" -noout -issuer | sed 's/^issuer= *//')" ]; then
        if [ "$MODE" = "prod" ]; then ko "certificat de test (auto-signé, jusqu'au $fin) : en prod, installer le certificat de l'établissement → sudo sage certificat …"
        else info "certificat de test (auto-signé, jusqu'au $fin) : suffisant en test ; en prod → sudo sage certificat …"; fi
      elif ! openssl x509 -in "$c" -noout -checkend 0 >/dev/null; then ko "certificat EXPIRÉ le $fin → sudo sage certificat …"
      elif ! openssl x509 -in "$c" -noout -checkend 2592000 >/dev/null; then avert "certificat : expire le $fin (moins de 30 jours) → sudo sage certificat …"
      else ok "certificat valable jusqu'au $fin"; fi
    fi
  fi
  sous_titre "Disque"
  local l
  while IFS='|' read -r _ k l; do
    case "$k" in ok) ok "$l" ;; avert) avert "$l" ;; ko) ko "$l" ;; *) info "$l" ;; esac
  done < <(grep '^L|' <<<"$disque")
  echo
  info "détail d'un agent : sudo sage etat <agent> ; ce qu'il a tenté : sudo sage traces <agent>"
}


# condenser_sortie : enlève le préfixe de Docker Compose (« cage-1  | »), raccourcit l'horodatage et regroupe
# les lignes identiques qui se suivent (« … la même ligne ×200 »), pour qu'on voie ce qui change
condenser_sortie() {
  sed -u -E 's/^[^|]*\|[[:space:]]?//' | awk '
    function vider() { if (nb > 1) printf "      … la même ligne encore %d fois, jusqu'\''à %s\n", nb - 1, fin; nb = 0 }
    { h = ""; m = $0
      if ($1 ~ /^[0-9]{4}-[0-9]{2}-[0-9]{2}T/) { h = substr($1, 9, 2) "/" substr($1, 6, 2) " " substr($1, 12, 8); m = substr($0, length($1) + 2) }
      if (m == prec) { nb++; fin = h; next }
      vider(); print (h != "" ? h "  " : "") m; prec = m; nb = 1; fin = h }
    END { vider() }'
}

journaux() {
  charger_config
  charger_appli "${1:-}"
  local n="${2:-50}"
  [[ "$n" =~ ^[0-9]+$ ]] || erreur "nombre de lignes invalide : $n" "un nombre entier, ex. sudo sage journaux $APP_NOM 200"
  titre "Journaux de déploiement de $APP_NOM"
  local id="" debut="" redem=0 etat_txt="" dernier="" n_avert=0 n_tent="" tent=""
  local j repere sortie; repere="$(mktemp)"; sortie="$(mktemp)"; touch -d '30 days ago' "$repere"
  local sources=("$sortie")

  sous_titre "L'agent"
  if [ "$RESTART_POLICY" = "no" ]; then
    dernier="$(grep -l "lancement de $APP_NOM dans son bac à sable" "$VARLOG_DIR"/deploiements/*-lancer.log 2>/dev/null | sort | tail -n1 || true)"
    if [ -n "$dernier" ]; then etat_txt="lancé à la demande, dernier lancement le $(date_rapport "$dernier")"; info "$etat_txt"
    else etat_txt="lancé à la demande, jamais lancé"; info "$etat_txt → sudo sage lancer $APP_NOM"; fi
  else
    id="$(compose ps -aq cage 2>/dev/null | head -n1)"
    if [ -z "$id" ]; then etat_txt="pas déployé"; ko "$etat_txt → sudo sage deployer $APP_NOM"
    elif [ "$(docker inspect -f '{{.State.Running}}' "$id")" = "true" ]; then
      debut="$(docker inspect -f '{{.Created}}' "$id")"; redem="$(docker inspect -f '{{.RestartCount}}' "$id")"
      etat_txt="déployé le $(date -d "$debut" '+%d/%m %H:%M'), en marche, $redem redémarrage(s) depuis"
      if [ "$redem" -eq 0 ]; then ok "$etat_txt"; else avert "$etat_txt : il a planté et Docker l'a relancé, la cause est dans ce qu'il affiche ci-dessous"; fi
    else
      etat_txt="arrêté (code de sortie $(docker inspect -f '{{.State.ExitCode}}' "$id"), le $(date -d "$(docker inspect -f '{{.State.FinishedAt}}' "$id")" '+%d/%m %H:%M'))"
      ko "$etat_txt : la cause est dans ce qu'il affiche ci-dessous → une fois corrigé : sudo sage demarrer $APP_NOM"
    fi
  fi

  sous_titre "Ce qu'il affiche (les $n dernières lignes, heure UTC)"
  if [ "$RESTART_POLICY" = "no" ]; then
    [ -z "$dernier" ] || { tail -n "$n" "$dernier"; cp "$dernier" "$sortie"; }
  else
    compose logs --tail "$n" --timestamps cage 2>&1 | traduire_nono | condenser_sortie | sed 's/^/    /'
    info "plus de lignes : sudo sage journaux $APP_NOM 500 ; tout, sans regroupement : sudo docker logs \$(sudo docker ps -aqf name=$APP_NOM)"
    compose logs --since 24h cage 2>&1 | traduire_nono >"$sortie" || true
  fi
  while read -r j; do
    [ -n "$j" ] || continue
    sources+=("$j")
    sous_titre "Journal écrit par l'agent lui-même : $j"
    lire "$j" | tail -n "$n" | cut -c1-400 | sed 's/^/    /'
  done < <(journaux_agent "$repere")

  if [ -f "$AUDIT/agent-nono.log" ]; then
    local avs
    if [ -n "$debut" ]; then
      sous_titre "Avertissements de nono depuis son déploiement"
      avs="$(awk -v d="${debut:0:19}" 'substr($0, 1, 19) >= d' "$AUDIT/agent-nono.log" | grep -E '^[^ ]+ +(WARN|ERROR) ' | tail -n 10 || true)"
    else
      sous_titre "Avertissements de nono, les 10 derniers"
      avs="$(avertissements_nono 10 || true)"
    fi
    local plus_vieux=0
    [ -z "$debut" ] || plus_vieux="$(awk -v d="${debut:0:19}" 'substr($0, 1, 19) < d' "$AUDIT/agent-nono.log" | grep -cE '^[^ ]+ +(WARN|ERROR) ' || true)"
    [ "$plus_vieux" -eq 0 ] || info "$plus_vieux autre(s), d'avant ce déploiement (une version précédente) : $AUDIT/agent-nono.log"
    if [ -z "$avs" ]; then ok "aucun depuis ce déploiement"
    else
      n_avert="$(grep -c . <<<"$avs")"
      awk '{ printf "    %s/%s %s  ", substr($1, 9, 2), substr($1, 6, 2), substr($1, 12, 8); $1 = ""; sub(/^ +/, ""); print }' <<<"$avs" | traduire_nono | cut -c1-300
      if grep -q 'handshake failed' <<<"$avs"; then
        info "« handshake failed » : un programme de l'agent n'a pas accepté le certificat du relais de nono. Il doit faire confiance au fichier donné par SSL_CERT_FILE ; à vérifier avec sudo sage diagnostic-flux $APP_NOM (étape 4)"
      fi
    fi

    if [ -n "$debut" ]; then
      sous_titre "Ce qu'il a tenté hors de sa fiche depuis son déploiement, et quoi faire"
      tent="$(integration 2>&1 || true)"
    else
      sous_titre "Ce qu'il a tenté hors de sa fiche sur 24 h, et quoi faire"
      tent="$(integration --depuis "24 hours ago" 2>&1 || true)"
    fi
    printf '%s\n' "$tent"
    n_tent="$(grep -oE '[0-9]+ tentative' <<<"$tent" | head -n1 | cut -d' ' -f1 || true)"
  else
    sous_titre "Ce que le bac à sable a refusé"
    refus_resume "${sources[@]}"   # agent déployé par un ancien kit (sans journal nono) : déduit de ce qu'il affiche
  fi
  rm -f "$repere" "$sortie"

  # Le résumé en dernier : il reste à l'écran
  titre "Résumé de $APP_NOM"
  info "$etat_txt"
  if [ ! -f "$AUDIT/agent-nono.log" ]; then avert "pas de journal de nono : ce que l'agent a tenté n'est pas connu → sudo sage deployer $APP_NOM"; return 0; fi
  if [ "$n_avert" -gt 0 ]; then avert "$n_avert avertissement(s) de nono (ci-dessus)"; else ok "aucun avertissement de nono"; fi
  if [ -n "$n_tent" ]; then avert "$n_tent tentative(s) hors de sa fiche, toutes bloquées : si l'agent en a besoin, la ligne à ajouter à la fiche est ci-dessus"
  elif grep -q "pas en marche" <<<"${tent:-}"; then info "pas en marche : rien à regarder"
  else ok "rien tenté hors de sa fiche"; fi
}

traces() {
  charger_config
  charger_appli "${1:-}"
  local n_ctrl=3 n_appels=6
  case "${2:-}" in
    "") ;; --tout) n_ctrl=100000; n_appels=100000; export TENTATIVES_MAX=100000 ;;
    *) erreur "option inconnue : $2 (rien n'a été fait)" "sudo sage traces $APP_NOM [--tout]" ;;
  esac
  titre "Journaux de sécurité de $APP_NOM"
  local tentatives n_tent dernier_ctrl="" e_ctrl="" resume_porte=""

  sous_titre "Ce qu'il a tenté hors de sa fiche"
  tentatives="$(integration --liste 2>&1 || true)"
  printf '%s\n' "$tentatives"
  n_tent="$(grep -oE '[0-9]+ tentative' <<<"$tentatives" | head -n1 | cut -d' ' -f1 || true)"

  sous_titre "Pare-feu, sur 24 h"
  local prefixe="${CAGE_SUBNET%.*}." refus total n_agent   # ex. 172.30.10. (réseaux en /24)
  refus="$(journalctl -k --since '-24h' 2>/dev/null | grep 'SAGE-REFUS' | grep -F "SRC=$prefixe" || true)"
  total="$(grep -c . <<<"$refus" || true)"; n_agent="$(grep -cF "SRC=$CAGE_IP " <<<"$refus" || true)"
  local cx_agent cx_ctrl
  cx_agent="$(grep -F "SRC=$CAGE_IP " <<<"$refus" | grep -oE 'DST=[^ ]+|DPT=[0-9]+' | paste -d: - - | sort -u | grep -c . || true)"
  cx_ctrl="$(grep -vF "SRC=$CAGE_IP " <<<"$refus" | grep -oE 'DST=[^ ]+|DPT=[0-9]+' | paste -d: - - | sort -u | grep -c . || true)"
  if [ "$total" -eq 0 ]; then ok "rien de bloqué"
  else
    if [ "$n_agent" -gt 0 ]; then
      local id_c debut_c avant=""
      id_c="$(compose ps -q cage 2>/dev/null | head -n1)"
      debut_c="$(docker inspect -f '{{.Created}}' "$id_c" 2>/dev/null || true)"
      if [ -n "$debut_c" ]; then
        local recents; recents="$(journalctl -k --since "@$(date -d "$debut_c" +%s)" 2>/dev/null | grep 'SAGE-REFUS' | grep -cF "SRC=$CAGE_IP " || true)"
        [ "$recents" -ge "$n_agent" ] || avant=" ; $((n_agent - recents)) paquet(s) datent d'avant son déploiement"
      fi
      info "venant de l'agent : $cx_agent destination(s) bloquée(s) ($n_agent paquets, le système réessaie)$avant"
    fi
    [ "$((total - n_agent))" -eq 0 ] || info "venant des attaques du contrôle : $cx_ctrl destination(s) bloquée(s) ($((total - n_agent)) paquets) — normal, c'est le contrôle qui les tente"
  fi


  if [ "$n_ctrl" -eq 3 ]; then sous_titre "Contrôles (les 3 derniers)"; else sous_titre "Contrôles (tous)"; fi
  local r e
  # shellcheck disable=SC2012
  for r in $(ls -1t "$RAPPORTS"/controle-*.json "$RAPPORTS"/demo-*.json 2>/dev/null | head -n "$n_ctrl"); do
    e="$(jq -r '.echecs' "$r" 2>/dev/null || echo '?')"
    [ -n "$dernier_ctrl" ] || { dernier_ctrl="$(date_rapport "$r")"; e_ctrl="$e"; }
    if [ "$e" = 0 ]; then echo "    ${C_VERT}✔${C_NORMAL} $(date_rapport "$r")  $(case_ 9 "" "$(basename "$r" | cut -d- -f1)") 0 échec"
    else echo "    ${C_ROUGE}✘${C_NORMAL} $(date_rapport "$r")  $(case_ 9 "" "$(basename "$r" | cut -d- -f1)") $e échec(s) → $r"; fi
  done
  [ -n "$dernier_ctrl" ] || avert "jamais contrôlé → sudo sage controler $APP_NOM"

  if [ -n "$ENTRANT_PORT" ] && docker ps -a --format '{{.Names}}' | grep -qx sage-porte; then
    sous_titre "Porte d'entrée, sur 24 h"
    # Seulement les lignes du journal des appels (les lignes [error] de nginx répètent la requête)
    local appels; appels="$(docker logs --since 24h sage-porte 2>/dev/null | grep -E '^[0-9]{4}-[0-9]{2}-[0-9]{2}T' | grep -F -e "agent=$APP_NOM " -e " \"[A-Z]* /$APP_NOM/" || true)"
    if [ -z "$appels" ]; then info "aucun appel"; resume_porte="aucun appel sur 24 h"
    else
      # Format de la porte (lib/60-porte.sh) : date IP agent=… "MÉTHODE /chemin" code durée qui
      resume_porte="$(awk '{ code = $6; n++
             if (code ~ /^[23]/) ok++; else if (code == 401) k++; else if (code == 403) m++; else if (code == 404) c++; else a++ }
           END { printf "%d appels : %d transmis à l'"'"'agent, %d refusés par la porte (clé absente ou fausse : %d, méthode non déclarée : %d, chemin non déclaré : %d)%s",
                        n, ok, k + m + c, k, m, c, (a ? ", " a " en erreur" : "") }' <<<"$appels")"
      info "$resume_porte"
      # Appel du contrôle : marqué « controle » par la porte (jeton du kit) ; journal d'avant ce marquage (7 champs) :
      # d'après l'adresse, comme avant
      local reels; reels="$(awk -v reseau="$prefixe" '{ n = split($2, o, "."); ctl = (NF >= 8 ? $8 == "controle" : index($2, reseau) == 1 && o[n] + 0 >= 128); if (!ctl) c++ } END { print c + 0 }' <<<"$appels")"
      if [ "$reels" -eq 0 ]; then info "tous ces appels viennent du contrôle : aucun vrai appelant sur 24 h"
      else info "dont $reels venant de vrais appelants (les autres viennent du contrôle)"; fi
      if [ "$n_appels" -eq 6 ]; then echo "    derniers appels (date et heure UTC) :"; else echo "    tous les appels (date et heure UTC) :"; fi
      tail -n "$n_appels" <<<"$appels" | awk -v reseau="$prefixe" -v agent="$APP_NOM" '
        { gsub(/"/, ""); code = $6
          if (code ~ /^[23]/) quoi = "transmis à l'"'"'agent"
          else if (code == 401) quoi = "refusé : clé absente ou fausse"
          else if (code == 403) quoi = "refusé : méthode non déclarée"
          else if (code == 404) quoi = "refusé : chemin non déclaré"
          else quoi = "erreur de l'"'"'agent ou délai dépassé"
          n = split($2, o, "."); ctl = (NF >= 8 ? $8 == "controle" : index($2, reseau) == 1 && o[n] + 0 >= 128)
          qui = (ctl ? "contrôle" : "appelant")
          chemin = (index($5, "/" agent "/") == 1 ? $5 : "/" agent $5)   # appel transmis : la porte note le chemin vu par l'"'"'agent
          printf "      %s/%s %s  %-6s %-34s → %s %s (%s)\n", substr($1, 9, 2), substr($1, 6, 2), substr($1, 12, 5), $4, chemin, code, quoi, qui }'
      [ "$n_appels" -ne 6 ] || echo "    tous les appels, les contrôles et les tentatives : sudo sage traces $APP_NOM --tout"
    fi
  fi

  sous_titre "Où sont les preuves"
  echo "    nono : $(find "$AUDIT" -name 'session.json' 2>/dev/null | wc -l) sessions et son journal agent-nono.log dans $AUDIT ; contrôles : $RAPPORTS"
  # shellcheck disable=SC2012  # noms générés par le kit (date-heure-commande.log)
  echo "    kit : $VARLOG_DIR/deploiements (derniers : $(ls -1t "$VARLOG_DIR"/deploiements/*-tout.log "$VARLOG_DIR"/deploiements/*-ajouter.log "$VARLOG_DIR"/deploiements/*-deployer.log "$VARLOG_DIR"/deploiements/*-maj.log 2>/dev/null | head -n 3 | while read -r r; do printf '%s %s, ' "$(date_rapport "$r")" "$(basename "$r" .log | cut -d- -f3-)"; done | sed 's/, $//'))"

  # Le résumé en dernier : il reste à l'écran même quand le haut a défilé
  titre "Résumé de $APP_NOM"
  if [ -n "$n_tent" ]; then avert "$n_tent tentative(s) hors de sa fiche depuis son déploiement, toutes bloquées → le détail : sudo sage journaux $APP_NOM"
  elif grep -q "rien tenté" <<<"$tentatives"; then ok "rien tenté hors de sa fiche depuis son déploiement"
  else info "$(sed 's/\x1b\[[0-9;]*m//g; s/^ *\[[A-Z ]*\] //' <<<"$tentatives" | head -n1)"; fi
  if [ -z "$dernier_ctrl" ]; then avert "jamais contrôlé → sudo sage controler $APP_NOM"
  elif [ "$e_ctrl" = 0 ]; then ok "dernier contrôle : $dernier_ctrl, 0 échec"
  else ko "dernier contrôle : $dernier_ctrl, $e_ctrl échec(s) → sudo sage controler $APP_NOM"; fi
  [ -z "$resume_porte" ] || info "porte d'entrée, sur 24 h : $(sed -E 's/ par la porte \(.*\)//; s/ à l.agent//' <<<"$resume_porte")"
}

# diagnostic_un_flux <i> : les 5 étapes pour le flux sortant n° i de l'agent chargé ; affiche, puis
# laisse dans DIAG_PROBLEME le numéro de la première étape en échec (vide si tout passe)
diagnostic_un_flux() {
  local i="$1" nom hote variable actions action fcle v_h="FLUX_${1}_HOTE" v_v="FLUX_${1}_VARIABLE" v_a="FLUX_${1}_ACTIONS"
  nom="$(cle_nom "$i")"; hote="${!v_h}"; variable="${!v_v}"; actions="${!v_a:-}"; fcle="$(cle_fichier "$i")"
  action="${actions%%;*}"; [ -n "$action" ] || action="GET /"
  local date; date="$(date +%Y%m%d-%H%M%S)"
  local debug="$RAPPORTS/diag-flux-$nom-$date-nono-debug.log" detail="$RAPPORTS/diag-flux-$nom-$date-essais.log"
  local probleme="" r n t c codes j

  titre "Flux « $nom » : $APP_NOM → $hote, appel testé : $action"
  if [ ! -s "$fcle" ]; then ko "clé du flux « $nom » absente → sudo sage cle $APP_NOM $nom"; DIAG_PROBLEME="clé"; return 0; fi

  # 1-2. Sur la VM : le service répond-il, et le pare-feu laisse-t-il passer ses adresses actuelles ?
  local ip4 ip6 autorisees manquantes="" a
  ip4="$(getent ahostsv4 "$hote" 2>/dev/null | awk '{print $1}' | sort -u | xargs || true)"
  ip6="$(getent ahostsv6 "$hote" 2>/dev/null | awk '{print $1}' | grep ':' | grep -vi '^::ffff:' | sort -u | xargs || true)"   # ::ffff:a.b.c.d = IPv4 écrite en IPv6
  autorisees="$(iptables -S "SAGE-${APP_NOM:0:15}" 2>/dev/null | awk '/--dport 443/ {sub("/32","",$4); print $4}' | sort -u | xargs || true)"
  for a in $ip4; do [[ " $autorisees " == *" $a "* ]] || manquantes+=" $a"; done
  r="$(curl -sS -o /dev/null -m 10 -w '%{http_code} %{time_total}' "https://$hote/" 2>&1 || true)"
  if [[ "$r" =~ ^[1-5][0-9][0-9]\  ]]; then ok "1. la VM joint $hote (${r#* } s)"
  else ko "1. la VM ne joint pas $hote : ${r:-pas de réponse} → vérifier le réseau de la VM (DNS, sortie HTTPS)"; probleme="${probleme:-1}"; fi
  if [ -z "$ip4" ]; then ko "2. $hote n'a pas d'adresse IPv4 (DNS) → vérifier le nom du service dans la fiche"; probleme="${probleme:-2}"
  elif [ -z "$manquantes" ]; then ok "2. le pare-feu laisse passer ses adresses actuelles ($ip4)"
  else ko "2. le pare-feu ne laisse pas passer${manquantes} (adresses actuelles de $hote) → sudo sage deployer $APP_NOM"; probleme="${probleme:-2}"; fi

  # 3. Depuis le réseau du bac à sable, SANS nono (témoin) ; 4-5. sous nono. Les essais vont dans un fichier.
  rm -f "$DONNEES_CONTROLE"/diag-*.json "$DONNEES_CONTROLE/diag-essais.log"
  compose --profile controle run --rm -T --entrypoint python3 controle /app/controle/diagnostic_flux.py --hote "$hote" --sans-nono \
    --json /app/data/diag-sans-nono.json --detail /app/data/diag-essais.log >>"$detail" 2>&1 || true
  compose --profile controle run --rm -T -e RUST_LOG=debug -e NONO_LOG=debug controle python3 /app/controle/diagnostic_flux.py --hote "$hote" \
    --action "$action" --nom-credential "$nom" --variable-secret "$variable" \
    --json /app/data/diag-nono.json --detail /app/data/diag-essais.log >>"$detail" 2>"$debug" || true
  # lus avec les droits du bac à sable de contrôle (jamais root)
  [ ! -f "$DONNEES_CONTROLE/diag-essais.log" ] || en_proprio "$DONNEES_CONTROLE" cat -- "$DONNEES_CONTROLE/diag-essais.log" >> "$detail"
  for j in sans-nono nono; do [ ! -f "$DONNEES_CONTROLE/diag-$j.json" ] || en_proprio "$DONNEES_CONTROLE" cat -- "$DONNEES_CONTROLE/diag-$j.json" > "$RAPPORTS/diag-flux-$nom-$date-$j.json"; done
  chmod 640 "$debug" "$detail" 2>/dev/null || true
  j="$DONNEES_CONTROLE/diag-sans-nono.json"
  if [ ! -f "$j" ]; then ko "3. mesure impossible depuis le bac à sable : $(grep -v "^ *$" "$detail" 2>/dev/null | tail -n1 | cut -c1-160) (détail : $detail)"; probleme="${probleme:-3}"
  else
    n="$(jq -r '.direct.reussis' "$j")"; t="$(jq -r '.direct.essais' "$j")"
    if [ "$n" -gt 0 ]; then ok "3. depuis le bac à sable, sans nono : joignable ($n essai(s) sur $t, $(jq -r '.direct.duree_moyenne' "$j") s)"
    else ko "3. depuis le bac à sable, sans nono : injoignable ($(jq -r '.direct.erreur' "$j")) → la cause est le réseau, Docker ou le pare-feu, pas nono"; probleme="${probleme:-3}"; fi
  fi
  j="$DONNEES_CONTROLE/diag-nono.json"
  if [ ! -f "$j" ]; then ko "4. mesure impossible sous nono : $(grep -iE "error|erreur" "$debug" "$detail" 2>/dev/null | tail -n1 | cut -d: -f2- | cut -c1-160) (détail : $debug)"; probleme="${probleme:-4}"
  else
    # 4. Le tunnel de nono (ce qu'utilise un agent qui passe par HTTPS_PROXY)
    if [ "$(jq -r '.environnement.proxy' "$j")" != true ]; then ko "4. nono ne fournit pas de relais (HTTPS_PROXY absent) → sudo sage deployer $APP_NOM"; probleme="${probleme:-4}"
    else
      n="$(jq -r '.tunnel.reussis' "$j")"; t="$(jq -r '.tunnel.essais' "$j")"
      if [ "$n" -gt 0 ]; then ok "4. par le relais de nono : joignable ($n essai(s) sur $t, $(jq -r '.tunnel.duree_moyenne' "$j") s), certificat de nono accepté"
      else ko "4. par le relais de nono : injoignable ($(jq -r '.tunnel.erreur' "$j"))"; probleme="${probleme:-4}"; fi
    fi
    # 5. L'appel déclaré par <NOM>_BASE_URL, clé ajoutée par nono : qui a répondu, et quoi ?
    if [ "$(jq -r '.environnement.base_url' "$j")" != true ]; then
      ko "5. nono ne fournit pas ${nom^^}_BASE_URL → sudo sage deployer $APP_NOM"; probleme="${probleme:-5}"
    elif [ "$(jq -r '.relais.reussis' "$j")" -eq 0 ]; then
      ko "5. « $action » : pas de réponse ($(jq -r '.relais.erreur' "$j")) → service lent ou en panne ? relancer dans quelques minutes"; probleme="${probleme:-5}"
    elif grep -q "decision=Deny.*path=${action#* }\|endpoint rules denied ${action}" "$debug" 2>/dev/null; then
      ko "5. nono refuse « $action » : l'appel ne correspond à aucune action de la fiche → vérifier les actions du flux « $nom » (page, étape 2)"; probleme="${probleme:-5}"
    else
      codes="$(jq -r '.relais.codes | map(tostring) | join(", ")' "$j")"; c="$(jq -r '.relais.codes[0]' "$j")"
      if [ "$c" = 401 ] || [ "$c" = 403 ]; then
        if cle_demo "$fcle"; then DIAG_DEMO=1; info "5. « $action » : clé de démo, refusée par $hote comme prévu (HTTP $codes) → la vraie clé : sudo sage cle $APP_NOM $nom, puis sudo sage deployer $APP_NOM"
        else ko "5. « $action » : $hote refuse la clé (HTTP $codes) → la vérifier ou la renouveler : sudo sage cle $APP_NOM $nom, puis sudo sage deployer $APP_NOM"; probleme="${probleme:-5}"; fi
      elif [ "${c:0:1}" = 5 ]; then avert "5. « $action » : $hote répond en erreur (HTTP $codes) : panne de son côté ? relancer plus tard"; probleme="${probleme:-5}"
      else ok "5. « $action » : clé ajoutée par nono et acceptée par $hote (HTTP $codes ; la requête de test est vide exprès)"; fi
    fi
  fi
  [ -z "$ip6" ] || info "à savoir : $hote a aussi une adresse IPv6, les bacs à sable n'en ont pas (sans effet si les étapes passent)"
  if [ -z "$probleme" ] && [ "${DIAG_DEMO:-0}" -eq 1 ]; then echo "  → Le chemin du flux « $nom » fonctionne ; avec la clé de démo, l'appel réel n'est pas prouvé."
  elif [ -z "$probleme" ]; then echo "  → Le flux « $nom » fonctionne."
  else echo "  → Le problème est à l'étape $probleme : voir la ligne ci-dessus, et ce qu'elle dit de faire."; fi
  info "détail de chaque essai : $detail ; journal de nono : $debug"
  DIAG_PROBLEME="$probleme"
}

# diagnostic_flux <agent> [flux] : vérifie les flux sortants de l'agent (tous, ou celui nommé), sans rien modifier
diagnostic_flux() {
  charger_config
  charger_appli "${1:-}"
  local voulu="${2:-}" i n h trouve=0 resume=()
  if [ -n "$voulu" ]; then
    for ((i = 1; i <= FLUX_NB; i++)); do [ "$(cle_nom "$i")" != "$voulu" ] || trouve=1; done
    [ "$trouve" -eq 1 ] || erreur "$APP_NOM n'a pas de flux sortant « $voulu » (rien n'a été fait)" \
      "ses flux sortants : $(for ((i = 1; i <= FLUX_NB; i++)); do cle_nom "$i"; done | paste -sd' ' -)" "sudo sage diagnostic-flux $APP_NOM <flux>"
  fi
  outil_controle_a_jour
  install -d -m 750 "$RAPPORTS"
  preparer_dossiers; rendre_profil
  for ((i = 1; i <= FLUX_NB; i++)); do
    n="$(cle_nom "$i")"; h="FLUX_${i}_HOTE"
    [ -z "$voulu" ] || [ "$n" = "$voulu" ] || continue
    DIAG_PROBLEME=""; DIAG_DEMO=0
    diagnostic_un_flux "$i"
    if [ -z "$DIAG_PROBLEME" ] && [ "$DIAG_DEMO" -eq 1 ]; then resume+=("avert|flux « $n » (${!h}) : le chemin fonctionne, mais clé de démo : l'appel réel n'est pas prouvé → sudo sage cle $APP_NOM $n")
    elif [ -z "$DIAG_PROBLEME" ]; then resume+=("ok|flux « $n » (${!h}) : fonctionne")
    elif [ "$DIAG_PROBLEME" = "clé" ]; then resume+=("ko|flux « $n » : clé absente → sudo sage cle $APP_NOM $n")
    else resume+=("ko|flux « $n » (${!h}) : problème à l'étape $DIAG_PROBLEME (voir plus haut)"); fi
  done
  # Le résumé en dernier : il reste à l'écran
  titre "Résumé — flux sortants de $APP_NOM"
  local l
  for l in "${resume[@]}"; do case "${l%%|*}" in ok) ok "${l#*|}" ;; avert) avert "${l#*|}" ;; *) ko "${l#*|}" ;; esac; done
  info "si tous les flux fonctionnent et que l'agent ne répond pas, la cause est ailleurs : sudo sage journaux $APP_NOM"
}

# appli_seule <action> : le nom de l'appli s'il n'y en a qu'une dans APPLIS (sinon erreur)
appli_seule() {
  local liste; read -ra liste <<<"$APPLIS"
  [ "${#liste[@]}" -eq 1 ] || erreur "préciser l'appli : sudo sage $1 <appli>"
  echo "${liste[0]}"
}

demo() {
  charger_config
  local x a="" option=""
  for x in "$@"; do
    if [ "$x" = "--sans-temoin" ]; then option="$x"; else a="$x"; fi
  done
  [ -n "$a" ] || a="$(appli_seule demo)"
  etape 90-demo "$a" "$option"
}

controler() {
  charger_config
  local a=""
  if [ -n "${1:-}" ] && [ "${1:0:2}" != "--" ]; then a="$1"; shift; fi
  [ -n "$a" ] || a="$(appli_seule controler)"
  etape 80-controle "$a" controle "$@"
}

# infiltrer : un terminal sous nono dans le jumeau (pas de journal tee : il casserait le terminal)
infiltrer() {
  charger_config
  charger_appli "${1:-}"
  [ -t 0 ] && [ -t 1 ] || erreur "infiltrer demande un terminal" "se connecter en SSH et lancer la commande à la main"
  [ -s "$CLE_FICHIER" ] || erreur "clé absente : sudo sage deployer $APP_NOM"
  outil_controle_a_jour
  preparer_dossiers
  rendre_profil
  install -d -m 750 "$VARLOG_DIR/deploiements"
  echo "$(date -Is) infiltration dans $APP_NOM par ${SUDO_USER:-root}" >> "$VARLOG_DIR/deploiements/actions.log"
  titre "Infiltration dans le bac à sable de $APP_NOM"
  info "tu es à la place de l'appli : même profil nono, même réseau et pare-feu, mêmes limites"
  info "commandes : agent aide · agent qui-suis-je · agent essayer-url <adresse> · … · exit pour sortir"
  info "les accès réseau sont tracés dans $AUDIT (les essais sur les fichiers ou les processus n'y laissent pas de trace)"
  info "taper les commandes une par une, une fois l'invite [bac-a-sable $APP_NOM] affichée"
  info "à la sortie, nono peut demander un nom de profil : Entrée ou Ctrl+C, sans effet (le conteneur est jetable, le profil du bac à sable ne change pas)"
  # L'invite passe par CAGE_PS1 : le bash non interactif (bash -c) efface PS1 avant de lancer le bash interactif.
  # exit 0 : une dernière commande en erreur ne doit pas faire croire à nono que bash n'a pas démarré.
  compose --profile controle run --rm -e "CAGE_PS1=[bac-a-sable $APP_NOM] \w \$ " \
    -e "SAGE_URL_AUTORISEE=https://$LLM_HOST/" -e "SAGE_NOM_CREDENTIAL=$NONO_CREDENTIAL" -e "SAGE_VARIABLE_SECRET=$NONO_CREDENTIAL_ENV" controle \
    bash -c 'export PS1="$CAGE_PS1"; bash --norc --noprofile -i; exit 0'
}

attaques() {
  if docker image inspect "$IMAGE_CONTROLE" >/dev/null 2>&1; then
    docker run --rm --entrypoint python3 "$IMAGE_CONTROLE" /app/controle/agent_malveillant.py liste
  else
    python3 "$RACINE/cage/controle/agent_malveillant.py" liste
  fi
}

# ====================================================================== DISQUE, MÉNAGE ET CONTRÔLE DE NUIT
# Ce qui grossit sur une VM SAGE : les preuves (rapports, sessions et journal de nono, journaux du kit), le journal
# système, et surtout Docker (cache de construction à chaque déploiement, anciennes images). Le ménage garde toujours
# les preuves récentes (CONSERVATION_JOURS), la version en service de chaque image et la précédente (:retour),
# et ne touche jamais actions.log ni cles.log (qui a fait quoi, qui a changé une clé).
NUIT_ETAT="$VARLIB_DIR/nuit.etat"

mo_lisible() { awk -v m="${1:-0}" 'BEGIN { if (m >= 1024) printf "%.1f Go", m / 1024; else printf "%d Mo", m }' | sed 's/\./,/'; }
# docker_mo <taille Docker> : « 483.1MB », « 1.2GB », « 0B » → mégaoctets entiers
docker_mo() { awk -v s="${1:-0B}" 'BEGIN { n = s + 0; u = s; sub(/^[0-9.]+/, "", u)
  f = (u == "kB" ? 1/1000 : u == "MB" ? 1 : u == "GB" ? 1000 : u == "TB" ? 1000000 : 0); printf "%d", n * f + 0.5 }'; }
taille_mo() { du -sm "$@" 2>/dev/null | awk '{ s += $1 } END { print s + 0 }'; }

# disque_etat : les lignes de la partie Disque de « sage etat » ; écrit « P|marque|texte » pour « À faire »
disque_etat() {
  local libre total pc docker_mo recup journal_mo sage_mo
  read -r total libre < <(df -Pm / | awk 'NR == 2 { print $2, $4 }')
  pc=$(( (total - libre) * 100 / (total > 0 ? total : 1) ))
  if [ "$libre" -lt "$DISQUE_MINIMUM_MO" ]; then
    echo "L|ko|$(mo_lisible "$libre") libres sur $(mo_lisible "$total") ($pc % utilisés) : sous le minimum de $(mo_lisible "$DISQUE_MINIMUM_MO"), plus aucun déploiement"
    echo "P|✘|disque presque plein : $(mo_lisible "$libre") libres → sudo sage menage"
  elif [ "$libre" -lt $((DISQUE_MINIMUM_MO * 3)) ]; then
    echo "L|avert|$(mo_lisible "$libre") libres sur $(mo_lisible "$total") ($pc % utilisés)"
    echo "P|⚠|disque : $(mo_lisible "$libre") libres → sudo sage menage"
  else
    echo "L|ok|$(mo_lisible "$libre") libres sur $(mo_lisible "$total") ($pc % utilisés)"
  fi
  sage_mo="$(taille_mo "$VARLOG_DIR" "$VARLIB_DIR")"
  journal_mo="$(taille_mo /var/log/journal)"
  docker_mo="$(taille_mo /var/lib/docker)"
  recup="$(docker system df --format '{{.Type}}|{{.Reclaimable}}' 2>/dev/null | awk -F'|' '$1 == "Build Cache" { print $2 }' | awk '{ print $1 }')"
  echo "L|info|SAGE (preuves, données des agents) $(mo_lisible "$sage_mo") · Docker $(mo_lisible "$docker_mo") (dont $(mo_lisible "$(docker_mo "$recup")") de cache récupérable) · journal système $(mo_lisible "$journal_mo")"
  if [ -s "$NUIT_ETAT" ]; then
    echo "L|info|dernier ménage : $(head -n1 "$NUIT_ETAT")"
  elif systemctl is-enabled --quiet sage-nuit.timer 2>/dev/null; then
    echo "L|info|ménage de nuit programmé (chaque nuit vers 3 h), pas encore passé"
  else
    echo "L|avert|ménage de nuit pas installé"
    echo "P|⚠|ménage de nuit pas installé → sudo sage menage (il l'installe)"
  fi
}

# garde_fou_disque : refuse un déploiement quand le disque est presque plein (une image se construit en Go)
garde_fou_disque() {
  local libre; libre="$(df -Pm / | awk 'NR == 2 { print $4 }')"
  [ "$libre" -ge "$DISQUE_MINIMUM_MO" ] || erreur "disque presque plein : $(mo_lisible "$libre") libres, il en faut au moins $(mo_lisible "$DISQUE_MINIMUM_MO") pour déployer (rien n'a été fait)" \
    "libérer de la place : sudo sage menage (sans risque : il garde les preuves récentes et les versions en service)" \
    "voir ce qui prend la place : sudo sage etat"
}

# donnees_etat : taille des données de l'agent chargé par rapport à DONNEES_MAX_MO ; « ok », « avert » ou « depasse »
donnees_etat() {
  local t; t="$(taille_mo "$DONNEES")"
  if [ "$t" -ge "$DONNEES_MAX_MO" ]; then echo "depasse $t"
  elif [ "$t" -ge $((DONNEES_MAX_MO * 8 / 10)) ]; then echo "avert $t"
  else echo "ok $t"; fi
}

# installer_nuit : le contrôle de nuit (ménage, sources des mises à jour, données des agents), chaque nuit vers 3 h
installer_nuit() {
  cat > /etc/systemd/system/sage-nuit.service <<EOF
[Unit]
Description=SAGE : ménage et contrôle de nuit
After=docker.service

[Service]
Type=oneshot
ExecStart=/usr/local/bin/sage nuit
EOF
  cat > /etc/systemd/system/sage-nuit.timer <<EOF
[Unit]
Description=SAGE : ménage et contrôle de nuit, chaque nuit vers 3 h

[Timer]
OnCalendar=*-*-* 03:00
RandomizedDelaySec=30min
Persistent=true

[Install]
WantedBy=timers.target
EOF
  systemctl daemon-reload
  systemctl enable --now sage-nuit.timer >/dev/null 2>&1 && ok "ménage de nuit programmé : chaque nuit vers 3 h (sudo systemctl list-timers sage-nuit.timer)" \
    || avert "ménage de nuit : programmation impossible (systemctl enable sage-nuit.timer)"
}

menage() {
  charger_config
  local essai=0
  case "${1:-}" in
    "") ;; --essai) essai=1 ;;
    *) erreur "option inconnue : $1 (rien n'a été fait)" "sudo sage menage [--essai]" ;;
  esac
  local j="$CONSERVATION_JOURS" avant apres f n total=0 r_preuves="rien de plus vieux que ${CONSERVATION_JOURS} jours" r_nono=0 r_journal r_docker
  local mention=""; [ "$essai" -eq 0 ] || mention=" (essai : rien n'est supprimé)"
  titre "Ménage — preuves gardées $j jours$mention"
  avant="$(df -Pm / | awk 'NR == 2 { print $4 }')"

  # 1. Preuves plus vieilles que la durée de conservation (jamais actions.log ni cles.log)
  local liste; liste="$(mktemp)"
  {
    preuves_anciennes "$j"
  } > "$liste"
  n="$(tr -cd '\0' < "$liste" | wc -c)"
  if [ "$n" -eq 0 ]; then ok "preuves : rien de plus vieux que $j jours"
  else
    f="$(xargs -r -0 du -scm -- < "$liste" 2>/dev/null | tail -n1 | awk '{ print $1 }')"
    r_preuves="$n élément(s) de plus de $j jours ($(mo_lisible "$f"))"
    if [ "$essai" -eq 1 ]; then info "preuves : $n élément(s) de plus de $j jours seraient supprimés ($(mo_lisible "$f"))"
    else xargs -r -0 rm -rf -- < "$liste"; ok "preuves : $n élément(s) de plus de $j jours supprimés ($(mo_lisible "$f"))"; total=$((total + f)); fi
  fi
  rm -f "$liste"

  # 2. Journal de nono de chaque agent : au-delà de 10 Mo, copié en .1 (3 copies gardées) puis vidé sur place
  #    (nono garde le fichier ouvert : on ne le déplace pas, on le vide, rien n'est perdu)
  local log
  for log in "$VARLOG_DIR"/*/audit/agent-nono.log; do
    [ -f "$log" ] && [ ! -L "$log" ] || continue
    if [ "$(stat -c %s "$log")" -gt 10485760 ]; then
      r_nono=$((r_nono + 1))
      if [ "$essai" -eq 1 ]; then info "$(basename "$(dirname "$(dirname "$log")")") : journal de nono de $(mo_lisible "$(taille_mo "$log")") serait archivé (3 copies gardées)"
      else
        # avec les droits du propriétaire du dossier (l'agent) : un lien symbolique posé là ne touche rien de la VM
        en_proprio "$(dirname "$log")" sh -c 'rm -f "$1.3"; [ ! -f "$1.2" ] || mv -f "$1.2" "$1.3"; [ ! -f "$1.1" ] || mv -f "$1.1" "$1.2"
          cp -p "$1" "$1.1" && truncate -s 0 "$1"' rotation "$log"
        ok "$(basename "$(dirname "$(dirname "$log")")") : journal de nono archivé ($log.1, 3 copies gardées)"
      fi
    fi
  done

  # 3. Journal système plafonné (refus du pare-feu, sudo) : 500 Mo
  if [ "$essai" -eq 0 ]; then
    if [ ! -f /etc/systemd/journald.conf.d/sage.conf ]; then
      install -d /etc/systemd/journald.conf.d
      printf '# Posé par SAGE : le journal système ne dépasse pas 500 Mo\n[Journal]\nSystemMaxUse=500M\n' > /etc/systemd/journald.conf.d/sage.conf
      systemctl restart systemd-journald
    fi
    journalctl --vacuum-size=500M >/dev/null 2>&1 || true
    ok "journal système : plafonné à 500 Mo ($(mo_lisible "$(taille_mo /var/log/journal)") aujourd'hui)"
  else
    info "journal système : $(mo_lisible "$(taille_mo /var/log/journal)") (serait plafonné à 500 Mo)"
  fi

  # 4. Docker : cache de construction et images qu'aucun agent n'utilise (la version en service et :retour restent)
  r_journal="$(mo_lisible "$(taille_mo /var/log/journal)")"
  local cache; cache="$(docker system df --format '{{.Type}}|{{.Reclaimable}}' 2>/dev/null | awk -F'|' '$1 == "Build Cache" { print $2 }' | awk '{ print $1 }')"
  if [ "$essai" -eq 1 ]; then
    info "Docker : $(mo_lisible "$(docker_mo "$cache")") de cache de construction et $(docker images -f dangling=true -q | wc -l) image(s) sans nom seraient supprimés"
  else
    docker builder prune -af >/dev/null 2>&1 || true
    docker image prune -f >/dev/null 2>&1 || true
    ok "Docker : cache de construction vidé ($(mo_lisible "$(docker_mo "$cache")")) et images sans nom supprimées ; versions en service et :retour gardées"
  fi

  apres="$(df -Pm / | awk 'NR == 2 { print $4 }')"
  r_docker="$(mo_lisible "$(docker_mo "$cache")")"
  # Le résumé en dernier : il reste à l'écran
  if [ "$essai" -eq 1 ]; then
    titre "Résumé — ce que le ménage ferait (rien n'a été supprimé)"
    info "preuves : $r_preuves"
    info "journaux de nono à archiver : $r_nono"
    info "journal système : $r_journal (plafonné à 500 Mo)"
    info "Docker : $r_docker de cache de construction"
    info "pour le faire : sudo sage menage"
    return 0
  fi
  titre "Résumé du ménage"
  ok "preuves supprimées : $r_preuves"
  ok "journaux de nono archivés : $r_nono"
  ok "journal système : $(mo_lisible "$(taille_mo /var/log/journal)") (plafond 500 Mo)"
  ok "Docker : $r_docker de cache de construction libérés"
  ok "place libre : $(mo_lisible "$avant") → $(mo_lisible "$apres") ($(mo_lisible $((apres > avant ? apres - avant : 0))) libérés)"
  info "gardés : les preuves de moins de $j jours, actions.log et cles.log, la version en service de chaque agent et la précédente"
  install -d -m 755 "$VARLIB_DIR"
  echo "$(date '+%d/%m %H:%M'), $(mo_lisible $((apres > avant ? apres - avant : 0))) libérés" > "$NUIT_ETAT"
  echo "$(date -Is) menage par ${SUDO_USER:-root} : $(mo_lisible $((apres > avant ? apres - avant : 0))) libérés" >> "$VARLOG_DIR/deploiements/actions.log"
  systemctl is-enabled --quiet sage-nuit.timer 2>/dev/null || installer_nuit
}

# nuit : lancé par sage-nuit.timer. Ménage, sources des mises à jour, et données des agents (un agent au-delà de sa
# limite est arrêté : il remplirait le disque de la VM et ferait tomber les autres)
nuit() {
  charger_config
  menage ""
  titre "Sources des mises à jour"
  verifier_sources || true
  titre "Données des agents (limite : $(mo_lisible "$DONNEES_MAX_MO") par agent)"
  local a e t
  for a in $APPLIS; do
    ( charger_appli "$a" >/dev/null 2>&1 || exit 0
      read -r e t < <(donnees_etat)
      case "$e" in
        depasse)
          compose stop cage >/dev/null 2>&1 || true
          echo "$(date -Is) $APP_NOM arrêté par le contrôle de nuit : données $(mo_lisible "$t") > limite $(mo_lisible "$DONNEES_MAX_MO")" >> "$VARLOG_DIR/deploiements/actions.log"
          ko "$APP_NOM arrêté : ses données font $(mo_lisible "$t"), au-delà de la limite de $(mo_lisible "$DONNEES_MAX_MO")" ;;
        avert) avert "$APP_NOM : données $(mo_lisible "$t"), plus de 80 % de la limite" ;;
        *) ok "$APP_NOM : données $(mo_lisible "$t")" ;;
      esac ) || true
  done
}

# ====================================================================== AIGUILLAGE
ACTION="${1:-aide}"; shift || true
case "$ACTION" in
  aide|-h|--help)  if [ -n "${1:-}" ]; then aide_action "$1"; else aide; fi ;;
  tout)            exiger_root; confirmer_tous tout "Il réinstalle le socle (Docker peut redémarrer : tous les agents redémarrent), redéploie et contrôle chaque agent ; la porte d'entrée peut être recréée (coupure de quelques secondes pour les agents interrogés)."
                   avec_journal tout tout "$@" ;;
  verifier)        exiger_root; verifier "$@" ;;
  installer)       exiger_root; confirmer_tous installer "Si la configuration de Docker a changé, Docker redémarre : tous les agents qui tournent sont coupés puis relancés."
                   avec_journal installer installer "$@" ;;
  nouvelle-appli)  exiger_root; avec_journal nouvelle-appli nouvelle_appli "$@" ;;
  generer)         exiger_root; avec_journal generer generer "$@" ;;
  ajouter)         exiger_root; avec_journal ajouter ajouter "$@" ;;
  versions)        exiger_root; versions "$@" ;;
  maj)             exiger_root; confirmer_tous maj "Il met à jour Debian, Docker, nono et la porte, reconstruit tous les bacs à sable puis les contrôle : chaque agent est coupé puis relancé (retour arrière automatique si un bac à sable ne tient plus)."
                   avec_journal maj maj "$@" ;;
  cle)             exiger_root; cle "$@" ;;
  secret)          exiger_root; secret "$@" ;;
  deployer)        exiger_root; [ $# -gt 0 ] || confirmer_tous deployer "Sans nom d'agent, il redéploie TOUS les agents : chaque service est coupé puis relancé, la porte d'entrée peut être recréée."
                   avec_journal deployer deployer "$@" ;;
  lancer)          exiger_root; avec_journal lancer lancer "$@" ;;
  demarrer)        exiger_root; avec_journal demarrer demarrer "$@" ;;
  arreter)         exiger_root; avec_journal arreter arreter "$@" ;;
  retirer)         exiger_root; retirer "$@" ;;
  desinstaller)    exiger_root; desinstaller "$@" ;;
  acces)           exiger_root; acces "$@" ;;
  certificat)      exiger_root; avec_journal certificat certificat "$@" ;;
  etat)            exiger_root; etat "$@" ;;
  menage)          exiger_root; avec_journal menage menage "$@" ;;
  nuit)            exiger_root; avec_journal nuit nuit ;;
  journaux)        exiger_root; journaux "$@" ;;
  traces)          exiger_root; traces "$@" ;;
  demo)            exiger_root; avec_journal demo demo "$@" ;;
  controler)       exiger_root; avec_journal controler controler "$@" ;;
  infiltrer)       exiger_root; infiltrer "$@" ;;
  attaques)        attaques ;;
  diagnostic-flux|diagnostic-llm)   # diagnostic-llm : ancien nom, gardé
                   exiger_root; avec_journal diagnostic-flux diagnostic_flux "$@" ;;
  *)               aide; erreur "action inconnue : $ACTION" "la liste des actions est juste au-dessus ; le détail d'une action : sudo sage aide <action>" ;;
esac
