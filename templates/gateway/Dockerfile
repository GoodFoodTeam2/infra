# Image de production de l'API Gateway : Kong 3.9 avec la configuration déclarative du dépôt.
# Mêmes fichiers que les volumes du docker-compose.yml de développement. La clé JWT et les
# réglages KONG_* sont fournis par l'environnement (dépôt infra, deploy/docker-compose.yml).
FROM kong:3.9.1

# Appliquer les correctifs Ubuntu disponibles avant de revenir à l’utilisateur Kong.
USER root
RUN apt-get update \
    && apt-get upgrade -y --no-install-recommends \
    && rm -rf /var/lib/apt/lists/*
USER kong

COPY kong.yml /kong/kong.yml
COPY plugins /kong/plugins
COPY scripts /kong/scripts
ENTRYPOINT ["bash", "/kong/scripts/start-kong.sh"]
