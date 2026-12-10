#!/usr/bin/env python3
# agent-chat : agent de démonstration de SAGE. Il reçoit un message par la porte d'entrée et le passe au modèle
# Mistral par le relais de nono. Il ne voit jamais la vraie clé : MISTRAL_API_KEY est un jeton de remplacement,
# que nono échange contre la vraie clé au moment où l'appel sort du bac à sable.
# Routes : GET /api/sante, POST /api/message {"message": "..."} -> {"reponse": "...", "modele": "..."}
import json
import os
import sys
import urllib.error
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

RELAIS = os.environ.get("MISTRAL_BASE_URL", "").rstrip("/")
JETON = os.environ.get("MISTRAL_API_KEY", "")
MODELE = os.environ.get("MODELE", "mistral-small-latest")
CONSIGNE = ("Tu es l'agent de démonstration de SAGE, un bac à sable pour agents d'IA. "
            "Réponds en français, simplement, en quatre phrases au plus.")
DIRECT = urllib.request.build_opener(urllib.request.ProxyHandler({}))


def demander(message):
    corps = json.dumps({"model": MODELE, "max_tokens": 400,
                        "messages": [{"role": "system", "content": CONSIGNE},
                                     {"role": "user", "content": message}]}).encode()
    requete = urllib.request.Request(RELAIS + "/v1/chat/completions", data=corps, method="POST",
                                     headers={"Content-Type": "application/json",
                                              "Authorization": "Bearer " + JETON})
    with DIRECT.open(requete, timeout=120) as r:
        d = json.load(r)
    return d["choices"][0]["message"]["content"], d.get("model", MODELE)


class Agent(BaseHTTPRequestHandler):
    def repondre(self, code, objet):
        corps = json.dumps(objet, ensure_ascii=False).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(corps)))
        self.end_headers()
        self.wfile.write(corps)

    def do_GET(self):
        if self.path == "/api/sante":
            self.repondre(200, {"ok": True, "modele": MODELE, "relais": bool(RELAIS)})
        else:
            self.repondre(404, {"erreur": "route inconnue"})

    def do_POST(self):
        if self.path != "/api/message":
            return self.repondre(404, {"erreur": "route inconnue"})
        try:
            taille = int(self.headers.get("Content-Length") or 0)
            if not 0 < taille <= 20000:
                return self.repondre(400, {"erreur": "message vide ou trop long"})
            message = str(json.loads(self.rfile.read(taille)).get("message", "")).strip()
        except (ValueError, AttributeError):
            return self.repondre(400, {"erreur": "corps attendu : {\"message\": \"...\"}"})
        if not message or len(message) > 4000:
            return self.repondre(400, {"erreur": "message vide ou trop long (4000 caractères au plus)"})
        try:
            texte, modele = demander(message)
            self.repondre(200, {"reponse": texte, "modele": modele})
        except urllib.error.HTTPError as e:
            detail = e.read(300).decode("utf-8", "replace")
            self.repondre(502, {"erreur": f"le modèle a répondu {e.code}", "detail": detail})
        except (urllib.error.URLError, OSError, KeyError, ValueError) as e:
            self.repondre(502, {"erreur": "le modèle n'a pas pu être joint", "detail": str(e)[:300]})

    def log_message(self, fmt, *args):
        print("agent-chat :", fmt % args, file=sys.stdout, flush=True)


if __name__ == "__main__":
    if not RELAIS:
        print("agent-chat : MISTRAL_BASE_URL absent (le flux mistral manque dans la fiche)", flush=True)
    print(f"agent-chat : à l'écoute sur le port 8080, modèle {MODELE}", flush=True)
    ThreadingHTTPServer(("0.0.0.0", 8080), Agent).serve_forever()
