#!/usr/bin/env python3
"""Tests de lib/fiche.py comparer : ce qui s'élargit doit toujours être vu (sinon « ajouter » l'appliquerait
sans confirmation). Lancé par tests/lancer.sh."""
import copy, os, sys
ICI = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(ICI, "..", "lib"))
import fiche  # noqa: E402

base = fiche.lire(os.path.join(ICI, "..", "page", "exemples", "opencode.yaml"))
echecs = 0


def verifier(nom, modif, attendu_e, attendu_r=0):
    global echecs
    d = copy.deepcopy(base)
    modif(d)
    e, r, _ = fiche.comparer(base, d)
    if len(e) != attendu_e or len(r) != attendu_r:
        echecs += 1
        print(f"   ÉCHEC {nom} : {len(e)} élargissement(s), {len(r)} resserrement(s) — {e} {r}")


verifier("identique", lambda d: None, 0)
verifier("nouvelle image", lambda d: d.update(image="ghcr.io/anomalyco/opencode:9"), 1)
verifier("même image, autre version", lambda d: d.update(version="2.0.99"), 1)
verifier("commande", lambda d: d.update(commande="/bin/autre"), 1)
verifier("plus de mémoire", lambda d: d["ressources"].update(memoire="2g"), 1)
verifier("moins de mémoire", lambda d: d["ressources"].update(memoire="512m"), 0, 1)
verifier("plus de processus", lambda d: d["ressources"].update(processus="999"), 1)
verifier("nouvelle sortie", lambda d: d["flux"].append({"nom": "autre", "vers": "https://x.example", "authentification": "cle-api",
                                                       "variable": "X_KEY", "actions": ["GET /a"]}), 1)
verifier("destination changée", lambda d: d["flux"][0].update(vers="https://ailleurs.example"), 1)
verifier("action sortante en plus", lambda d: d["flux"][0]["actions"].append("GET /v1/models"), 1)
verifier("action entrante retirée", lambda d: d["flux"][1]["actions"].pop(), 0, 1)
verifier("action entrante en plus", lambda d: d["flux"][1]["actions"].append("DELETE /api/session/*"), 1)
verifier("entrée sans actions = tout", lambda d: d["flux"][1].pop("actions"), 1)
verifier("plus interrogé", lambda d: d["flux"].pop(1), 0, 1)
verifier("variable changée", lambda d: d["variables"].update(OPENCODE_CONFIG="/ailleurs"), 1)
verifier("variable en plus", lambda d: d["variables"].update(NOUVELLE="1"), 1)
verifier("fichier modifié", lambda d: d["fichiers"][0].update(contenu="{}"), 1)
verifier("secret en plus", lambda d: d["secrets"].append({"variable": "AUTRE_SECRET"}), 1)
verifier("comportement non → oui", lambda d: d["comportements"].update(messagerie="oui"), 1)
verifier("comportement oui → non", lambda d: d["comportements"].update(shell="non"), 0, 1)
verifier("lecture en plus", lambda d: d.update(lecture=["/etc/python3"]), 1)

# Une base de données dans la fiche : refusée, avec la consigne de déclarer l'API de l'application
d = copy.deepcopy(base)
d["flux"].append({"nom": "compta", "base": "postgresql", "vers": "compta.etablissement.test", "objets": ["public.a"]})
if not any("SAGE ne se connecte pas directement à une base" in x and "API" in x for x in fiche.verifier(d)):
    echecs += 1
    print("   ÉCHEC refus attendu : base de données dans la fiche")
if echecs:
    sys.exit(1)
print("   comparaison des fiches : 21 cas OK ; base de données refusée OK")
