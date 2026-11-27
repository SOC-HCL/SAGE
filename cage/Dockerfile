# syntax=docker/dockerfile:1
# Image de la cage — projet Hospital Agent Sandbox (HAS)
# = image de l'appli (APP_IMAGE_BASE) + nono + entrypoint qui lance l'appli SOUS nono.
# Toutes les valeurs viennent de /etc/has/has.conf et /etc/has/apps/<appli>.env (via has).

ARG APP_IMAGE_BASE=python:3.12-slim

# --- Étape 1 : récupérer nono, version figée, checksum vérifié
FROM alpine:3.20 AS nono
ARG NONO_URL
ARG NONO_SHA256
RUN wget -q -O /tmp/nono.tar.gz "$NONO_URL" \
 && echo "$NONO_SHA256  /tmp/nono.tar.gz" | sha256sum -c - \
 && tar -xzf /tmp/nono.tar.gz -C /tmp nono \
 && chmod 755 /tmp/nono

# --- Étape 2 : l'appli + nono
FROM ${APP_IMAGE_BASE}
COPY --from=nono /tmp/nono /usr/local/bin/nono
COPY entrypoint.sh /usr/local/bin/has-entrypoint.sh
# (L'agent de test et l'outil de diagnostic ne sont PAS dans l'image de l'appli :
#  ils sont dans l'image de contrôle, cage/controle/Dockerfile.)
USER 0
RUN chmod 755 /usr/local/bin/has-entrypoint.sh \
 && mkdir -p /app/data /audit

ENTRYPOINT ["/usr/local/bin/has-entrypoint.sh"]
