# Build context esperado:
#   Dockerfile, nginx.conf, styles/              <- deste diretório do repo
#   tiles/dhn-guanabara/{z}/{x}/{y}.png          <- mosaico antigo (mantido p/ compat offline)
#   tiles/charts/{chart_id}/{z}/{x}/{y}.png      <- cartas individuais (gerado por process-dhn-charts.ps1)
#   charts-manifest.json                          <- manifesto (gerado pelo mesmo script)
FROM nginx:1.27-alpine

ARG TILES_HOST
ARG BASIC_AUTH_USER
ARG BASIC_AUTH_PASS

RUN apk add --no-cache apache2-utils \
    && htpasswd -cb /etc/nginx/.htpasswd "${BASIC_AUTH_USER}" "${BASIC_AUTH_PASS}"

COPY nginx.conf /etc/nginx/conf.d/default.conf
COPY styles/seamark.json /usr/share/nginx/html/styles/seamark.json
COPY styles/dhn-guanabara.json.template /tmp/dhn-guanabara.json.template

# Mosaico antigo (backward compat para offline)
COPY tiles/dhn-guanabara /usr/share/nginx/html/tiles/dhn-guanabara

# Cartas individuais + manifesto
COPY tiles/charts /usr/share/nginx/html/tiles/charts
COPY charts-manifest.json /usr/share/nginx/html/charts-manifest.json

RUN mkdir -p /usr/share/nginx/html/styles \
    && sed "s#__TILES_HOST__#${TILES_HOST}#g" /tmp/dhn-guanabara.json.template > /usr/share/nginx/html/styles/dhn-guanabara.json \
    && rm /tmp/dhn-guanabara.json.template
