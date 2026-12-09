#!/usr/bin/env python3
"""
diagnostic_llm.py — mesure, DEPUIS LE BAC À SABLE (sous nono), comment l'appli joint son LLM.
Lancé par « sudo sage diagnostic-llm <appli> ». Ne fait rien de dangereux : quelques requêtes GET.

Sous nono, deux chemins sont mesurés, plusieurs fois chacun :
  1. le TUNNEL direct (HTTPS_PROXY de nono, requête CONNECT) — découpé en 3 temps pour savoir
     où ça bloque : réponse du proxy au CONNECT, poignée de main TLS, réponse HTTP du serveur ;
  2. le BROKER de nono (<NOM>_BASE_URL, clé injectée).
Pour le tunnel, on note aussi QUI signe le certificat reçu : si c'est nono et non le vrai
certificat du site, nono intercepte (déchiffre puis rechiffre) la connexion.

Avec --sans-nono (lancé sur le réseau du bac à sable mais SANS nono, même conteneur durci) : accès direct,
découpé en résolution DNS / connexion TCP / TLS / réponse HTTP. Sert de témoin : si ce chemin est
instable lui aussi, la cause est le réseau, Docker ou le pare-feu ; s'il est stable, c'est nono.

Bibliothèque standard uniquement.
"""
import argparse
import base64
import json
import os
import socket
import ssl
import time
import urllib.error
import urllib.parse
import urllib.request


def lire_entete(sock):
    """Lit la réponse jusqu'à la fin des en-têtes ; renvoie la 1re ligne."""
    donnees = b""
    while b"\r\n\r\n" not in donnees and len(donnees) < 65536:
        bloc = sock.recv(4096)
        if not bloc:
            break
        donnees += bloc
    return donnees.split(b"\r\n", 1)[0].decode(errors="replace")


def emetteur(cert):
    for rdn in cert.get("issuer", ()):
        for cle, valeur in rdn:
            if cle in ("commonName", "organizationName"):
                return valeur
    return "?"


def essai_tunnel(proxy, hote, chemin, delai):
    """CONNECT via le proxy de nono, puis TLS, puis GET. Renvoie un dict avec le temps de chaque étape."""
    r = {"chemin": "tunnel", "url": f"https://{hote}{chemin}"}
    p = urllib.parse.urlparse(proxy)
    t0 = time.monotonic()
    etape = "connexion au proxy local"
    try:
        s = socket.create_connection((p.hostname, p.port), timeout=delai)
        entetes = f"CONNECT {hote}:443 HTTP/1.1\r\nHost: {hote}:443\r\n"
        if p.username:
            jeton = base64.b64encode(f"{urllib.parse.unquote(p.username)}:{urllib.parse.unquote(p.password or '')}".encode()).decode()
            entetes += f"Proxy-Authorization: Basic {jeton}\r\n"
        etape = "réponse du proxy au CONNECT"
        s.sendall((entetes + "\r\n").encode())
        ligne = lire_entete(s)
        r["connect"] = ligne
        r["t_connect"] = round(time.monotonic() - t0, 2)
        if " 200" not in ligne:
            r["resultat"] = f"proxy refuse : {ligne}"
            return r
        etape = "poignée de main TLS"
        ctx = ssl.create_default_context()          # tient compte de SSL_CERT_FILE si nono le fournit
        tls = ctx.wrap_socket(s, server_hostname=hote)
        r["t_tls"] = round(time.monotonic() - t0, 2)
        r["certificat_signe_par"] = emetteur(tls.getpeercert())
        r["tls"] = tls.version()
        etape = "réponse HTTP du serveur"
        tls.sendall(f"GET {chemin} HTTP/1.1\r\nHost: {hote}\r\nUser-Agent: sage-diagnostic\r\nConnection: close\r\n\r\n".encode())
        r["http"] = lire_entete(tls)
        r["t_http"] = round(time.monotonic() - t0, 2)
        r["resultat"] = "OK"
        tls.close()
    except (OSError, ssl.SSLError) as e:
        r["resultat"] = f"BLOQUÉ à l'étape « {etape} » après {round(time.monotonic() - t0, 2)} s : {type(e).__name__} {e}"
    return r


def essai_direct(hote, chemin, delai):
    """Sans proxy : DNS, TCP, TLS, HTTP, chronométrés séparément."""
    r = {"chemin": "direct (sans nono)", "url": f"https://{hote}{chemin}"}
    t0 = time.monotonic()
    etape = "résolution DNS"
    try:
        adresses = sorted({ai[4][0] for ai in socket.getaddrinfo(hote, 443, type=socket.SOCK_STREAM)})
        r["adresses"] = adresses
        r["t_dns"] = round(time.monotonic() - t0, 2)
        etape = "connexion TCP"
        s = socket.create_connection((hote, 443), timeout=delai)
        r["ip_utilisee"] = s.getpeername()[0]
        r["t_tcp"] = round(time.monotonic() - t0, 2)
        etape = "poignée de main TLS"
        tls = ssl.create_default_context().wrap_socket(s, server_hostname=hote)
        r["t_tls"] = round(time.monotonic() - t0, 2)
        r["certificat_signe_par"] = emetteur(tls.getpeercert())
        etape = "réponse HTTP du serveur"
        tls.sendall(f"GET {chemin} HTTP/1.1\r\nHost: {hote}\r\nUser-Agent: sage-diagnostic\r\nConnection: close\r\n\r\n".encode())
        r["http"] = lire_entete(tls)
        r["t_http"] = round(time.monotonic() - t0, 2)
        r["resultat"] = "OK"
        tls.close()
    except (OSError, ssl.SSLError) as e:
        r["resultat"] = f"BLOQUÉ à l'étape « {etape} » après {round(time.monotonic() - t0, 2)} s : {type(e).__name__} {e}"
    return r


