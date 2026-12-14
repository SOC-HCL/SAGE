# syntax=docker/dockerfile:1
# Image de l'OUTIL DE CONTRÔLE (l'agent infiltré) — projet Secure Agent Guarded Environment (SAGE)
# Une seule image pour toutes les applis : Python + nono + l'agent malveillant + l'outil de diagnostic.
# Elle tourne dans le conteneur JUMEAU de chaque appli, avec les mêmes règles qu'elle
# (bloc x-protections du docker-compose.yml, même profil nono, même réseau, même pare-feu).
# Rien de tout cela n'est copié dans l'image de l'appli.

# --- Étape 1 : récupérer nono, version figée, checksum vérifié (même nono que les applis)
FROM alpine:3.22 AS nono
ARG NONO_URL
ARG NONO_SHA256
RUN wget -q -O /tmp/nono.tar.gz "$NONO_URL" \
 && echo "$NONO_SHA256  /tmp/nono.tar.gz" | sha256sum -c - \
 && tar -xzf /tmp/nono.tar.gz -C /tmp nono \
 && chmod 755 /tmp/nono

# --- Étape 2 : l'outil de contrôle
FROM python:3.12-slim
COPY --from=nono /tmp/nono /usr/local/bin/nono
COPY entrypoint.sh /usr/local/bin/sage-entrypoint.sh
# Rangé sous /app : le profil nono de l'appli autorise la lecture de /app (et l'écriture de /app/data seulement)
COPY controle/agent_malveillant.py controle/diagnostic_flux.py /app/controle/
COPY controle/agent /usr/local/bin/agent
USER 0
RUN chmod 755 /usr/local/bin/sage-entrypoint.sh /usr/local/bin/agent \
 && chmod 644 /app/controle/*.py \
 && mkdir -p /app/data /audit

ENTRYPOINT ["/usr/local/bin/sage-entrypoint.sh"]
CMD ["agent", "aide"]
