#!/bin/bash
set -euo pipefail
export NEEDRESTART_MODE=a
export DEBIAN_FRONTEND=noninteractive
exec > >(tee -a /tmp/pnm-step2.log) 2>&1

WORK_DIR=/opt/plugNmeet
CONFIG_DOWNLOAD_URL="https://raw.githubusercontent.com/mynaparrot/plugNmeet-install/main/install-files"
CLIENT_DOWNLOAD_URL="https://github.com/mynaparrot/plugNmeet-client/releases/latest/download/client.zip"
SQL_DUMP_DOWNLOAD_URL="https://raw.githubusercontent.com/mynaparrot/plugNmeet-server/main/sql_dump/install.sql"
PNM_API_PORT=8082
REDIS_DB=2
PLUG_N_MEET_SERVER_DOMAIN=meet.zenleader.xyz
TURN_SERVER_DOMAIN=turn.zenleader.xyz
EMAIL_ADDRESS=tienhuynhn4504@gmail.com

random_key() { openssl rand -base64 48 | tr -dc A-Za-z0-9 | head -c "$1"; return 0; }

echo "==> Ensure old meet containers gone"
for c in zenleader-gateway zenleader-meet zenleader-livekit zenleader-nats; do
  docker rm -f "$c" 2>/dev/null || true
done
cd /home/dev/zen-leader
sudo -u dev docker compose up -d postgres redis java-backend || true

echo "==> MariaDB schema/user"
wget -q "$SQL_DUMP_DOWNLOAD_URL" -O /tmp/pnm.sql
mariadb -u root < /tmp/pnm.sql || true
PASS=$(random_key 36)
mariadb -u root -e "CREATE DATABASE IF NOT EXISTS plugnmeet;"
mariadb -u root -e "CREATE USER IF NOT EXISTS 'plugnmeet'@'localhost' IDENTIFIED BY '${PASS}';" || \
  mariadb -u root -e "CREATE USER 'plugnmeet'@'localhost' IDENTIFIED BY '${PASS}';" || true
mariadb -u root -e "ALTER USER 'plugnmeet'@'localhost' IDENTIFIED BY '${PASS}'; GRANT ALL PRIVILEGES ON plugnmeet.* TO 'plugnmeet'@'localhost'; FLUSH PRIVILEGES;"
DB_PLUGNMEET_PASSWORD="$PASS"
echo "DB password set"

