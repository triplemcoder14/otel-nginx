MAINTAINER: <Muutassim-Mukhtar>
# syntax=docker/dockerfile:1.4

########################
# 1) React build
########################
FROM node:lts AS deps
WORKDIR /app
COPY package.json package-lock.json ./
RUN --mount=type=cache,target=/root/.npm \
    npm ci || (echo "[warn] lockfile not in sync; falling back to npm install" && npm install)

FROM deps AS build
WORKDIR /app
COPY . .
ENV CI=true
RUN --mount=type=cache,target=/root/.npm npm run build

########################
# 2) nginx + otel webserver SDK
########################
FROM nginx:1.26.0

RUN apt-get update && apt-get install -y --no-install-recommends \
      ca-certificates curl tar bash \
  && rm -rf /var/lib/apt/lists/*

ENV OTEL_SDK_VER=webserver%2Fv1.1.0
ENV OTEL_SDK_FILE=opentelemetry-webserver-sdk-x64-linux.tgz
WORKDIR /opt
RUN curl -fsSL "https://github.com/open-telemetry/opentelemetry-cpp-contrib/releases/download/${OTEL_SDK_VER}/${OTEL_SDK_FILE}" -o "${OTEL_SDK_FILE}" \
  && tar -xzf "${OTEL_SDK_FILE}" \
  && rm -f "${OTEL_SDK_FILE}" \
  && cd /opt/opentelemetry-webserver-sdk \
  && bash ./install.sh


ENV LD_LIBRARY_PATH="/opt/opentelemetry-webserver-sdk/sdk_lib/lib:${LD_LIBRARY_PATH}"
RUN sed -i '1iload_module /opt/opentelemetry-webserver-sdk/WebServerModule/Nginx/1.26.0/ngx_http_opentelemetry_module.so;' /etc/nginx/nginx.conf

# otel config (inside http{} via conf.d)
RUN <<'EOF'
cat >/etc/nginx/conf.d/10-opentelemetry_module.conf <<'EOC'
NginxModuleEnabled ON;
# Exporter: OTLP over HTTP
NginxModuleOtelSpanExporter otlphttp;
NginxModuleOtelExporterEndpoint http://localhost:8200/v1/traces;

# Identity
NginxModuleServiceName <servicename>;
NginxModuleServiceNamespace <namespace>;
NginxModuleServiceInstanceId $hostname;

# Extras
NginxModuleResolveBackends ON;
 NginxModuleTrustIncomingSpans ON;   # optional if you want to continue inbound traces
 NginxModuleTraceAsError ON;         # noisy; use only for quick debugging
# OpenTelemetry Webserver SDK config for NGINX
NginxModuleEnabled ON;
EOC
EOF

# your site config
COPY --from=build /app/.nginx/nginx.conf /etc/nginx/conf.d/default.conf

WORKDIR /usr/share/nginx/html
RUN rm -rf ./*
COPY --from=build /app/build .

ENV OTEL_RESOURCE_ATTRIBUTES="deployment.environment=<service_name>,region=ng-lagos,service.version=2.0.0"

EXPOSE 80
ENTRYPOINT ["nginx", "-g", "daemon off;"]