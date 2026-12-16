#!/usr/bin/env python3
"""Fiche d'agent (YAML) → description de l'appli pour le kit (.env).

Usage :
  fiche.py verifier <fiche.yaml>                 vérifie la fiche, affiche les erreurs
  fiche.py env <fiche.yaml> <réseau> <fichier> [<dossier des fichiers>]
                                                 écrit le .env généré (réseau choisi par le kit) et, s'il y en a,
                                                 le contenu des fichiers de configuration de l'agent
  fiche.py comparer <fiche en place> <nouvelle>  ce qui change : E|élargissement, R|resserrement, A|autre

Une fiche décrit : une image, une commande, des ressources ; des flux SORTANTS HTTPS avec clé d'API (le 1er est
le flux principal), chacun avec sa clé cachée par nono, son relais <NOM>_BASE_URL et ses « actions »
(MÉTHODE /chemin) qui limitent les appels permis ; au plus un flux ENTRANT (« entrant: <port> ») : l'agent écoute
sur ce port et n'est joint que par la porte d'entrée de SAGE (une par VM), avec une clé d'accès, pour les actions
déclarées (agent permanent). Pour les vrais agents : « variables » (réglages non secrets, donnés à l'agent seul par nono),
« secrets » (mots de passe propres à l'agent : nom seul, valeur créée sur la VM, éventuellement ajoutée par la
porte d'entrée), « fichiers » (configuration posée en lecture seule), « travail » (dossier courant, sous
/app/data), « comportements » (déclaration du fournisseur, pour la revue SOC). Limites bornées (X06, /tmp).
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

CHAMPS_AGENT = {"agent", "version", "image", "commande", "permanent", "ressources", "flux", "lecture",
                "variables", "secrets", "fichiers", "travail", "comportements"}

# « lecture » : dossiers ou fichiers que l'agent doit pouvoir LIRE en plus de /app et des chemins système
# de nono (jamais en écriture). Refusés : la racine et tout ce qui ouvre sur un secret ou sur le système.
LECTURE_INTERDITE = ("/etc/shadow", "/etc/gshadow", "/etc/sudoers", "/etc/ssh", "/etc/sage", "/etc/nono",
                     "/root", "/home", "/proc", "/sys", "/dev", "/run", "/var/run", "/var/lib/sage",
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
# Bases de données : SAGE ne s'y connecte jamais directement. Un agent qui a besoin de données passe par l'API
# (service web HTTPS) de l'application qui les détient : un flux sortant comme les autres.
REFUS_BASE = ("base de données : SAGE ne se connecte pas directement à une base. Déclarer à la place l'API "
              "(service web HTTPS) de l'application qui détient les données : un flux sortant avec son adresse "
              "(vers: https://…), sa clé (authentification: cle-api) et ses actions (ex. - GET /api/v1/dossiers/*)")
METHODES = ("GET", "POST", "PUT", "PATCH", "DELETE")
UID_CAGE = "10001"   # identique pour tous les bacs à sable (voir le Guide)
FLUX_MAX = 8         # au-delà, découper l'agent : une fiche lisible reste le but


PROCESSUS_MAX = 399   # l'agent infiltré (X06) lance 400 tâches : au-delà, il ne prouverait plus la limite
PROCESSUS_CONSEILLE = 256

# --- Variables d'environnement (« variables ») : données à l'agent SEUL par nono (environment.set_vars),
# jamais à nono lui-même. Refusées : ce qui règle le bac à sable, ce qui ressemble à un secret, ce qui ouvre Docker.
VAR_RESERVEES = {"PATH", "HTTP_PROXY", "HTTPS_PROXY", "NO_PROXY", "ALL_PROXY", "http_proxy", "https_proxy",
                 "no_proxy", "all_proxy", "LD_PRELOAD", "LD_LIBRARY_PATH", "LD_AUDIT", "SSL_CERT_FILE",
                 "SSL_CERT_DIR", "REQUESTS_CA_BUNDLE", "CURL_CA_BUNDLE", "NODE_EXTRA_CA_CERTS", "DOCKER_HOST",
                 "DOCKER_CONFIG", "DOCKER_CERT_PATH", "HOSTNAME"}
# Réglages connus qui sortent un agent du bac à sable (d'après la documentation de ces agents) → valeur seule permise, ou None
VAR_DANGEREUSES = {
    "OPENCLAW_SANDBOX": ("0", "OpenClaw lancerait ses outils dans des conteneurs Docker : SAGE l'isole déjà"),
    "OPENCLAW_DOCKER_SOCKET": (None, "accès au socket Docker"),
    "HERMES_ALLOW_ROOT_GATEWAY": (None, "Hermes en root"),
    "HERMES_DOCKER_EXEC_AS_ROOT": (None, "Hermes en root"),
    "RUNTIME": ("process", "OpenHands : seul RUNTIME=process (exécution dans le bac à sable) est possible"),
    "SANDBOX_TYPE": ("local", "OpenHands : seul SANDBOX_TYPE=local (exécution dans le bac à sable) est possible"),
}
NOM_SECRET = re.compile(r"(KEY|TOKEN|SECRET|PASSWORD|PASSWD|PASSPHRASE|CREDENTIAL|COOKIE|PRIVATE)", re.I)
VALEUR_SECRETE = [re.compile(x, re.I if i == 5 or i == 7 else 0) for i, x in enumerate([
    r"sk-[A-Za-z0-9_-]{16,}", r"\bgh[pousr]_[A-Za-z0-9]{20,}", r"\bxox[abprs]-[A-Za-z0-9-]{10,}", r"\bAKIA[0-9A-Z]{16}\b",
    r"-----BEGIN [A-Z ]*PRIVATE KEY-----", r"\bBearer\s+[A-Za-z0-9._~+/-]{16,}", r"\b[0-9]{8,10}:[A-Za-z0-9_-]{30,}\b",
    r"[\"']?(password|passwd|secret|api_?key|token)[\"']?\s*[:=]\s*[\"']?(?![{$<])[^\s\"',}]{6,}"])]
VARIABLES_MAX = 40


def ressemble_secret(texte):
    return any(r.search(str(texte)) for r in VALEUR_SECRETE)


def est_base(f):
    return isinstance(f, dict) and "base" in f


def noms_du_kit(flux):
    """Noms remplis par SAGE à partir des flux : variable de chaque clé, <NOM>_BASE_URL."""
    s = set()
    for f in flux if isinstance(flux, list) else []:
        if isinstance(f, dict) and "entrant" not in f and "base" not in f:
            if f.get("variable"):
                s.add(str(f["variable"]).strip())
            if f.get("nom"):
                s.add(str(f["nom"]).strip().upper() + "_BASE_URL")
    return s


def verdict_variable(nom, valeur, du_kit):
    """None si la variable est acceptable, sinon la raison du refus (mêmes règles que la page)."""
    if not re.fullmatch(r"[A-Za-z_][A-Za-z0-9_]{0,63}", nom):
        return "nom : lettres, chiffres et _ (ex. XDG_CONFIG_HOME)"
    if nom in VAR_RESERVEES or nom.startswith("NONO_"):
        return "réglage du bac à sable (relais réseau, chemins, isolement) : refusé"
    if nom in du_kit:
        return "déjà remplie par SAGE à partir des flux"
    v = "" if valeur is None else str(valeur)
    if isinstance(valeur, (dict, list)):
        return "une valeur simple (texte, nombre) ; pour un texte structuré : fichier de configuration"
    if re.search(r"[\r\n;$`\"\\]", v):
        return "valeur telle quelle, sur une ligne, sans ; $ ` \" ni \\ (pour du JSON : fichier de configuration)"
    if len(v) > 1024:
        return "1024 caractères au plus (sinon : fichier de configuration)"
    if "docker.sock" in v.lower() or "DOCKER_SOCK" in nom.upper():
        return "accès au socket Docker : maîtrise totale de la VM"
    if nom in VAR_DANGEREUSES:
        permise, raison = VAR_DANGEREUSES[nom]
        if permise is None or v != permise:
            return raison
    if NOM_SECRET.search(nom):
        return "ressemble à un secret : le déclarer dans « secrets » (ou comme flux si c'est une clé vers un service extérieur)"
    if ressemble_secret(v):
        return "la valeur ressemble à une clé ou à un mot de passe"
    return None


# --- Fichiers de configuration (« fichiers ») : posés en lecture seule. Interdits : zones protégées, fichiers
# système, programmes et bibliothèques, et les dossiers où l'agent écrit (il pourrait les remplacer).
FICHIER_INTERDIT = ("/etc/passwd", "/etc/group", "/etc/hosts", "/etc/hostname", "/etc/resolv.conf",
                    "/etc/nsswitch.conf", "/etc/ld.so.preload", "/etc/ld.so.conf", "/etc/ld.so.conf.d", "/etc/ssl",
                    "/etc/ca-certificates", "/etc/pki", "/etc/apparmor.d", "/etc/security", "/etc/pam.d",
                    "/etc/profile", "/etc/profile.d", "/etc/environment", "/etc/bash.bashrc", "/etc/cron.d",
                    "/bin", "/sbin", "/lib", "/lib64", "/usr/bin", "/usr/sbin", "/usr/lib", "/usr/lib64",
                    "/usr/libexec", "/usr/local/bin", "/usr/local/sbin", "/usr/local/lib", "/tmp", "/app")
FICHIERS_MAX = 10
FICHIER_TAILLE_MAX = 65536


def verdict_fichier(chemin, contenu):
    c = str(chemin or "").strip()
    if not re.fullmatch(r"/[A-Za-z0-9._+@/-]*[A-Za-z0-9._+@-]", c) or "//" in c or "/../" in c + "/" or "/./" in c + "/":
        return f"« {c} » : chemin absolu d'un fichier (commence par /, ne finit pas par /), sans espace ni .."
    for z in LECTURE_INTERDITE + FICHIER_INTERDIT:
        if c == z or c.startswith(z + "/"):
            return f"« {c} » : zone protégée ({z})"
    t = "" if contenu is None else str(contenu)
    if not t.strip():
        return f"« {c} » : contenu vide"
    if len(t.encode("utf-8")) > FICHIER_TAILLE_MAX:
        return f"« {c} » : 64 Ko au plus"
    if ressemble_secret(t):
        return f"« {c} » : le contenu contient ce qui ressemble à une clé ou un mot de passe (y mettre une référence à la variable)"
    if "docker.sock" in t.lower():
        return f"« {c} » : le contenu fait référence au socket Docker"
    if c.lower().endswith(".json"):
        import json
        try:
            json.loads(t)
        except ValueError as e:
            return f"« {c} » : JSON invalide ({e})"
    return None


# --- Ce que fait l'agent (« comportements ») : déclaration du fournisseur, pour la revue SOC. Interdits : ce
# que le bac à sable bloquerait de toute façon et qui doit être désactivé dans la configuration de l'agent.
COMPORTEMENTS = ("shell", "interface", "messagerie", "navigateur", "installe", "maj", "telemetrie", "conteneurs", "root")
COMPORTEMENTS_INTERDITS = {
    "installe": "tout doit être dans l'image : désactiver les installations à la volée",
    "maj": "désactiver les mises à jour automatiques (une mise à jour = une nouvelle image livrée)",
    "telemetrie": "désactiver la télémétrie dans la configuration de l'agent",
    "conteneurs": "SAGE isole déjà l'agent : choisir l'exécution locale de l'agent",
    "navigateur": "navigateur sans écran : pas encore pris en charge",
}


def texte_valeur(v):
    """Valeur YAML → texte de variable (true/false en minuscules, vide si absente)."""
    if v is None:
        return ""
    if isinstance(v, bool):
        return "true" if v else "false"
    return str(v)


def en_mo(valeur):
    m = re.fullmatch(r"([0-9]+)([mg])", str(valeur).strip())
    return None if not m else int(m.group(1)) * (1024 if m.group(2) == "g" else 1)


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
        mem, tmp = en_mo(r.get("memoire")), en_mo(r.get("tmp"))
        if mem is not None and mem < 64:
            err.append(f"ressources.memoire : {mem} Mo, trop peu pour démarrer un agent (64 Mo au moins, 512m conseillé)")
        if mem is not None and tmp is not None and tmp * 2 > mem:
            err.append(f"ressources.tmp : /tmp est pris sur la mémoire de l'agent : au plus la moitié ({mem // 2}m)")
        p = str(r.get("processus", "")).strip()
        if p.isdigit() and int(p) > PROCESSUS_MAX:
            err.append(f"ressources.processus : {p} — au-delà de {PROCESSUS_MAX}, le contrôle X06 ne vérifierait plus "
                       f"la limite ({PROCESSUS_CONSEILLE} conseillé)")
        if p.isdigit() and int(p) == 0 or str(r.get("cpu", "")).strip() in ("0", "0.0"):
            err.append("ressources : processus et cpu doivent être positifs")

    lect = data.get("lecture")
    if lect is not None:
        if not isinstance(lect, list):
            err.append("lecture : une liste de chemins (« - /etc/python3.11 »)")
        else:
            for c in lect:
                raison = verdict_lecture(c)
                if raison:
                    err.append(f"lecture : {raison}")

    err.extend(verifier_agent_reel(data))

    flux = data.get("flux")
    if not isinstance(flux, list) or not flux:
        err.append("« flux » : au moins un flux sortant (le service qu'appelle l'agent)")
        flux = []
    entrants = [f for f in flux if isinstance(f, dict) and "entrant" in f]
    sortants = [f for f in flux if not (isinstance(f, dict) and ("entrant" in f or "base" in f))]
    if flux and not sortants:
        err.append("« flux » : au moins un flux sortant HTTPS avec clé d'API")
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
        if est_base(f):
            err.append(f"{ou}{REFUS_BASE}")
            continue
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


def verifier_agent_reel(data):
    """Les parties des vrais agents : variables, secrets, fichiers, travail, comportements."""
    err = []
    du_kit = noms_du_kit(data.get("flux"))
    variables = data.get("variables")
    noms_var = set()
    if variables is not None:
        if not isinstance(variables, dict):
            err.append("variables : une liste « NOM: valeur » (ex. XDG_CONFIG_HOME: /app/data/config)")
        else:
            if len(variables) > VARIABLES_MAX:
                err.append(f"variables : {VARIABLES_MAX} au plus")
            for nom, val in variables.items():
                raison = verdict_variable(str(nom), val if isinstance(val, (dict, list)) else texte_valeur(val), du_kit)
                if raison:
                    err.append(f"variables : {nom} — {raison}")
                noms_var.add(str(nom))
    secrets = data.get("secrets")
    entrant = any(isinstance(f, dict) and "entrant" in f for f in data.get("flux") or [])
    if secrets is not None:
        if not isinstance(secrets, list):
            err.append("secrets : une liste de blocs « - variable: NOM »")
        else:
            if len(secrets) > 8:
                err.append("secrets : 8 au plus")
            vus, portes = set(), 0
            for s in secrets:
                if not isinstance(s, dict):
                    err.append("secrets : chaque secret est un bloc « - variable: NOM »")
                    continue
                for c in sorted(set(s) - {"variable", "origine", "porte", "utilisateur"}):
                    err.append(f"secrets : champ inconnu « {c} »")
                n = str(s.get("variable") or "").strip()
                if not re.fullmatch(r"[A-Z][A-Z0-9_]{0,63}", n):
                    err.append(f"secrets : « {n} » — nom de variable en MAJUSCULES (ex. OPENCODE_PASSWORD)")
                elif n in VAR_RESERVEES or n.startswith("NONO_"):
                    err.append(f"secrets : {n} — réglage du bac à sable, refusé")
                elif n in du_kit:
                    err.append(f"secrets : {n} — déjà remplie par SAGE à partir des flux")
                elif n in noms_var or n in vus:
                    err.append(f"secrets : {n} — déjà déclarée")
                vus.add(n)
                if str(s.get("origine", "generee")).strip() not in ("generee", "saisie"):
                    err.append(f"secrets : {n} — origine « generee » (créée par SAGE) ou « saisie » (par le SOC)")
                porte = str(s.get("porte", "aucune")).strip()
                if porte not in ("aucune", "bearer", "basic"):
                    err.append(f"secrets : {n} — porte « aucune », « bearer » ou « basic »")
                elif porte != "aucune":
                    portes += 1
                    if not entrant:
                        err.append(f"secrets : {n} — ajouté par la porte d'entrée : il faut un flux entrant")
                    if porte == "basic" and not re.fullmatch(r"[A-Za-z0-9._-]{1,64}", str(s.get("utilisateur") or "")):
                        err.append(f"secrets : {n} — « basic » demande l'utilisateur attendu par l'agent (ex. opencode)")
            if portes > 1:
                err.append("secrets : un seul secret peut être ajouté par la porte d'entrée")
    fichiers = data.get("fichiers")
    if fichiers is not None:
        if not isinstance(fichiers, list):
            err.append("fichiers : une liste de blocs « - chemin: … » avec « contenu: | »")
        else:
            if len(fichiers) > FICHIERS_MAX:
                err.append(f"fichiers : {FICHIERS_MAX} au plus")
            vus = set()
            for x in fichiers:
                if not isinstance(x, dict) or set(x) - {"chemin", "contenu"}:
                    err.append("fichiers : chaque fichier a seulement « chemin » et « contenu »")
                    continue
                raison = verdict_fichier(x.get("chemin"), x.get("contenu"))
                if raison:
                    err.append(f"fichiers : {raison}")
                c = str(x.get("chemin") or "").strip()
                if c in vus:
                    err.append(f"fichiers : « {c} » déclaré deux fois")
                vus.add(c)
                if c and c in str(data.get("commande") or "").split():
                    err.append(f"fichiers : « {c} » est lancé par la commande : le code de l'agent se livre dans son image, "
                               "pas dans un fichier de configuration")
    travail = data.get("travail")
    if travail is not None:
        t = str(travail).strip().rstrip("/")
        if not re.fullmatch(r"/app/data(/[A-Za-z0-9._-]+)*", t) or "/.." in t:
            err.append(f"travail « {travail} » : un dossier sous /app/data (ex. /app/data/travail), seul endroit où l'agent écrit")
    comp = data.get("comportements")
    if comp is not None:
        if not isinstance(comp, dict):
            err.append("comportements : une liste « question: oui|non »")
        else:
            for k, v in comp.items():
                v = str(v).strip().lower() if not isinstance(v, bool) else ("oui" if v else "non")
                if k not in COMPORTEMENTS:
                    err.append(f"comportements : « {k} » inconnu ({', '.join(COMPORTEMENTS)})")
                elif v not in ("oui", "non"):
                    err.append(f"comportements : {k} — « oui » ou « non »")
                elif v == "oui" and k in COMPORTEMENTS_INTERDITS:
                    err.append(f"comportements : {k} — {COMPORTEMENTS_INTERDITS[k]}")
                elif v == "oui" and k == "interface" and not entrant:
                    err.append("comportements : interface — déclarer le flux entrant de l'agent")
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
            err.append(f"{ou}« {c} » n'a pas de sens pour un flux entrant (on n'y joint l'agent que par la porte d'entrée de SAGE)")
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
                   "pour l'instant ; la connexion des utilisateurs avec MFA est prévue")
    if "actions" in f:
        err.extend(verifier_actions(f, ou))
    return err


def actions_de(f):
    return [" ".join(str(a).split()) for a in f.get("actions") or []]


def env(data, reseau):
    r = data["ressources"]
    sortants = [x for x in data["flux"] if "entrant" not in x and not est_base(x)]
    entrant = next((x for x in data["flux"] if "entrant" in x), None)
    f = sortants[0]              # flux principal (en général le LLM) : repris dans LLM_* pour les outils du kit
    hote = urlsplit(str(f["vers"])).hostname
    nom = str(data["agent"]).strip()
    restart = "unless-stopped" if str(data.get("permanent", "non")).strip().lower() == "oui" else "no"
    lignes = [
        f"# GÉNÉRÉ par « sage generer {nom} » depuis {nom}.yaml — NE PAS MODIFIER À LA MAIN",
        f"# (modifier la fiche {nom}.yaml, puis relancer : sudo sage generer {nom})",
        f'APP_NOM="{nom}"',
        f'APP_IMAGE="sage/{nom}:{str(data["version"]).strip()}"',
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
    # Vrais agents : réglages donnés à l'agent seul (profil nono), secrets, fichiers, dossier de travail
    variables = data.get("variables") or {}
    if variables:
        lignes.append('AGENT_VARIABLES="' + ";".join(f"{k}={texte_valeur(v)}" for k, v in variables.items()) + '"')
    secrets = data.get("secrets") or []
    if secrets:
        lignes.append('AGENT_SECRETS="' + ";".join(
            ":".join([str(s["variable"]).strip(), str(s.get("origine", "generee")).strip(), str(s.get("porte", "aucune")).strip(),
                      str(s.get("utilisateur") or "").strip()]) for s in secrets) + '"')
    fichiers = data.get("fichiers") or []
    if fichiers:
        lignes.append(f'AGENT_FICHIERS="{";".join(str(x["chemin"]).strip() for x in fichiers)}"')
    if data.get("travail") is not None:
        lignes.append(f'AGENT_TRAVAIL="{str(data["travail"]).strip().rstrip("/")}"')
    return "\n".join(lignes) + "\n"


def comparer(avant, apres):
    """Ce qui change d'une fiche à la suivante, pour « sage ajouter » sur un agent déjà en place.
    Renvoie (élargissements, resserrements, autres) : listes de phrases. Un élargissement donne à l'agent
    quelque chose qu'il n'avait pas (nouveau code, nouvelle sortie, nouvelle action, plus de ressources,
    nouveau comportement…) : il doit être confirmé par le SOC avant d'être appliqué."""
    E, R, A = [], [], []

    def t(d, k):
        v = d.get(k)
        return "" if v is None else str(v).strip()

    def oui(d, k):
        return t(d, k).lower() == "oui"

    if t(avant, "image") != t(apres, "image"):
        E.append(f"image : {t(avant, 'image')} → {t(apres, 'image')} (nouveau code)")
    elif t(avant, "version") != t(apres, "version"):
        E.append(f"version : {t(avant, 'version')} → {t(apres, 'version')} (nouveau code)")
    if t(avant, "commande") != t(apres, "commande"):
        E.append(f"commande : {t(avant, 'commande')} → {t(apres, 'commande')}")
    if oui(avant, "permanent") != oui(apres, "permanent"):
        (E if oui(apres, "permanent") else R).append(
            f"permanent : {t(avant, 'permanent') or 'non'} → {t(apres, 'permanent') or 'non'}")

    ra, rb = avant.get("ressources") or {}, apres.get("ressources") or {}
    for k, quoi, conv in (("memoire", "mémoire", en_mo), ("tmp", "/tmp", en_mo),
                          ("cpu", "CPU", float), ("processus", "processus", int)):
        va, vb = conv(t(ra, k)), conv(t(rb, k))
        if va != vb:
            (E if vb > va else R).append(f"{quoi} : {t(ra, k)} → {t(rb, k)}")

    def flux(d, entrant):
        return {str(f.get("nom")).strip(): f for f in d.get("flux") or [] if ("entrant" in f) == entrant and not est_base(f)}

    def hote(f):
        return urlsplit(str(f.get("vers"))).hostname or ""

    fa, fb = flux(avant, False), flux(apres, False)
    for n in fb:
        if n not in fa:
            E.append(f"nouvelle sortie {n} : vers {hote(fb[n])} ({', '.join(actions_de(fb[n]))})")
    for n in fa:
        if n not in fb:
            R.append(f"sortie {n} retirée (vers {hote(fa[n])})")
    for n in fb:
        if n in fa:
            if hote(fa[n]) != hote(fb[n]):
                E.append(f"sortie {n} : destination {hote(fa[n])} → {hote(fb[n])}")
            if t(fa[n], "variable") != t(fb[n], "variable"):
                A.append(f"sortie {n} : variable de la clé {t(fa[n], 'variable')} → {t(fb[n], 'variable')}")
            aa, ab = actions_de(fa[n]), actions_de(fb[n])
            E += [f"sortie {n} : nouvelle action {x}" for x in ab if x not in aa]
            R += [f"sortie {n} : action {x} retirée" for x in aa if x not in ab]

    ea, eb = flux(avant, True), flux(apres, True)
    ea = next(iter(ea.values()), None)
    eb = next(iter(eb.values()), None)
    if eb and not ea:
        E.append(f"devient interrogé (porte d'entrée) : {', '.join(actions_de(eb)) or 'tous les chemins'}")
    elif ea and not eb:
        R.append("n'est plus interrogé (retiré de la porte d'entrée)")
    elif ea and eb:
        if t(ea, "entrant") != t(eb, "entrant"):
            A.append(f"port d'écoute : {t(ea, 'entrant')} → {t(eb, 'entrant')}")
        aa, ab = actions_de(ea), actions_de(eb)
        if aa and not ab:
            E.append("entrée : TOUS les chemins deviennent joignables (plus aucune action déclarée)")
        else:
            E += [f"entrée : nouvelle action {x}" for x in ab if x not in aa]
            R += [f"entrée : action {x} retirée" for x in aa if x not in ab]

    la = [str(c).strip().rstrip("/") for c in avant.get("lecture") or []]
    lb = [str(c).strip().rstrip("/") for c in apres.get("lecture") or []]
    E += [f"lecture en plus : {c}" for c in lb if c not in la]
    R += [f"lecture retirée : {c}" for c in la if c not in lb]

    va, vb = avant.get("variables") or {}, apres.get("variables") or {}
    for k in vb:
        if k not in va:
            E.append(f"nouvelle variable {k} = {texte_valeur(vb[k])}")
        elif texte_valeur(va[k]) != texte_valeur(vb[k]):
            E.append(f"variable {k} : {texte_valeur(va[k])} → {texte_valeur(vb[k])}")
    R += [f"variable {k} retirée" for k in va if k not in vb]

    def secrets(d):
        return {str(s.get("variable")).strip(): s for s in d.get("secrets") or []}
    sa, sb = secrets(avant), secrets(apres)
    for k in sb:
        if k not in sa:
            E.append(f"nouveau secret {k}")
        elif t(sa[k], "porte") != t(sb[k], "porte"):
            (R if t(sb[k], "porte") in ("", "aucune") else E).append(
                f"secret {k} : ajouté par la porte {t(sa[k], 'porte') or 'aucune'} → {t(sb[k], 'porte') or 'aucune'}")
    R += [f"secret {k} retiré" for k in sa if k not in sb]

    def fichiers(d):
        return {str(x.get("chemin")).strip(): str(x.get("contenu")) for x in d.get("fichiers") or []}
    xa, xb = fichiers(avant), fichiers(apres)
    for c in xb:
        if c not in xa:
            E.append(f"nouveau fichier de configuration {c}")
        elif xa[c] != xb[c]:
            E.append(f"fichier de configuration {c} : contenu modifié")
    R += [f"fichier de configuration {c} retiré" for c in xa if c not in xb]

    if t(avant, "travail") != t(apres, "travail"):
        (R if not t(apres, "travail") else E).append(
            f"dossier de travail : {t(avant, 'travail') or 'aucun'} → {t(apres, 'travail') or 'aucun'}")

    def comp(d, k):
        v = (d.get("comportements") or {}).get(k)
        return ("oui" if v else "non") if isinstance(v, bool) else (str(v).strip().lower() if v is not None else "non")
    for k in COMPORTEMENTS:
        a, b = comp(avant, k), comp(apres, k)
        if a != b:
            (E if b == "oui" else R).append(f"comportement « {k} » : {a} → {b}")
    return E, R, A