echo "==> Prepare ${WORK_DIR}"
mkdir -p "$WORK_DIR"
cd "$WORK_DIR"
PUBLIC_IP=$(curl -4 -s https://ipv4.icanhazip.com)
MACHINE_IP=$(ip -4 route get 8.8.8.8 | awk '{print $7; exit}')
echo "PUBLIC_IP=$PUBLIC_IP MACHINE_IP=$MACHINE_IP"

for f in config.yaml livekit.yaml ingress.yaml sip.yaml docker-compose.yaml nats-server.conf; do
  wget -q "${CONFIG_DOWNLOAD_URL}/$f" -O "$f"
done

OUTPUT=$(docker run --rm natsio/nats-box:latest nsc generate nkey --account)
mapfile -t account < <(printf '%b\n' "$OUTPUT")
NATS_CALLOUT_PUBLIC_KEY=$(echo "${account[1]}" | tr -d '\r')
NATS_CALLOUT_PRIVATE_KEY=$(echo "${account[0]}" | tr -d '\r')
OUTPUT=$(docker run --rm natsio/nats-box:latest nsc generate nkey --user)
mapfile -t user < <(printf '%b\n' "$OUTPUT")
NATS_NKEY_PUBLIC_KEY=$(echo "${user[1]}" | tr -d '\r')
NATS_NKEY_PRIVATE_KEY=$(echo "${user[0]}" | tr -d '\r')
OUTPUT=$(docker run --rm natsio/nats-box:latest nsc generate nkey --curve)
mapfile -t curve < <(printf '%b\n' "$OUTPUT")
NATS_XKEY_PUBLIC_KEY=$(echo "${curve[1]}" | tr -d '\r')
NATS_XKEY_PRIVATE_KEY=$(echo "${curve[0]}" | tr -d '\r')
NATS_ACCOUNT=PNM

sed -i "s|_NATS_ACCOUNT_|${NATS_ACCOUNT}|g" nats-server.conf
sed -i "s|_NATS_NKEY_PUBLIC_KEY_|${NATS_NKEY_PUBLIC_KEY}|g" nats-server.conf
sed -i "s|_NATS_CALLOUT_PUBLIC_KEY_|${NATS_CALLOUT_PUBLIC_KEY}|g" nats-server.conf
sed -i "s|_NATS_CALLOUT_XKEY_PUBLIC_KEY_|${NATS_XKEY_PUBLIC_KEY}|g" nats-server.conf

LIVEKIT_API_KEY=API$(random_key 11)
LIVEKIT_SECRET=$(random_key 36)
PLUG_N_MEET_API_KEY=API$(random_key 11)
PLUG_N_MEET_SECRET=$(random_key 36)

sed -i "s|PUBLIC_IP|${PUBLIC_IP}|g" docker-compose.yaml
# disable sip service via profiles
sed -i 's/^  livekit-sip:/  livekit-sip:\n    profiles: ["sip"]/' docker-compose.yaml

sed -i "s|LIVEKIT_API_KEY|${LIVEKIT_API_KEY}|g" livekit.yaml
sed -i "s|LIVEKIT_SECRET|${LIVEKIT_SECRET}|g" livekit.yaml
sed -i "s|TURN_SERVER_DOMAIN|${TURN_SERVER_DOMAIN}|g" livekit.yaml
sed -i "s|PLUG_N_MEET_SERVER_DOMAIN|${PLUG_N_MEET_SERVER_DOMAIN}|g" livekit.yaml
sed -i "s|db: 0|db: ${REDIS_DB}|g" livekit.yaml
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

python3 - <<PY
from pathlib import Path
p = Path("config.yaml")
lines = p.read_text().splitlines()
out=[]; in_client=False; in_proxy=False; in_redis=False
for line in lines:
    if line.startswith("client:"): in_client=True
    elif in_client and line and not line[0].isspace() and not line.startswith("#"): in_client=False
    if line.strip().startswith("proxy_conf:"): in_proxy=True
    elif in_proxy and line and not line[0].isspace(): in_proxy=False
    if line.startswith("redis_info:"): in_redis=True
    elif in_redis and line and not line[0].isspace(): in_redis=False
    if in_client and line.strip().startswith("port:"): line=f"  port: {8082}"
    if in_proxy and line.strip().startswith("enabled:"): line="    enabled: true"
    if in_redis and line.strip().startswith("db:"): line=f"  db: {2}"
    out.append(line)
p.write_text("\n".join(out)+"\n")
PY
sed -i "s|localhost:8080|localhost:${PNM_API_PORT}|g" docker-compose.yaml

mkdir -p etherpad
wget -q "${CONFIG_DOWNLOAD_URL}/settings.json" -O etherpad/settings.json
ETHERPAD_SECRET=$(random_key 40)
sed -i "s|ETHERPAD_SECRET|${ETHERPAD_SECRET}|g" config.yaml
sed -i "s|ETHERPAD_SERVER_DOMAIN|https://${PLUG_N_MEET_SERVER_DOMAIN}/etherpad|g" config.yaml
sed -i "s|ETHERPAD_SECRET|${ETHERPAD_SECRET}|g" etherpad/settings.json
sed -i "s|ETHERPAD_SERVER_DOMAIN|https://${PLUG_N_MEET_SERVER_DOMAIN}|g" etherpad/settings.json

echo "==> Download client"
wget -q "$CLIENT_DOWNLOAD_URL" -O client.zip
rm -rf client
unzip -q client.zip
cp client/dist/assets/config_sample.js client/dist/assets/config.js
sed -i "s|serverUrl.*|serverUrl: 'https://${PLUG_N_MEET_SERVER_DOMAIN}',|g" client/dist/assets/config.js
rm -f client.zip

apt-get install -y --no-install-recommends fonts-noto fonts-liberation fonts-dejavu fontconfig || true

wget -q "${CONFIG_DOWNLOAD_URL}/plugnmeet.service" -O /etc/systemd/system/plugnmeet.service
systemctl daemon-reload
systemctl enable plugnmeet

cat > "${WORK_DIR}/.zenleader-credentials.env" <<EOF
PLUG_N_MEET_SERVER_DOMAIN=${PLUG_N_MEET_SERVER_DOMAIN}
TURN_SERVER_DOMAIN=${TURN_SERVER_DOMAIN}
PLUG_N_MEET_API_KEY=${PLUG_N_MEET_API_KEY}
PLUG_N_MEET_SECRET=${PLUG_N_MEET_SECRET}
LIVEKIT_API_KEY=${LIVEKIT_API_KEY}
LIVEKIT_SECRET=${LIVEKIT_SECRET}
PNM_API_PORT=${PNM_API_PORT}
PUBLIC_IP=${PUBLIC_IP}
DB_PLUGNMEET_PASSWORD=${DB_PLUGNMEET_PASSWORD}
EOF
chmod 600 "${WORK_DIR}/.zenleader-credentials.env"

echo "==> Nginx site"
cat >/etc/nginx/sites-available/plugnmeet <<EOF
map \$http_upgrade \$connection_upgrade {
    default upgrade;
    ''      close;
}
server {
    listen 80;
    listen [::]:80;
    server_name ${PLUG_N_MEET_SERVER_DOMAIN} ${TURN_SERVER_DOMAIN};
    location ^~ /.well-known/acme-challenge/ { root /var/www/html; }
    location / { return 301 https://\$host\$request_uri; }
}
server {
    listen 443 ssl http2;
    listen [::]:443 ssl http2;
    server_name ${PLUG_N_MEET_SERVER_DOMAIN};
    client_max_body_size 100m;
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
        proxy_buffering off; proxy_read_timeout 1d; proxy_send_timeout 1d;
    }
    location /ws {
        proxy_pass http://127.0.0.1:8222;
        proxy_http_version 1.1;
        proxy_set_header Upgrade \$http_upgrade;
        proxy_set_header Connection \$connection_upgrade;
        proxy_set_header Host \$host;
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header X-Forwarded-Proto \$scheme;
        proxy_buffering off; proxy_read_timeout 1d; proxy_send_timeout 1d;
    }
    location /etherpad/ {
        proxy_pass http://127.0.0.1:9001/;
        proxy_http_version 1.1;
        proxy_set_header Host \$host;
        proxy_set_header X-Real-IP \$remote_addr;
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
        proxy_read_timeout 300s; proxy_send_timeout 300s;
    }
}
EOF
ln -sfn /etc/nginx/sites-available/plugnmeet /etc/nginx/sites-enabled/plugnmeet
mkdir -p /var/www/html /etc/letsencrypt/live/${PLUG_N_MEET_SERVER_DOMAIN}
if [[ ! -f /etc/letsencrypt/live/${PLUG_N_MEET_SERVER_DOMAIN}/fullchain.pem ]]; then
  openssl req -x509 -nodes -newkey rsa:2048 -days 1 \
    -keyout /etc/letsencrypt/live/${PLUG_N_MEET_SERVER_DOMAIN}/privkey.pem \
    -out /etc/letsencrypt/live/${PLUG_N_MEET_SERVER_DOMAIN}/fullchain.pem \
    -subj "/CN=${PLUG_N_MEET_SERVER_DOMAIN}"
fi
nginx -t
systemctl reload nginx

apt-get install -y certbot python3-certbot-nginx || true
certbot --nginx -d "${PLUG_N_MEET_SERVER_DOMAIN}" -d "${TURN_SERVER_DOMAIN}" \
  --non-interactive --agree-tos -m "${EMAIL_ADDRESS}" --redirect || \
certbot certonly --webroot -w /var/www/html -d "${PLUG_N_MEET_SERVER_DOMAIN}" -d "${TURN_SERVER_DOMAIN}" \
  --non-interactive --agree-tos -m "${EMAIL_ADDRESS}" || true

TURN_CERT="/etc/letsencrypt/live/${PLUG_N_MEET_SERVER_DOMAIN}/fullchain.pem"
TURN_KEY="/etc/letsencrypt/live/${PLUG_N_MEET_SERVER_DOMAIN}/privkey.pem"
if [[ -f "$TURN_CERT" ]] && ! grep -q cert_file livekit.yaml; then
  sed -i "/domain: ${TURN_SERVER_DOMAIN}/a\\  cert_file: ${TURN_CERT}\\n  key_file: ${TURN_KEY}" livekit.yaml
fi

echo "==> Start plugnmeet"
systemctl restart plugnmeet
for i in $(seq 1 90); do
  if ss -tln | grep -q ":${PNM_API_PORT} " && ss -tln | grep -q ":7880 "; then
    echo "services up after ${i} checks"
    break
  fi
  sleep 2
done

echo "==> Health"
curl -fsS -o /dev/null -w "java=%{http_code}\n" http://127.0.0.1:8080/actuator/health || echo java=WARN
curl -fsS -o /dev/null -w "pnm=%{http_code}\n" "http://127.0.0.1:${PNM_API_PORT}/healthCheck" || echo pnm=WARN
docker ps --format '{{.Names}} {{.Status}}'
systemctl is-active plugnmeet || true
cat "${WORK_DIR}/.zenleader-credentials.env"
echo "DONE_OK"
