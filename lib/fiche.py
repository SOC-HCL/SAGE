#!/usr/bin/env python3
"""Fiche d'agent (YAML) → description de l'appli pour le kit (.env).

Usage :
  fiche.py verifier <fiche.yaml>                 vérifie la fiche, affiche les erreurs
  fiche.py env <fiche.yaml> <réseau> <fichier>   écrit le .env généré (réseau choisi par le kit)

Étape 1 (26/11) : une image, une commande, des ressources et UN flux vers le LLM (clé API cachée
par nono). Étape 2a (27/11) : les « actions » du flux (MÉTHODE /chemin) limitent les appels permis.
Étape 2b (01/12) : plusieurs flux HTTPS avec clé d'API (le 1er est le flux principal, en général le LLM),
chacun avec sa clé cachée, son relais <NOM>_BASE_URL et ses actions.
Point 2 (02/12) : un flux ENTRANT au plus (« entrant: <port> ») : l'agent écoute sur ce port et n'est joint que
par la porte d'entrée de HAS (une par VM), avec une clé d'accès, pour les actions déclarées. Agent permanent.
Tout le reste est refusé clairement plutôt que fait à moitié. Seule dépendance : python3-yaml (paquet Debian officiel).
"""
import re
import sys
from urllib.parse import urlsplit

try:
    import yaml
except ImportError:
    print("ERREUR : python3-yaml absent (sudo apt-get install -y python3-yaml)", file=sys.stderr)
    sys.exit(2)

CHAMPS_AGENT = {"agent", "version", "image", "commande", "permanent", "ressources", "flux", "lecture"}

# « lecture » : dossiers ou fichiers que l'agent doit pouvoir LIRE en plus de /app et des chemins système
# de nono (jamais en écriture). Refusés : la racine et tout ce qui ouvre sur un secret ou sur le système.
LECTURE_INTERDITE = ("/etc/shadow", "/etc/gshadow", "/etc/sudoers", "/etc/ssh", "/etc/has", "/etc/nono",
                     "/root", "/home", "/proc", "/sys", "/dev", "/run", "/var/run", "/var/lib/has",
                     "/var/lib/docker", "/var/log", "/audit", "/boot")
LECTURE_TROP_LARGE = ("/", "/etc", "/usr", "/var", "/opt", "/srv", "/tmp", "/app")


def verdict_lecture(chemin):
    """None si le chemin est acceptable (sur demande, validé par le SOC), sinon la raison du refus."""
    c = str(chemin).strip()
    if not re.fullmatch(r"/[A-Za-z0-9._+@/-]*", c) or "//" in c or "/../" in c + "/" or "/./" in c + "/":
        return f"« {c} » : un chemin absolu simple (lettres, chiffres, . _ - + @ /), sans .. ni //"
    c = c.rstrip("/") or "/"
    if c in LECTURE_TROP_LARGE:
        return f"« {c} » : trop large, déclarer le dossier précis (ex. /etc/python3.11)"
    for i in LECTURE_INTERDITE:
        if c == i or c.startswith(i + "/") or i.startswith(c + "/"):
            return f"« {c} » : interdit (ouvre sur {i}, secret ou système)"
    return None
CHAMPS_RESSOURCES = {"memoire", "cpu", "processus", "tmp"}
CHAMPS_FLUX = {"nom", "vers", "authentification", "variable", "actions", "entrant"}
METHODES = ("GET", "POST", "PUT", "PATCH", "DELETE")
UID_CAGE = "10001"   # identique pour toutes les cages (voir le Guide)
FLUX_MAX = 8         # au-delà, découper l'agent : une fiche lisible reste le but


class FicheInvalide(Exception):
    pass


def lire(chemin):
    try:
        with open(chemin, encoding="utf-8") as f:
            data = yaml.safe_load(f)
    except FileNotFoundError:
        raise FicheInvalide(f"fiche introuvable : {chemin}")
    except yaml.YAMLError as e:
        raise FicheInvalide(f"fiche illisible (syntaxe YAML) : {e}")
    if not isinstance(data, dict):
        raise FicheInvalide("la fiche doit commencer par « agent: … »")
    return data


