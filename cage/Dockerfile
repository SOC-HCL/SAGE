# syntax=docker/dockerfile:1
# Image du bac à sable — projet Secure Agent Guarded Environment (SAGE)
# = image du fournisseur (APP_IMAGE_BASE) + nono ; le point d'entrée est nono lui-même (l'agent démarre SOUS nono).
# Toutes les valeurs viennent de /etc/sage/sage.conf et /etc/sage/apps/<appli>.env (via sage).

ARG APP_IMAGE_BASE=python:3.12-slim

# N'IMPORTE QUELLE IMAGE : rien n'est exécuté DANS l'image du fournisseur (pas de RUN, pas de script).
# Elle n'a besoin ni de shell, ni de Python, ni d'aucun outil : seulement du programme de l'agent.
# Tout ce qu'il faut ajouter est préparé dans l'étape 1 (alpine), puis simplement copié.

# --- Étape 1 : récupérer nono (version figée, empreinte vérifiée) et préparer les dossiers du bac à sable
FROM alpine:3.22 AS nono
ARG NONO_URL
ARG NONO_SHA256
RUN wget -q -O /tmp/nono.tar.gz "$NONO_URL" \
 && echo "$NONO_SHA256  /tmp/nono.tar.gz" | sha256sum -c - \
 && tar -xzf /tmp/nono.tar.gz -C /tmp nono \
 && chmod 755 /tmp/nono \
 && mkdir -p /ajout/app/data /ajout/audit

# --- Étape 2 : l'image du fournisseur + nono, sans rien y exécuter
FROM ${APP_IMAGE_BASE}
COPY --from=nono --chmod=755 /tmp/nono /usr/local/bin/nono
COPY --from=nono /ajout/ /
# (L'agent de test et l'outil de diagnostic ne sont PAS dans l'image de l'appli :
#  ils sont dans l'image de contrôle, cage/controle/Dockerfile.)
USER 0
# Journal de nono : ses avertissements et, ligne par ligne, chaque sortie autorisée ou refusée par son relais (hôte,
# port, raison ; jamais de clé ni de contenu). Écrit dans /audit, hors d'atteinte de l'agent : c'est la source du
# contrôle d'intégration (ce que l'agent tente hors de sa fiche). « warn » garde le niveau habituel pour le reste.
ENV RUST_LOG="warn,nono_proxy::audit=info"
# nono lance lui-même l'agent, avec le profil du bac à sable (monté en lecture seule par compose) :
# la commande de l'agent (APP_COMMANDE) vient après « -- ».
ENTRYPOINT ["/usr/local/bin/nono", "run", "--log-file", "/audit/agent-nono.log", "--profile", "/etc/nono/profile.json", "--"]
