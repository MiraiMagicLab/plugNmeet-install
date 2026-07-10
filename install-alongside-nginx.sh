#!/bin/bash
# Custom PlugNMeet install for Zen Leader VPS that ALREADY has Nginx + Java backend.
# - Keeps: zenleader-java, zenleader-db, zenleader-redis, Nginx (api.omniadly.com)
# - Stops: old NestJS meet stack (gateway, meet, livekit, nats)
# - Installs PlugNMeet under /opt/plugNmeet with API on :8082 (Java keeps :8080)
# - Uses Nginx (not HAProxy) for meet.zenleader.xyz TLS
#
# Usage (as root):
#   PLUG_N_MEET_SERVER_DOMAIN=meet.zenleader.xyz \
#   TURN_SERVER_DOMAIN=turn.zenleader.xyz \
#   EMAIL_ADDRESS=you@example.com \
#   bash install-alongside-nginx.sh

set -euo pipefail

WORK_DIR=/opt/plugNmeet
CONFIG_DOWNLOAD_URL="${CONFIG_DOWNLOAD_URL:-https://raw.githubusercontent.com/mynaparrot/plugNmeet-install/main/install-files}"
CLIENT_DOWNLOAD_URL="${CLIENT_DOWNLOAD_URL:-https://github.com/mynaparrot/plugNmeet-client/releases/latest/download/client.zip}"
SQL_DUMP_DOWNLOAD_URL="${SQL_DUMP_DOWNLOAD_URL:-https://raw.githubusercontent.com/mynaparrot/plugNmeet-server/main/sql_dump/install.sql}"
PNM_API_PORT="${PNM_API_PORT:-8082}"
REDIS_DB="${REDIS_DB:-2}"

PLUG_N_MEET_SERVER_DOMAIN="${PLUG_N_MEET_SERVER_DOMAIN:-meet.zenleader.xyz}"
TURN_SERVER_DOMAIN="${TURN_SERVER_DOMAIN:-turn.zenleader.xyz}"
EMAIL_ADDRESS="${EMAIL_ADDRESS:-tienhuynhn4504@gmail.com}"
RECORDER_INSTALL="${RECORDER_INSTALL:-n}"

random_key() {
  # Avoid SIGPIPE/pipefail failure from `tr | head` under `set -o pipefail`.
  openssl rand -base64 48 | tr -dc A-Za-z0-9 | head -c "$1"
  return 0
}

display_error() {
  echo "ERROR: $1" >&2
  exit 1
}

if [[ "${EUID}" -ne 0 ]]; then
  display_error "Run as root (sudo)."
fi

echo "==> Domains: meet=${PLUG_N_MEET_SERVER_DOMAIN} turn=${TURN_SERVER_DOMAIN}"
echo "==> PlugNMeet API port: ${PNM_API_PORT} (Java keeps 8080)"

apt-get update -y
apt-get install -y --no-install-recommends unzip curl wget ca-certificates dnsutils openssl

# ---------------------------------------------------------------------------
# 1) Stop old NestJS meet stack only (keep Java / Postgres / Redis)
# ---------------------------------------------------------------------------
echo "==> Stopping old meet containers (keep java/db/redis)..."
if [[ -f /home/dev/zen-leader/docker-compose.yml ]]; then
  cd /home/dev/zen-leader
  sudo -u dev docker compose stop gateway meet livekit nats 2>/dev/null || true
  sudo -u dev docker compose rm -f gateway meet livekit nats 2>/dev/null || true
fi
# Extra safety if containers still exist
for c in zenleader-gateway zenleader-meet zenleader-livekit zenleader-nats; do
  docker rm -f "$c" 2>/dev/null || true
done

# Ensure Java stack still up
cd /home/dev/zen-leader
sudo -u dev docker compose up -d postgres redis java-backend 2>/dev/null || true