def verifier(data):
    """Renvoie la liste des erreurs (vide si la fiche est conforme)."""
    err = []

    def texte(cle, d=data, ou=""):
        v = d.get(cle)
        if v is None or str(v).strip() == "":
            err.append(f"{ou}« {cle} » manquant")
            return None
        return str(v).strip()

    for c in sorted(set(data) - CHAMPS_AGENT):
        err.append(f"champ inconnu « {c} » (champs possibles : {', '.join(sorted(CHAMPS_AGENT))})")

    nom = texte("agent")
    if nom and not re.fullmatch(r"[a-z0-9][a-z0-9-]{0,30}", nom):
        err.append(f"agent « {nom} » : minuscules, chiffres et tirets seulement (31 caractères au plus)")
    version = texte("version")
    if version and not re.fullmatch(r"[A-Za-z0-9._-]+", version):
        err.append(f"version « {version} » : lettres, chiffres, point, tiret seulement")
    image = texte("image")
    if image and not re.fullmatch(r"[a-z0-9][a-z0-9._/:@-]*", image):
        err.append(f"image « {image} » : nom d'image Docker invalide")
    commande = texte("commande")
    if commande and re.search(r"[()$`\"'\\]", commande):
        err.append("commande : pas de parenthèses, guillemets, $, ` ni \\ (refusés par docker compose)")

    perm = str(data.get("permanent", "non")).strip().lower()
    if perm not in ("oui", "non"):
        err.append("permanent : « oui » ou « non »")

    r = data.get("ressources")
    if not isinstance(r, dict):
        err.append("« ressources » manquant (memoire, cpu, processus, tmp)")
    else:
        for c in sorted(set(r) - CHAMPS_RESSOURCES):
            err.append(f"ressources : champ inconnu « {c} »")
        for c, motif, ex in (("memoire", r"[0-9]+[mg]", "2g"), ("cpu", r"[0-9]+(\.[0-9]+)?", "2"),
                             ("processus", r"[0-9]+", "256"), ("tmp", r"[0-9]+[mg]", "256m")):
            v = r.get(c)
            if v is None or not re.fullmatch(motif, str(v).strip()):
                err.append(f"ressources.{c} : valeur attendue comme « {ex} » (vaut « {v} »)")

    lect = data.get("lecture")
    if lect is not None:
        if not isinstance(lect, list):
            err.append("lecture : une liste de chemins (« - /etc/python3.11 »)")
        else:
            for c in lect:
                raison = verdict_lecture(c)
                if raison:
                    err.append(f"lecture : {raison}")

    flux = data.get("flux")
    if not isinstance(flux, list) or not flux:
        err.append("« flux » : au moins un flux (le LLM)")
        flux = []
    entrants = [f for f in flux if isinstance(f, dict) and "entrant" in f]
    sortants = [f for f in flux if not (isinstance(f, dict) and "entrant" in f)]
    if flux and not sortants:
        err.append("« flux » : au moins un flux sortant HTTPS avec clé d'API (le LLM)")
    if len(sortants) > FLUX_MAX:
        err.append(f"{len(sortants)} flux sortants déclarés : {FLUX_MAX} au plus par agent")
    if len(entrants) > 1:
        err.append(f"{len(entrants)} flux entrants déclarés : un seul par agent")
    if entrants and perm != "oui":
        err.append("flux entrant : un agent interrogé doit tourner en continu (« permanent: oui »)")
    vus = {"nom": {}, "vers": {}, "variable": {}}
    for i, f in enumerate(flux, 1):
        if not isinstance(f, dict):
            err.append(f"flux {i} : chaque flux est un bloc « - nom: … »")
            continue
        ou = f"flux {i} ({f.get('nom') or '?'}) : " if len(flux) > 1 else "flux : "
        for c in sorted(set(f) - CHAMPS_FLUX):
            err.append(f"{ou}champ inconnu « {c} »")
        if "entrant" in f:
            err.extend(verifier_entrant(f, ou, vus, i))
            continue
        if "actions" in f:
            acts = f["actions"]
            if not isinstance(acts, list) or not acts:
                err.append(f"{ou}« actions » : une liste d'au moins une action (ex. - POST /v1/chat/completions)")
            else:
                for a in acts:
                    m = re.fullmatch(r"(GET|POST|PUT|PATCH|DELETE)\s+(/[A-Za-z0-9._~*/-]*)", str(a).strip())
                    if not m:
                        err.append(f"{ou}action « {a} » : MÉTHODE /chemin attendu ({', '.join(METHODES)} ; "
                                   "chemin sans ? ni espace ; * = un segment, ** = plusieurs)")
                    elif m.group(2) in ("/**", "/*"):
                        err.append(f"{ou}action « {a} » : autoriser tous les chemins revient à ne rien filtrer — refusé")
        n = texte("nom", f, ou)
        if n and not re.fullmatch(r"[a-z][a-z0-9_]{0,30}", n):
            err.append(f"{ou}nom « {n} » : minuscules, chiffres, _ (l'agent recevra {n.upper()}_BASE_URL)")
        elif n == "llm_api_key":
            err.append(f"{ou}nom « {n} » : réservé (ancien nom de fichier de clé), en choisir un autre")
        vers = texte("vers", f, ou)
        if vers:
            u = urlsplit(vers)
            if u.scheme != "https" or not u.hostname or u.path not in ("", "/") or u.port or u.query:
                err.append(f"{ou}vers « {vers} » : une adresse https://nom-de-domaine, sans chemin ni port")
            elif re.fullmatch(r"[0-9.]+", u.hostname) or "*" in u.hostname:
                err.append(f"{ou}vers « {vers} » : un nom de domaine précis (pas d'adresse IP ni de *)")
        auth = texte("authentification", f, ou)
        if auth and auth != "cle-api":
            err.append(f"{ou}authentification « {auth} » : seule « cle-api » est prise en charge pour l'instant")
        var = texte("variable", f, ou)
        if var and not re.fullmatch(r"[A-Z][A-Z0-9_]*", var):
            err.append(f"{ou}variable « {var} » : nom de variable en MAJUSCULES (où l'agent lit sa clé)")
        # Deux flux ne partagent ni leur nom (relais, clé), ni leur destination, ni leur variable
        hote = urlsplit(vers).hostname if vers else None
        for cle, val in (("nom", n), ("vers", hote), ("variable", var)):
            if not val:
                continue
            if val in vus[cle]:
                err.append(f"{ou}{cle} « {val} » : déjà pris par le flux {vus[cle][val]} (un flux par destination, "
                           "chacun avec son propre nom et sa propre variable)")
            else:
                vus[cle][val] = i
        if var and n and var == f"{n.upper()}_BASE_URL":
            err.append(f"{ou}variable « {var} » : réservée au relais de nono, choisir un autre nom (ex. {n.upper()}_API_KEY)")
    return err


