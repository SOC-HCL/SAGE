#!/usr/bin/env python3
"""
diagnostic_flux.py — mesure, DEPUIS LE BAC À SABLE, comment l'agent joint le service d'un de ses flux sortants.
Lancé par « sudo sage diagnostic-flux <agent> [flux] », qui lit le résultat (JSON) et donne le verdict en clair.
Ne fait rien de dangereux : des requêtes de test, avec un corps vide pour l'appel déclaré.

  --sans-nono   témoin : sur le réseau du bac à sable mais SANS nono. Si ce chemin échoue aussi, la cause
                est le réseau, Docker ou le pare-feu ; s'il marche, la cause est du côté de nono.
  (défaut)      sous nono, deux chemins :
                - le TUNNEL (HTTPS_PROXY de nono) : CONNECT, TLS (certificat de nono, fourni par SSL_CERT_FILE),
                  puis l'appel déclaré ; nono peut refuser un appel non déclaré ;
                - le RELAIS (<NOM>_BASE_URL) : l'appel déclaré, la clé étant ajoutée par nono.
Chaque essai est écrit dans le fichier de détail (--detail) ; le JSON (--json) donne le résumé.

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


def code_http(ligne):
    try:
        return int(ligne.split()[1])
    except (IndexError, ValueError):
        return None


def emetteur(cert):
    for rdn in cert.get("issuer", ()):
        for cle, valeur in rdn:
            if cle in ("commonName", "organizationName"):
                return valeur
    return "?"


def requete(methode, hote, chemin):
    corps = b"{}" if methode in ("POST", "PUT", "PATCH") else b""
    return (f"{methode} {chemin} HTTP/1.1\r\nHost: {hote}\r\nUser-Agent: sage-diagnostic\r\n"
            f"Content-Type: application/json\r\nContent-Length: {len(corps)}\r\nConnection: close\r\n\r\n").encode() + corps


def essai_direct(hote, delai):
    """Sans proxy : DNS, TCP, TLS, HTTP (GET /), chronométrés."""
    r = {"t0": time.time()}
    t0 = time.monotonic()
    etape = "résolution DNS"
    try:
        socket.getaddrinfo(hote, 443, type=socket.SOCK_STREAM)
        etape = "connexion TCP"
        s = socket.create_connection((hote, 443), timeout=delai)
        etape = "poignée de main TLS"
        tls = ssl.create_default_context().wrap_socket(s, server_hostname=hote)
        etape = "réponse HTTP"
        tls.sendall(requete("GET", hote, "/"))
        r["http"] = code_http(lire_entete(tls))
        tls.close()
        r["ok"] = True
    except (OSError, ssl.SSLError) as e:
        r["ok"] = False
        r["erreur"] = f"bloqué à l'étape « {etape} » : {type(e).__name__} {e}"
    r["duree"] = round(time.monotonic() - t0, 2)
    return r


def essai_tunnel(proxy, hote, methode, chemin, delai):
    """CONNECT par le proxy de nono, TLS, puis l'appel déclaré."""
    r = {}
    p = urllib.parse.urlparse(proxy)
    t0 = time.monotonic()
    etape = "connexion au relais local de nono"
    try:
        s = socket.create_connection((p.hostname, p.port), timeout=delai)
        entetes = f"CONNECT {hote}:443 HTTP/1.1\r\nHost: {hote}:443\r\n"
        if p.username:
            jeton = base64.b64encode(f"{urllib.parse.unquote(p.username)}:{urllib.parse.unquote(p.password or '')}".encode()).decode()
            entetes += f"Proxy-Authorization: Basic {jeton}\r\n"
        etape = "réponse de nono au CONNECT"
        s.sendall((entetes + "\r\n").encode())
        ligne = lire_entete(s)
        if code_http(ligne) != 200:
            r.update(ok=False, erreur=f"nono refuse d'ouvrir le tunnel : {ligne}")
            return r
        etape = "poignée de main TLS"
        ctx = ssl.create_default_context()          # tient compte de SSL_CERT_FILE, fourni par nono
        tls = ctx.wrap_socket(s, server_hostname=hote)
        r["certificat"] = emetteur(tls.getpeercert())
        etape = "réponse à l'appel"
        tls.sendall(requete(methode, hote, chemin))
        r["http"] = code_http(lire_entete(tls))
        tls.close()
        r["ok"] = True
    except (OSError, ssl.SSLError) as e:
        r.update(ok=False, erreur=f"bloqué à l'étape « {etape} » : {type(e).__name__} {e}")
    finally:
        r["duree"] = round(time.monotonic() - t0, 2)
    return r