# ---------------------------------------------------------------------------
# 2) MariaDB for PlugNMeet (Postgres remains for Java)
# ---------------------------------------------------------------------------
if ! command -v mariadb >/dev/null 2>&1 && ! command -v mysql >/dev/null 2>&1; then
  echo "==> Installing MariaDB..."
  curl -s https://mariadb.org/mariadb_release_signing_key.asc | gpg --dearmor -o /usr/share/keyrings/mariadb-keyring.gpg
  ARCH=$(dpkg --print-architecture)
  CODE_NAME=$(lsb_release -cs)
  echo "deb [arch=${ARCH} signed-by=/usr/share/keyrings/mariadb-keyring.gpg] https://dlm.mariadb.com/repo/mariadb-server/11.8/repo/debian ${CODE_NAME} main" \
    >/etc/apt/sources.list.d/mariadb.list
  apt-get update -y
  DEBIAN_FRONTEND=noninteractive apt-get install -y mariadb-client mariadb-common mariadb-server
  systemctl enable --now mariadb
fi

DB_CMD="mariadb"
command -v mariadb >/dev/null || DB_CMD="mysql"

wget -q "${SQL_DUMP_DOWNLOAD_URL}" -O /tmp/plugnmeet-install.sql
${DB_CMD} -u root </tmp/plugnmeet-install.sql || true
DB_PLUGNMEET_PASSWORD=$(random_key 36)
${DB_CMD} -u root -e "CREATE DATABASE IF NOT EXISTS plugnmeet; CREATE USER IF NOT EXISTS 'plugnmeet'@'localhost' IDENTIFIED BY '${DB_PLUGNMEET_PASSWORD}'; GRANT ALL ON plugnmeet.* TO 'plugnmeet'@'localhost'; FLUSH PRIVILEGES;"
# If CREATE USER IF NOT EXISTS unsupported, fallback:
${DB_CMD} -u root -e "GRANT ALL ON plugnmeet.* TO 'plugnmeet'@'localhost' IDENTIFIED BY '${DB_PLUGNMEET_PASSWORD}'; FLUSH PRIVILEGES;" 2>/dev/null || true
rm -f /tmp/plugnmeet-install.sql

# ---------------------------------------------------------------------------
# 3) Prepare /opt/plugNmeet
# ---------------------------------------------------------------------------
mkdir -p "${WORK_DIR}"
cd "${WORK_DIR}"

