#!/bin/bash
set -euo pipefail
cd /opt/plugNmeet

CERT_DIR=/etc/letsencrypt/live/meet.zenleader.xyz-0001
mkdir -p /opt/plugNmeet/certs
cp -L "$CERT_DIR/fullchain.pem" /opt/plugNmeet/certs/fullchain.pem
cp -L "$CERT_DIR/privkey.pem" /opt/plugNmeet/certs/privkey.pem
chmod 644 /opt/plugNmeet/certs/fullchain.pem
chmod 600 /opt/plugNmeet/certs/privkey.pem

# Point livekit to certs inside /app (mounted as .)
python3 - <<'PY'
from pathlib import Path
p = Path("livekit.yaml")
text = p.read_text()
text = text.replace(
    "cert_file: /etc/letsencrypt/live/meet.zenleader.xyz-0001/fullchain.pem",
    "cert_file: /app/certs/fullchain.pem",
)
text = text.replace(
    "key_file: /etc/letsencrypt/live/meet.zenleader.xyz-0001/privkey.pem",
    "key_file: /app/certs/privkey.pem",
)
# Also handle any other leftover paths
import re
text = re.sub(r"cert_file: .+", "cert_file: /app/certs/fullchain.pem", text)
text = re.sub(r"key_file: .+", "key_file: /app/certs/privkey.pem", text)
p.write_text(text)
print(p.read_text().split("turn:")[1][:400])
PY

# Mount letsencrypt as well for safety
if ! grep -q "/etc/letsencrypt" docker-compose.yaml; then
  sed -i '/\/etc\/ssl\/certs\/:\/etc\/ssl\/certs\/:ro/a\      - /etc/letsencrypt:/etc/letsencrypt:ro' docker-compose.yaml
fi

# Fix nginx SSL path
sed -i "s|/etc/letsencrypt/live/meet.zenleader.xyz/|$CERT_DIR/|g" /etc/nginx/sites-available/plugnmeet
sed -i "s|/etc/letsencrypt/live/meet.zenleader.xyz-0001/|$CERT_DIR/|g" /etc/nginx/sites-available/plugnmeet
nginx -t && systemctl reload nginx

docker compose down
docker compose up -d
echo "waiting..."
for i in $(seq 1 60); do
  if ss -tln | grep -q ':7880 ' && ss -tln | grep -q ':8082 '; then
    echo UP_AT_$i
    break
  fi
  sleep 3
done

docker compose ps -a
echo '--- livekit ---'
docker compose logs --tail=30 livekit
echo '--- plugnmeet ---'
docker compose logs --tail=40 plugnmeet
curl -fsS -o /dev/null -w "pnm=%{http_code}\n" http://127.0.0.1:8082/healthCheck || true
curl -fsS -o /dev/null -w "java=%{http_code}\n" http://127.0.0.1:8080/actuator/health || true
systemctl reset-failed plugnmeet || true
systemctl start plugnmeet || docker compose up -d
echo DONE