def verifier_actions(f, ou):
    err = []
    acts = f.get("actions")
    if not isinstance(acts, list) or not acts:
        return [f"{ou}« actions » : une liste d'au moins une action (ex. - POST /v1/chat/completions)"]
    for a in acts:
        m = re.fullmatch(r"(GET|POST|PUT|PATCH|DELETE)\s+(/[A-Za-z0-9._~*/-]*)", str(a).strip())
        if not m:
            err.append(f"{ou}action « {a} » : MÉTHODE /chemin attendu ({', '.join(METHODES)} ; "
                       "chemin sans ? ni espace ; * = un segment, ** = plusieurs)")
        elif m.group(2) in ("/**", "/*"):
            err.append(f"{ou}action « {a} » : autoriser tous les chemins revient à ne rien filtrer — refusé")
    return err


def verifier_entrant(f, ou, vus, i):
    """Flux entrant : nom, port d'écoute de l'agent, clé d'accès à la porte d'entrée, actions (facultatives)."""
    err = []
    for c in ("vers", "variable"):
        if c in f:
            err.append(f"{ou}« {c} » n'a pas de sens pour un flux entrant (on n'y joint l'agent que par la porte d'entrée de HAS)")
    n = str(f.get("nom") or "").strip()
    if not re.fullmatch(r"[a-z][a-z0-9_]{0,30}", n):
        err.append(f"{ou}nom « {n} » : minuscules, chiffres, _ (ex. utilisateurs)")
    elif n in vus["nom"]:
        err.append(f"{ou}nom « {n} » : déjà pris par le flux {vus['nom'][n]}")
    else:
        vus["nom"][n] = i
    port = str(f.get("entrant") or "").strip()
    if not re.fullmatch(r"[0-9]+", port) or not 1024 <= int(port) <= 65535:
        err.append(f"{ou}entrant « {port} » : le port d'écoute de l'agent, entre 1024 et 65535 (ex. 8080)")
    auth = str(f.get("authentification") or "").strip()
    if auth != "cle-api":
        err.append(f"{ou}authentification « {auth} » : seule « cle-api » (clé d'accès à la porte d'entrée) est prise en charge "
                   "pour l'instant ; la connexion des utilisateurs HCL avec MFA est prévue")
    if "actions" in f:
        err.extend(verifier_actions(f, ou))
    return err


