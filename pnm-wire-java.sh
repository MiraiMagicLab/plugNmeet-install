#!/bin/bash
set -euo pipefail
exec > >(tee -a /tmp/pnm-wire-java.log) 2>&1

source /opt/plugNmeet/.zenleader-credentials.env

ENV_FILE=/home/dev/zen-leader/.env
cp -a "$ENV_FILE" "${ENV_FILE}.bak.$(date +%Y%m%d%H%M%S)"

# Update meet endpoint to PlugNMeet (keep other vars)
python3 - <<PY
from pathlib import Path
p = Path("/home/dev/zen-leader/.env")
text = p.read_text()
replacements = {
    "MEET_SERVICE_URL": "https://meet.zenleader.xyz",
    "MEET_API_KEY": "${PLUG_N_MEET_API_KEY}",
    "MEET_API_SECRET": "${PLUG_N_MEET_SECRET}",
    "DOMAIN_MEET": "meet.zenleader.xyz",
}
lines = []
seen = set()
for line in text.splitlines():
    if not line or line.lstrip().startswith("#") or "=" not in line:
        lines.append(line)
        continue
    key, _, val = line.partition("=")
    key = key.strip()
    if key in replacements:
        lines.append(f"{key}={replacements[key]}")
        seen.add(key)
    else:
        lines.append(line)
for k,v in replacements.items():
    if k not in seen:
        lines.append(f"{k}={v}")
p.write_text("\n".join(lines) + "\n")
print("updated keys:", sorted(replacements))
PY
chown dev:dev "$ENV_FILE"

# Show meet-related keys (masked secret partially)
grep -E '^(MEET_|DOMAIN_MEET)' "$ENV_FILE" | sed -E 's/(SECRET=).*/\1***/'

cd /home/dev/zen-leader
sudo -u dev docker compose up -d java-backend
sleep 8
sudo -u dev docker compose ps java-backend
curl -fsS -o /dev/null -w "java=%{http_code}\n" http://127.0.0.1:8080/actuator/health || \
  curl -fsS -o /dev/null -w "java_root=%{http_code}\n" http://127.0.0.1:8080/ || true

# Test PlugNMeet create room via HMAC like Java client
ROOM="zen_test_$(date +%s)"
BODY=$(python3 - <<PY
import json
print(json.dumps({
  "room_id": "$ROOM",
  "empty_timeout": 60,
  "metadata": {
    "room_title": "ZenLeader Test",
    "welcome_message": "Welcome",
    "room_features": {
      "allow_webcams": True,
      "mute_on_start": False,
      "allow_screen_share": True,
      "allow_rtmp": True,
      "admin_only_webcams": False,
      "allow_view_other_webcams": True,
      "allow_view_other_users_list": True,
      "room_duration": 0,
      "enable_analytics": True
    }
  }
}))
PY
)
SIG=$(printf '%s' "$BODY" | openssl dgst -sha256 -hmac "$PLUG_N_MEET_SECRET" | awk '{print $2}')
echo "Testing create room $ROOM"
curl -sS -X POST "http://127.0.0.1:8082/auth/room/create" \
  -H "Content-Type: application/json" \
  -H "API-KEY: $PLUG_N_MEET_API_KEY" \
  -H "HASH-SIGNATURE: $SIG" \
  -d "$BODY" || true
echo

# HTTPS check
curl -fsS -o /dev/null -w "https_meet=%{http_code}\n" https://meet.zenleader.xyz/healthCheck || echo https_meet=FAIL
curl -fsS -o /dev/null -w "https_login=%{http_code}\n" https://meet.zenleader.xyz/login.html || echo https_login=FAIL

# Ensure compose managed by systemd optionally
systemctl reset-failed plugnmeet || true
# Prefer docker compose detached managed manually for now; patch unit to not fight
cat >/etc/systemd/system/plugnmeet.service <<'EOF'
[Unit]
Description=plugNmeet service
Requires=docker.service
After=docker.service remote-fs.target

[Service]
Type=oneshot
RemainAfterExit=yes
WorkingDirectory=/opt/plugNmeet
ExecStart=/usr/bin/docker compose up -d
ExecStop=/usr/bin/docker compose down
TimeoutStartSec=180s

[Install]
WantedBy=multi-user.target
EOF
systemctl daemon-reload
systemctl enable plugnmeet
systemctl start plugnmeet || true
systemctl is-active plugnmeet || true

echo WIRE_DONE
cat /opt/plugNmeet/.zenleader-credentials.env