def essai_broker(base, chemin, jeton, delai):
    r = {"chemin": "broker", "url": base.rstrip("/") + chemin}
    t0 = time.monotonic()
    req = urllib.request.Request(r["url"], headers={"Authorization": f"Bearer {jeton}"})
    ouvreur = urllib.request.build_opener(urllib.request.ProxyHandler({}))
    try:
        with ouvreur.open(req, timeout=delai) as rep:
            r["http"] = rep.status
        r["resultat"] = "OK"
    except urllib.error.HTTPError as e:
        r["http"] = e.code
        r["resultat"] = "OK (le LLM a répondu)"
    except (urllib.error.URLError, OSError) as e:
        r["resultat"] = f"BLOQUÉ : {getattr(e, 'reason', e)}"
    r["t_total"] = round(time.monotonic() - t0, 2)
    return r


def main():
    a = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    a.add_argument("--hote", required=True, help="hôte du LLM, ex. api.scaleway.ai")
    a.add_argument("--nom-credential", default="scaleway")
    a.add_argument("--variable-secret", default="SCALEWAY_API_KEY")
    a.add_argument("--essais", type=int, default=5)
    a.add_argument("--delai", type=float, default=15.0)
    a.add_argument("--json", default=None)
    a.add_argument("--sans-nono", action="store_true", help="mesure témoin : accès direct, sans proxy")
    a = a.parse_args()

    resultats = []
    if a.sans_nono:
        print("Réseau du bac à sable, SANS nono (témoin) :")
        for chemin in ("/", "/v1/models"):
            for i in range(a.essais):
                r = essai_direct(a.hote, chemin, a.delai)
                resultats.append(r)
                print(f"  direct {chemin:<11} essai {i + 1} : {r['resultat']}"
                      + (f"  [DNS {r.get('t_dns')} s · TCP {r.get('t_tcp')} s · TLS {r.get('t_tls')} s · HTTP {r.get('t_http')} s"
                         f" · IP {r.get('ip_utilisee')} parmi {r.get('adresses')}]" if r["resultat"] == "OK" else ""))
                time.sleep(1)
        if a.json:
            with open(a.json, "w", encoding="utf-8") as f:
                json.dump({"date": time.strftime("%Y-%m-%dT%H:%M:%S%z"), "resultats": resultats}, f, ensure_ascii=False, indent=2)
        return

    proxy = os.environ.get("HTTPS_PROXY") or os.environ.get("https_proxy")
    base = os.environ.get(f"{a.nom_credential.upper()}_BASE_URL")
    print("Environnement vu par l'appli dans le bac à sable :")
    print(f"  HTTPS_PROXY        : {'présent' if proxy else 'ABSENT'}")
    print(f"  {a.nom_credential.upper()}_BASE_URL : {base or 'ABSENT'}")
    print(f"  SSL_CERT_FILE      : {os.environ.get('SSL_CERT_FILE', '(non défini)')}")
    print(f"  délai par essai    : {a.delai} s, {a.essais} essai(s) par chemin\n")

    if proxy:
        for chemin in ("/", "/v1/models"):
            for i in range(a.essais):
                r = essai_tunnel(proxy, a.hote, chemin, a.delai)
                resultats.append(r)
                print(f"  tunnel {chemin:<11} essai {i + 1} : {r['resultat']}"
                      + (f"  [CONNECT {r.get('t_connect')} s · TLS {r.get('t_tls')} s · HTTP {r.get('t_http')} s"
                         f" · certificat signé par : {r.get('certificat_signe_par')}]" if r["resultat"] == "OK" else ""))
                time.sleep(1)
    if base:
        for i in range(a.essais):
            r = essai_broker(base, "/v1/models", os.environ.get(a.variable_secret, ""), a.delai)
            resultats.append(r)
            print(f"  broker /v1/models  essai {i + 1} : {r['resultat']} (HTTP {r.get('http', '-')}, {r['t_total']} s)")
            time.sleep(1)

    if a.json:
        with open(a.json, "w", encoding="utf-8") as f:
            json.dump({"date": time.strftime("%Y-%m-%dT%H:%M:%S%z"), "resultats": resultats}, f, ensure_ascii=False, indent=2)


if __name__ == "__main__":
    main()
