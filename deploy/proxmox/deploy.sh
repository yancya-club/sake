#!/usr/bin/env bash
set -euo pipefail

# Routine deployment update script inside LXC 107 (run as root)
APP_USER="sake"
APP_DIR="/opt/sake"
ENV_FILE="/etc/sake-cellar/env"

export LANG=C.UTF-8
export LC_ALL=C.UTF-8

su - "$APP_USER" -c "
  set -euo pipefail
  export LANG=C.UTF-8 LC_ALL=C.UTF-8
  export PATH=\"\$HOME/.local/bin:\$HOME/.local/share/mise/shims:\$PATH\"
  cd '${APP_DIR}'
  git pull --ff-only
  bundle install --jobs 4
  set -a
  source '${ENV_FILE}'
  set +a
  SKIP_SEEDS=1 ./bin/setup
"

cp "${APP_DIR}/deploy/proxmox/sake-cellar.service" /etc/systemd/system/sake-cellar.service
systemctl daemon-reload
systemctl restart sake-cellar.service
for _ in $(seq 1 20); do
  if curl -sf http://127.0.0.1:9292/healthz; then
    echo ""
    exit 0
  fi
  sleep 0.5
done
echo "ERROR: sake-cellar healthz did not become ready" >&2
exit 1