def actions_de(f):
    return [" ".join(str(a).split()) for a in f.get("actions") or []]


def env(data, reseau):
    r = data["ressources"]
    sortants = [x for x in data["flux"] if "entrant" not in x]
    entrant = next((x for x in data["flux"] if "entrant" in x), None)
    f = sortants[0]              # flux principal (en général le LLM) : repris dans LLM_* pour les outils du kit
    hote = urlsplit(str(f["vers"])).hostname
    nom = str(data["agent"]).strip()
    restart = "unless-stopped" if str(data.get("permanent", "non")).strip().lower() == "oui" else "no"
    lignes = [
        f"# GÉNÉRÉ par « has generer {nom} » depuis {nom}.yaml — NE PAS MODIFIER À LA MAIN",
        f"# (modifier la fiche {nom}.yaml, puis relancer : sudo has generer {nom})",
        f'APP_NOM="{nom}"',
        f'APP_IMAGE="has/{nom}:{str(data["version"]).strip()}"',
        f'APP_IMAGE_BASE="{str(data["image"]).strip()}"',
        f'APP_COMMANDE="{str(data["commande"]).strip()}"',
        f'APP_UID="{UID_CAGE}"',
        f'LLM_HOST="{hote}"',
        f'LLM_UPSTREAM="https://{hote}"',
        f'NONO_CREDENTIAL="{str(f["nom"]).strip()}"',
        f'NONO_CREDENTIAL_ENV="{str(f["variable"]).strip()}"',
        f'CAGE_SUBNET="{reseau}"',
        f'MEM_LIMIT="{str(r["memoire"]).strip()}"',
        f'CPU_LIMIT="{str(r["cpu"]).strip()}"',
        f'PIDS_LIMIT="{str(r["processus"]).strip()}"',
        f'TMP_LIMIT="{str(r["tmp"]).strip()}"',
        f'RESTART_POLICY="{restart}"',
    ]
    actions = actions_de(f)
    if actions:
        lignes.append(f'LLM_ACTIONS="{";".join(actions)}"')
    # Tous les flux, dans l'ordre de la fiche (le 1er est le flux principal ci-dessus)
    lignes.append(f'FLUX_NB="{len(sortants)}"')
    for i, fx in enumerate(sortants, 1):
        lignes.append(f'FLUX_{i}_NOM="{str(fx["nom"]).strip()}"')
        lignes.append(f'FLUX_{i}_HOTE="{urlsplit(str(fx["vers"])).hostname}"')
        lignes.append(f'FLUX_{i}_VARIABLE="{str(fx["variable"]).strip()}"')
        lignes.append(f'FLUX_{i}_ACTIONS="{";".join(actions_de(fx))}"')
    # Le flux entrant (point 2) : port d'écoute de l'agent et actions joignables par la porte d'entrée
    if entrant:
        lignes.append(f'ENTRANT_NOM="{str(entrant["nom"]).strip()}"')
        lignes.append(f'ENTRANT_PORT="{str(entrant["entrant"]).strip()}"')
        lignes.append(f'ENTRANT_ACTIONS="{";".join(actions_de(entrant))}"')
    lecture = [str(c).strip().rstrip("/") for c in data.get("lecture") or []]
    if lecture:
        lignes.append(f'LECTURE="{";".join(lecture)}"')
    return "\n".join(lignes) + "\n"


def main(argv):
    if len(argv) < 3 or argv[1] not in ("verifier", "env"):
        print(__doc__, file=sys.stderr)
        return 2
    try:
        data = lire(argv[2])
    except FicheInvalide as e:
        print(f"ERREUR : {e}", file=sys.stderr)
        return 1
    erreurs = verifier(data)
    if erreurs:
        for e in erreurs:
            print(f"ERREUR : {e}", file=sys.stderr)
        return 1
    if argv[1] == "verifier":
        print(f"fiche conforme : {data['agent']}")
        return 0
    if len(argv) != 5 or not re.fullmatch(r"172\.30\.[0-9]{1,3}\.0/24", argv[3]):
        print("usage : fiche.py env <fiche.yaml> <172.30.N.0/24> <fichier .env>", file=sys.stderr)
        return 2
    with open(argv[4], "w", encoding="utf-8") as out:
        out.write(env(data, argv[3]))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
