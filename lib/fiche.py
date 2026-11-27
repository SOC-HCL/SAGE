#!/usr/bin/env python3
"""Fiche d'agent (YAML) → description de l'appli pour le kit (.env).

Usage :
  fiche.py verifier <fiche.yaml>                 vérifie la fiche, affiche les erreurs
  fiche.py env <fiche.yaml> <réseau> <fichier>   écrit le .env généré (réseau choisi par le kit)

Étape 1 (26/11) : une image, une commande, des ressources et UN flux vers le LLM (clé API cachée
par nono). Étape 2a (27/11) : les « actions » du flux (MÉTHODE /chemin) limitent les appels permis.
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

CHAMPS_AGENT = {"agent", "version", "image", "commande", "permanent", "ressources", "flux"}
CHAMPS_RESSOURCES = {"memoire", "cpu", "processus", "tmp"}
CHAMPS_FLUX = {"nom", "vers", "authentification", "variable", "actions"}
METHODES = ("GET", "POST", "PUT", "PATCH", "DELETE")
UID_CAGE = "10001"   # identique pour toutes les cages (voir le Guide)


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

    flux = data.get("flux")
    if not isinstance(flux, list) or not flux:
        err.append("« flux » : au moins un flux (le LLM)")
    elif len(flux) > 1:
        err.append(f"{len(flux)} flux déclarés : le kit n'en gère qu'un pour l'instant (le LLM) — pas encore pris en charge")
    else:
        f = flux[0]
        if not isinstance(f, dict):
            err.append("flux : chaque flux est un bloc « - nom: … »")
        else:
            ou = "flux : "
            for c in sorted(set(f) - CHAMPS_FLUX):
                err.append(f"{ou}champ inconnu « {c} »")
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
    return err


def env(data, reseau):
    r = data["ressources"]
    f = data["flux"][0]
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
    actions = [" ".join(str(a).split()) for a in f.get("actions") or []]
    if actions:
        lignes.append(f'LLM_ACTIONS="{";".join(actions)}"')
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
