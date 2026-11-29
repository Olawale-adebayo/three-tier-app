FROM nginx:1.27-alpine

# Defaults suit docker-compose (Docker's embedded DNS is 127.0.0.11).
# On AWS ECS the task definition overrides NGINX_RESOLVER with the VPC DNS.
ENV BACKEND_HOST=backend \
    BACKEND_PORT=3000 \
    NGINX_RESOLVER=127.0.0.11

RUN rm /etc/nginx/conf.d/default.conf
COPY nginx.conf.template /etc/nginx/templates/default.conf.template
COPY src/ /usr/share/nginx/html/

EXPOSE 80

HEALTHCHECK --interval=30s --timeout=5s --retries=3 \
  CMD wget -qO- http://127.0.0.1/healthz || exit 1