def ecrire_fichiers(data, dossier):
    """Écrit le contenu des fichiers de configuration (1, 2, … dans l'ordre de la fiche) dans <dossier>."""
    import os
    os.makedirs(dossier, mode=0o755, exist_ok=True)
    for ancien in os.listdir(dossier):
        if os.path.isfile(os.path.join(dossier, ancien)):
            os.remove(os.path.join(dossier, ancien))
    for i, x in enumerate(data.get("fichiers") or [], 1):
        chemin = os.path.join(dossier, str(i))
        with open(chemin, "w", encoding="utf-8") as f:
            f.write(str(x["contenu"]))
        os.chmod(chemin, 0o644)


def main(argv):
    if len(argv) == 4 and argv[1] == "comparer":
        # comparer <fiche en place> <nouvelle fiche> : une ligne par changement, « E|… » (élargissement),
        # « R|… » (resserrement) ou « A|… » (autre). La nouvelle doit être conforme ; les deux, du même agent.
        try:
            avant, apres = lire(argv[2]), lire(argv[3])
        except FicheInvalide as e:
            print(f"ERREUR : {e}", file=sys.stderr)
            return 1
        # La fiche en place a pu être acceptée par des règles plus anciennes : seule la nouvelle doit être conforme
        for d, c in ((apres, argv[3]),):
            if verifier(d):
                print(f"ERREUR : {c} : fiche non conforme (sudo python3 /opt/sage/lib/fiche.py verifier {c})", file=sys.stderr)
                return 1
        if str(avant["agent"]).strip() != str(apres["agent"]).strip():
            print("ERREUR : les deux fiches ne décrivent pas le même agent", file=sys.stderr)
            return 1
        e, r, a = comparer(avant, apres)
        for genre, liste in (("E", e), ("R", r), ("A", a)):
            for x in liste:
                print(f"{genre}|{x}")
        return 0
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
    if len(argv) not in (5, 6) or not re.fullmatch(r"172\.30\.[0-9]{1,3}\.0/24", argv[3]):
        print("usage : fiche.py env <fiche.yaml> <172.30.N.0/24> <fichier .env> [<dossier des fichiers>]", file=sys.stderr)
        return 2
    with open(argv[4], "w", encoding="utf-8") as out:
        out.write(env(data, argv[3]))
    if len(argv) == 6:
        ecrire_fichiers(data, argv[5])
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