def essai_relais(base, methode, chemin, jeton, delai):
    """L'appel déclaré par <NOM>_BASE_URL : nono remplace le jeton par la vraie clé."""
    r = {}
    t0 = time.monotonic()
    corps = b"{}" if methode in ("POST", "PUT", "PATCH") else None
    req = urllib.request.Request(base.rstrip("/") + chemin, data=corps, method=methode,
                                 headers={"Authorization": f"Bearer {jeton}", "Content-Type": "application/json"})
    ouvreur = urllib.request.build_opener(urllib.request.ProxyHandler({}))
    try:
        with ouvreur.open(req, timeout=delai) as rep:
            r["http"] = rep.status
        r["ok"] = True
    except urllib.error.HTTPError as e:
        r["http"] = e.code
        r["ok"] = True                              # une réponse est revenue ; le kit dit qui l'a donnée
    except (urllib.error.URLError, OSError) as e:
        r.update(ok=False, erreur=f"pas de réponse : {getattr(e, 'reason', e)}")
    r["duree"] = round(time.monotonic() - t0, 2)
    return r


def resume(essais):
    ok = [e for e in essais if e.get("ok")]
    codes = sorted({e.get("http") for e in ok if e.get("http") is not None})
    return {"essais": len(essais), "reussis": len(ok),
            "duree_moyenne": round(sum(e["duree"] for e in ok) / len(ok), 2) if ok else None,
            "codes": codes, "certificat": next((e["certificat"] for e in ok if e.get("certificat")), None),
            "erreur": next((e["erreur"] for e in essais if not e.get("ok")), None)}


def main():
    a = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    a.add_argument("--hote", required=True, help="hôte du service, ex. api.mistral.ai")
    a.add_argument("--action", default="GET /v1/models", help="l'appel déclaré dans la fiche, ex. « POST /v1/chat/completions »")
    a.add_argument("--nom-credential", default="")
    a.add_argument("--variable-secret", default="")
    a.add_argument("--essais", type=int, default=3)
    a.add_argument("--delai", type=float, default=15.0)
    a.add_argument("--json", required=True)
    a.add_argument("--detail", required=True)
    a.add_argument("--sans-nono", action="store_true", help="mesure témoin : accès direct, sans nono")
    a = a.parse_args()
    methode, _, chemin = a.action.partition(" ")
    chemin = (chemin or "/").replace("*", "test")

    sortie, detail = {}, []
    if a.sans_nono:
        essais = [essai_direct(a.hote, a.delai) for _ in range(a.essais)]
        detail += [{"chemin": "direct, sans nono", **e} for e in essais]
        sortie["direct"] = resume(essais)
    else:
        if not a.nom_credential or not a.variable_secret:
            raise SystemExit("--nom-credential et --variable-secret sont nécessaires sans --sans-nono")
        proxy = os.environ.get("HTTPS_PROXY") or os.environ.get("https_proxy")
        base = os.environ.get(f"{a.nom_credential.upper()}_BASE_URL")
        sortie["environnement"] = {"proxy": bool(proxy), "base_url": bool(base),
                                   "certificat_nono": bool(os.environ.get("SSL_CERT_FILE"))}
        if proxy:
            essais = []
            for _ in range(a.essais):
                essais.append(essai_tunnel(proxy, a.hote, methode, chemin, a.delai)); time.sleep(0.5)
            detail += [{"chemin": f"tunnel {methode} {chemin}", **e} for e in essais]
            sortie["tunnel"] = resume(essais)
        if base:
            essais = []
            for _ in range(a.essais):
                essais.append(essai_relais(base, methode, chemin, os.environ.get(a.variable_secret, ""), a.delai)); time.sleep(0.5)
            detail += [{"chemin": f"relais {methode} {chemin}", **e} for e in essais]
            sortie["relais"] = resume(essais)
    with open(a.json, "w", encoding="utf-8") as f:
        json.dump(sortie, f, ensure_ascii=False, indent=2)
    with open(a.detail, "a", encoding="utf-8") as f:
        for e in detail:
            f.write(json.dumps(e, ensure_ascii=False) + "\n")


if __name__ == "__main__":
    main()