PUBLIC_IP=$(curl -4 -s https://ipv4.icanhazip.com || curl -4 -s http://ipv4.icanhazip.com)
MACHINE_IP=$(ip -4 route get 8.8.8.8 | awk '{print $7; exit}')
echo "==> PUBLIC_IP=${PUBLIC_IP} MACHINE_IP=${MACHINE_IP}"

wget -q "${CONFIG_DOWNLOAD_URL}/config.yaml" -O config.yaml
wget -q "${CONFIG_DOWNLOAD_URL}/livekit.yaml" -O livekit.yaml
wget -q "${CONFIG_DOWNLOAD_URL}/ingress.yaml" -O ingress.yaml
wget -q "${CONFIG_DOWNLOAD_URL}/sip.yaml" -O sip.yaml
wget -q "${CONFIG_DOWNLOAD_URL}/docker-compose.yaml" -O docker-compose.yaml
wget -q "${CONFIG_DOWNLOAD_URL}/nats-server.conf" -O nats-server.conf

# NATS keys
OUTPUT=$(docker run --rm natsio/nats-box:latest nsc generate nkey --account)
readarray -t account < <(printf '%b\n' "${OUTPUT}")
NATS_CALLOUT_PUBLIC_KEY=$(echo "${account[1]}" | tr -d '\r')
NATS_CALLOUT_PRIVATE_KEY=$(echo "${account[0]}" | tr -d '\r')
OUTPUT=$(docker run --rm natsio/nats-box:latest nsc generate nkey --user)
readarray -t user < <(printf '%b\n' "${OUTPUT}")
NATS_NKEY_PUBLIC_KEY=$(echo "${user[1]}" | tr -d '\r')
NATS_NKEY_PRIVATE_KEY=$(echo "${user[0]}" | tr -d '\r')
OUTPUT=$(docker run --rm natsio/nats-box:latest nsc generate nkey --curve)
readarray -t curve < <(printf '%b\n' "${OUTPUT}")
NATS_XKEY_PUBLIC_KEY=$(echo "${curve[1]}" | tr -d '\r')
NATS_XKEY_PRIVATE_KEY=$(echo "${curve[0]}" | tr -d '\r')
NATS_ACCOUNT="PNM"

sed -i "s|_NATS_ACCOUNT_|${NATS_ACCOUNT}|g" nats-server.conf
sed -i "s|_NATS_NKEY_PUBLIC_KEY_|${NATS_NKEY_PUBLIC_KEY}|g" nats-server.conf
sed -i "s|_NATS_CALLOUT_PUBLIC_KEY_|${NATS_CALLOUT_PUBLIC_KEY}|g" nats-server.conf
sed -i "s|_NATS_CALLOUT_XKEY_PUBLIC_KEY_|${NATS_XKEY_PUBLIC_KEY}|g" nats-server.conf

LIVEKIT_API_KEY=API$(random_key 11)
LIVEKIT_SECRET=$(random_key 36)
PLUG_N_MEET_API_KEY=API$(random_key 11)
PLUG_N_MEET_SECRET=$(random_key 36)

sed -i "s|PUBLIC_IP|${PUBLIC_IP}|g" docker-compose.yaml

# Disable SIP container (port 8090 / not needed yet) to reduce conflict surface
python3 - <<'PY'
from pathlib import Path
p = Path("docker-compose.yaml")
text = p.read_text()
# Comment out livekit-sip service block roughly by renaming to profile
text = text.replace("  livekit-sip:\n", "  livekit-sip:\n    profiles: [\"sip\"]\n")
p.write_text(text)
PY

sed -i "s|LIVEKIT_API_KEY|${LIVEKIT_API_KEY}|g" livekit.yaml
sed -i "s|LIVEKIT_SECRET|${LIVEKIT_SECRET}|g" livekit.yaml
sed -i "s|TURN_SERVER_DOMAIN|${TURN_SERVER_DOMAIN}|g" livekit.yaml
sed -i "s|PLUG_N_MEET_SERVER_DOMAIN|${PLUG_N_MEET_SERVER_DOMAIN}|g" livekit.yaml
# Use Redis DB 2 to avoid colliding with Java Redis usage on DB 0
sed -i "s|db: 0|db: ${REDIS_DB}|g" livekit.yaml
# Without HAProxy: LiveKit terminates TURN TLS itself on 5349
sed -i "s|external_tls: true|external_tls: false|g" livekit.yaml

sed -i "s|LIVEKIT_API_KEY|${LIVEKIT_API_KEY}|g" ingress.yaml
sed -i "s|LIVEKIT_SECRET|${LIVEKIT_SECRET}|g" ingress.yaml
sed -i "s|PLUG_N_MEET_SERVER_DOMAIN|${PLUG_N_MEET_SERVER_DOMAIN}|g" ingress.yaml

sed -i "s|LIVEKIT_API_KEY|${LIVEKIT_API_KEY}|g" sip.yaml
sed -i "s|LIVEKIT_SECRET|${LIVEKIT_SECRET}|g" sip.yaml
sed -i "s|PLUG_N_MEET_SERVER_DOMAIN|${PLUG_N_MEET_SERVER_DOMAIN}|g" sip.yaml

sed -i "s|NATS_ACCOUNT|${NATS_ACCOUNT}|g" config.yaml
sed -i "s|NATS_NKEY_PRIVATE_KEY|${NATS_NKEY_PRIVATE_KEY}|g" config.yaml
sed -i "s|NATS_CALLOUT_PRIVATE_KEY|${NATS_CALLOUT_PRIVATE_KEY}|g" config.yaml
sed -i "s|NATS_CALLOUT_XKEY_PRIVATE_KEY|${NATS_XKEY_PRIVATE_KEY}|g" config.yaml
sed -i "s|PLUG_N_MEET_SERVER_DOMAIN|${PLUG_N_MEET_SERVER_DOMAIN}|g" config.yaml
sed -i "s|LIVEKIT_API_KEY|${LIVEKIT_API_KEY}|g" config.yaml
sed -i "s|LIVEKIT_SECRET|${LIVEKIT_SECRET}|g" config.yaml
sed -i "s|PLUG_N_MEET_API_KEY|${PLUG_N_MEET_API_KEY}|g" config.yaml
sed -i "s|PLUG_N_MEET_SECRET|${PLUG_N_MEET_SECRET}|g" config.yaml
sed -i "s|DB_PLUGNMEET_PASSWORD|${DB_PLUGNMEET_PASSWORD}|g" config.yaml
# API port != Java 8080 + proxy_conf + redis db (precise edits)
python3 - <<PY
from pathlib import Path
p = Path("config.yaml")
lines = p.read_text().splitlines()
out = []
in_client = False
in_proxy = False
in_redis = False
for line in lines:
    if line.startswith("client:"):
        in_client = True
    elif in_client and line and not line.startswith(" ") and not line.startswith("\t") and not line.startswith("#"):
        in_client = False
    if line.strip().startswith("proxy_conf:"):
        in_proxy = True
    elif in_proxy and line and not line.startswith(" ") and not line.startswith("\t"):
        in_proxy = False
    if line.startswith("redis_info:"):
        in_redis = True
    elif in_redis and line and not line.startswith(" ") and not line.startswith("\t"):
        in_redis = False

    if in_client and line.strip().startswith("port:"):
        line = f"  port: {int('${PNM_API_PORT}')}"
    if in_proxy and line.strip().startswith("enabled:"):
        line = "    enabled: true"
    if in_redis and line.strip().startswith("db:"):
        line = f"  db: {int('${REDIS_DB}')}"
    out.append(line)
p.write_text("\n".join(out) + "\n")
PY

# Fix docker healthcheck for custom API port
sed -i "s|localhost:8080|localhost:${PNM_API_PORT}|g" docker-compose.yaml

# Etherpad
mkdir -p etherpad
wget -q "${CONFIG_DOWNLOAD_URL}/settings.json" -O etherpad/settings.json
ETHERPAD_SECRET=$(random_key 40)
sed -i "s|ETHERPAD_SECRET|${ETHERPAD_SECRET}|g" config.yaml
sed -i "s|ETHERPAD_SERVER_DOMAIN|https://${PLUG_N_MEET_SERVER_DOMAIN}/etherpad|g" config.yaml
sed -i "s|ETHERPAD_SECRET|${ETHERPAD_SECRET}|g" etherpad/settings.json
sed -i "s|ETHERPAD_SERVER_DOMAIN|https://${PLUG_N_MEET_SERVER_DOMAIN}|g" etherpad/settings.json

# Client
wget -q "${CLIENT_DOWNLOAD_URL}" -O client.zip
rm -rf client
unzip -q client.zip
cp client/dist/assets/config_sample.js client/dist/assets/config.js
sed -i "s|serverUrl.*|serverUrl: 'https://${PLUG_N_MEET_SERVER_DOMAIN}',|g" client/dist/assets/config.js
rm -f client.zip

# Fonts (best-effort)
apt-get install -y --no-install-recommends fonts-noto fonts-liberation fonts-dejavu fontconfig || true

# systemd
wget -q "${CONFIG_DOWNLOAD_URL}/plugnmeet.service" -O /etc/systemd/system/plugnmeet.service
systemctl daemon-reload
systemctl enable plugnmeet

# Persist credentials
cat > "${WORK_DIR}/.zenleader-credentials.env" <<EOF
PLUG_N_MEET_SERVER_DOMAIN=${PLUG_N_MEET_SERVER_DOMAIN}
TURN_SERVER_DOMAIN=${TURN_SERVER_DOMAIN}
PLUG_N_MEET_API_KEY=${PLUG_N_MEET_API_KEY}
PLUG_N_MEET_SECRET=${PLUG_N_MEET_SECRET}
LIVEKIT_API_KEY=${LIVEKIT_API_KEY}
LIVEKIT_SECRET=${LIVEKIT_SECRET}
PNM_API_PORT=${PNM_API_PORT}
PUBLIC_IP=${PUBLIC_IP}
EOF
chmod 600 "${WORK_DIR}/.zenleader-credentials.env"

# ---------------------------------------------------------------------------
# 4) Nginx site for meet (HTTP first for certbot)
# ---------------------------------------------------------------------------
cat >/etc/nginx/sites-available/plugnmeet <<EOF
map \$http_upgrade \$connection_upgrade {
    default upgrade;
    ''      close;
}

server {
    listen 80;
    listen [::]:80;
    server_name ${PLUG_N_MEET_SERVER_DOMAIN} ${TURN_SERVER_DOMAIN};

    location ^~ /.well-known/acme-challenge/ {
        root /var/www/html;
    }

    location / {
        return 301 https://\$host\$request_uri;
    }
}

server {
    listen 443 ssl http2;
    listen [::]:443 ssl http2;
    server_name ${PLUG_N_MEET_SERVER_DOMAIN};

    client_max_body_size 100m;

    # Certs filled by certbot; placeholders until then
    ssl_certificate     /etc/letsencrypt/live/${PLUG_N_MEET_SERVER_DOMAIN}/fullchain.pem;
    ssl_certificate_key /etc/letsencrypt/live/${PLUG_N_MEET_SERVER_DOMAIN}/privkey.pem;
    ssl_protocols TLSv1.2 TLSv1.3;

    location /livekit/ {
        proxy_pass http://127.0.0.1:7880/;
        proxy_http_version 1.1;
        proxy_set_header Host \$host;
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto \$scheme;
        proxy_set_header Upgrade \$http_upgrade;
        proxy_set_header Connection \$connection_upgrade;
        proxy_buffering off;
        proxy_read_timeout 1d;
        proxy_send_timeout 1d;
    }

    location /ws {
        proxy_pass http://127.0.0.1:8222;
        proxy_http_version 1.1;
        proxy_set_header Upgrade \$http_upgrade;
        proxy_set_header Connection \$connection_upgrade;
        proxy_set_header Host \$host;
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header X-Forwarded-Proto \$scheme;
        proxy_buffering off;
        proxy_read_timeout 1d;
        proxy_send_timeout 1d;
    }

    location /etherpad/ {
        proxy_pass http://127.0.0.1:9001/;
        proxy_http_version 1.1;
        proxy_set_header Host \$host;
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto \$scheme;
    }

    location /whip {
        proxy_pass http://127.0.0.1:8088;
        proxy_http_version 1.1;
        proxy_set_header Host \$host;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto \$scheme;
    }

    location / {
        proxy_pass http://127.0.0.1:${PNM_API_PORT};
        proxy_http_version 1.1;
        proxy_set_header Host \$host;
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto \$scheme;
        proxy_set_header Upgrade \$http_upgrade;
        proxy_set_header Connection \$connection_upgrade;
        proxy_read_timeout 300s;
        proxy_send_timeout 300s;
    }
}
EOF

ln -sfn /etc/nginx/sites-available/plugnmeet /etc/nginx/sites-enabled/plugnmeet

# Temporary self-signed so nginx -t passes before certbot
mkdir -p /etc/letsencrypt/live/${PLUG_N_MEET_SERVER_DOMAIN}
if [[ ! -f /etc/letsencrypt/live/${PLUG_N_MEET_SERVER_DOMAIN}/fullchain.pem ]]; then
  openssl req -x509 -nodes -newkey rsa:2048 -days 1 \
    -keyout /etc/letsencrypt/live/${PLUG_N_MEET_SERVER_DOMAIN}/privkey.pem \
    -out /etc/letsencrypt/live/${PLUG_N_MEET_SERVER_DOMAIN}/fullchain.pem \
    -subj "/CN=${PLUG_N_MEET_SERVER_DOMAIN}"
fi

nginx -t
systemctl reload nginx

# Real certs
if ! command -v certbot >/dev/null; then
  apt-get install -y certbot python3-certbot-nginx
fi
certbot --nginx -d "${PLUG_N_MEET_SERVER_DOMAIN}" -d "${TURN_SERVER_DOMAIN}" \
  --non-interactive --agree-tos -m "${EMAIL_ADDRESS}" --redirect || \
certbot certonly --webroot -w /var/www/html -d "${PLUG_N_MEET_SERVER_DOMAIN}" -d "${TURN_SERVER_DOMAIN}" \
  --non-interactive --agree-tos -m "${EMAIL_ADDRESS}"

# Point LiveKit TURN to Let's Encrypt certs if present
TURN_CERT="/etc/letsencrypt/live/${PLUG_N_MEET_SERVER_DOMAIN}/fullchain.pem"
TURN_KEY="/etc/letsencrypt/live/${PLUG_N_MEET_SERVER_DOMAIN}/privkey.pem"
if [[ -f "${TURN_CERT}" ]]; then
  if ! grep -q "cert_file:" livekit.yaml; then
    cat >> livekit.yaml <<EOF

# ZenLeader: TLS for TURN without HAProxy
# (cert paths injected below via sed if supported by image)
EOF
  fi
  # LiveKit turn cert fields
  python3 - <<PY
from pathlib import Path
p = Path("livekit.yaml")
text = p.read_text()
if "cert_file:" not in text:
    text = text.replace(
        "domain: ${TURN_SERVER_DOMAIN}",
        "domain: ${TURN_SERVER_DOMAIN}\n  cert_file: ${TURN_CERT}\n  key_file: ${TURN_KEY}",
    )
    p.write_text(text)
PY
fi

# ---------------------------------------------------------------------------
# 5) Start PlugNMeet stack
# ---------------------------------------------------------------------------
echo "==> Starting PlugNMeet docker compose..."
systemctl restart plugnmeet

echo "==> Waiting for services..."
for i in $(seq 1 60); do
  if ss -tln | grep -q ":${PNM_API_PORT} " && ss -tln | grep -q ":7880 "; then
    break
  fi
  sleep 2
done

# Verify Java still healthy
curl -fsS -o /dev/null -w "java_health=%{http_code}\n" http://127.0.0.1:8080/actuator/health || echo "java_health=WARN"
curl -fsS -o /dev/null -w "pnm_health=%{http_code}\n" "http://127.0.0.1:${PNM_API_PORT}/healthCheck" || echo "pnm_health=WARN"

echo
echo "============================================================"
echo "PlugNMeet installed alongside Nginx/Java"
echo "URL:      https://${PLUG_N_MEET_SERVER_DOMAIN}"
echo "Login:    https://${PLUG_N_MEET_SERVER_DOMAIN}/login.html"
echo "API KEY:  ${PLUG_N_MEET_API_KEY}"
echo "SECRET:   ${PLUG_N_MEET_SECRET}"
echo "API port: ${PNM_API_PORT}"
echo "Creds:    ${WORK_DIR}/.zenleader-credentials.env"
echo "============================================================"
echo "Next: point Java MEET_SERVICE_URL to https://${PLUG_N_MEET_SERVER_DOMAIN}"
echo "      and set MEET_API_KEY / MEET_API_SECRET to the values above."
