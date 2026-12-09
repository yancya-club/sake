#!/usr/bin/env bash
set -euo pipefail

# Idempotent provisioning script for Proxmox LXC 107 (Ubuntu 24.04)
# Installs: PostgreSQL 18 (127.0.0.1 only), Ruby 4.0 (via mise), yancya-club/sake,
#           sake-cellar.service (127.0.0.1:9292), and cloudflared.
#
# Usage (as root inside LXC 107):
#   bash provision-lxc.sh

APP_USER="sake"
APP_DIR="/opt/sake"
ENV_DIR="/etc/sake-cellar"
ENV_FILE="${ENV_DIR}/env"
REPO_URL="${SAKE_REPO_URL:-https://github.com/yancya-club/sake.git}"
RUBY_VERSION="${SAKE_RUBY_VERSION:-4.0.10}"

if [ "$(id -u)" -ne 0 ]; then
  echo "Please run as root inside LXC 107." >&2
  exit 1
fi

export DEBIAN_FRONTEND=noninteractive
export LANG=C.UTF-8
export LC_ALL=C.UTF-8

echo "==> 1. Installing base packages & official PGDG / Cloudflare apt repos..."
apt-get update -qq
apt-get install -y --no-install-recommends \
  ca-certificates curl gnupg lsb-release git build-essential pkg-config \
  libssl-dev libyaml-dev zlib1g-dev libffi-dev libreadline-dev

install -d -m 0755 /usr/share/keyrings

if [ ! -f /etc/apt/sources.list.d/pgdg.list ]; then
  curl -fsSL https://www.postgresql.org/media/keys/ACCC4CF8.asc \
    | gpg --dearmor -o /usr/share/keyrings/postgresql.gpg
  echo "deb [signed-by=/usr/share/keyrings/postgresql.gpg] https://apt.postgresql.org/pub/repos/apt $(lsb_release -cs)-pgdg main" \
    > /etc/apt/sources.list.d/pgdg.list
fi

if [ ! -f /etc/apt/sources.list.d/cloudflared.list ]; then
  curl -fsSL https://pkg.cloudflare.com/cloudflare-main.gpg \
    | tee /usr/share/keyrings/cloudflare-main.gpg >/dev/null
  echo "deb [signed-by=/usr/share/keyrings/cloudflare-main.gpg] https://pkg.cloudflare.com/cloudflared any main" \
    > /etc/apt/sources.list.d/cloudflared.list
fi

apt-get update -qq
apt-get install -y --no-install-recommends postgresql-18 libpq-dev cloudflared

echo "==> 2. Configuring PostgreSQL 18 (localhost only)..."
PG_CONF="/etc/postgresql/18/main/postgresql.conf"
if grep -q "^#\?listen_addresses" "$PG_CONF"; then
  sed -i "s/^#\?listen_addresses.*/listen_addresses = 'localhost'/" "$PG_CONF"
else
  echo "listen_addresses = 'localhost'" >> "$PG_CONF"
fi
systemctl enable --now postgresql

echo "==> 3. Creating service user '${APP_USER}'..."
if ! id -u "$APP_USER" >/dev/null 2>&1; then
  useradd -m -s /bin/bash "$APP_USER"
fi

echo "==> 4. Preparing credentials & SQLQL 4-role database setup..."
install -d -m 0750 -o root -g "$APP_USER" "$ENV_DIR"

if [ ! -f "$ENV_FILE" ]; then
  MIGRATOR_PW=$(openssl rand -hex 24)
  READER_PW=$(openssl rand -hex 24)
  APP_PW=$(openssl rand -hex 24)
  ADMIN_TOKEN=$(openssl rand -hex 32)

  su - postgres -c "psql -v ON_ERROR_STOP=1" <<SQL
DO \$\$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'sqlql_migrator') THEN
    CREATE ROLE sqlql_migrator LOGIN PASSWORD '${MIGRATOR_PW}';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'sqlql_writer') THEN
    CREATE ROLE sqlql_writer NOLOGIN;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'sqlql_reader') THEN
    CREATE ROLE sqlql_reader LOGIN PASSWORD '${READER_PW}';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'sqlql_app') THEN
    CREATE ROLE sqlql_app LOGIN PASSWORD '${APP_PW}' IN ROLE sqlql_reader;
  END IF;
END \$\$;
GRANT sqlql_writer TO sqlql_migrator;
SQL

  if ! su - postgres -c "psql -tAc \"SELECT 1 FROM pg_database WHERE datname = 'sake'\"" | grep -q 1; then
    su - postgres -c "createdb -O sqlql_migrator sake"
  fi

  su - postgres -c "psql -d sake -v ON_ERROR_STOP=1" <<SQL
CREATE SCHEMA IF NOT EXISTS app AUTHORIZATION sqlql_migrator;
GRANT USAGE ON SCHEMA public, app TO sqlql_reader, sqlql_app, sqlql_writer;
GRANT CREATE ON SCHEMA public, app TO sqlql_migrator;
GRANT CREATE ON SCHEMA app TO sqlql_writer;
SQL

  cat > "$ENV_FILE" <<EOF
DATABASE_URL=postgres://sqlql_migrator:${MIGRATOR_PW}@127.0.0.1:5432/sake
SQLQL_READ_URL=postgres://sqlql_reader:${READER_PW}@127.0.0.1:5432/sake
SQLQL_WRITE_URL=postgres://sqlql_app:${APP_PW}@127.0.0.1:5432/sake
SAKE_ADMIN_TOKEN=${ADMIN_TOKEN}
SAKE_ADMIN_ACTOR=yancya
ALLOWED_ORIGINS=https://sake.yancya.club
SAKE_ENABLE_CDC=true
PORT=9292
PUMA_THREADS=4
EOF
  chown root:"$APP_USER" "$ENV_FILE"
  chmod 0640 "$ENV_FILE"

  echo ""
  echo "================================================================="
  echo " Generated SAKE_ADMIN_TOKEN (save this in your password manager):"
  echo "   ${ADMIN_TOKEN}"
  echo " (Stored in ${ENV_FILE})"
  echo "================================================================="
  echo ""
else
  echo "   ${ENV_FILE} already exists; keeping existing credentials."
fi

echo "==> 5. Installing mise & Ruby ${RUBY_VERSION} for user '${APP_USER}'..."
su - "$APP_USER" -c "
  set -euo pipefail
  if [ ! -x \"\$HOME/.local/bin/mise\" ]; then
    curl -fsSL https://mise.run | sh
  fi
  export PATH=\"\$HOME/.local/bin:\$HOME/.local/share/mise/shims:\$PATH\"
  mise use -g ruby@${RUBY_VERSION}
  ruby -v
"

echo "==> 6. Cloning / updating ${REPO_URL} into ${APP_DIR}..."
if [ ! -d "${APP_DIR}/.git" ]; then
  install -d -o "$APP_USER" -g "$APP_USER" "$APP_DIR"
  su - "$APP_USER" -c "git clone '${REPO_URL}' '${APP_DIR}'"
else
  su - "$APP_USER" -c "git -C '${APP_DIR}' pull --ff-only"
fi

echo "==> 7. Installing Ruby gems & running SQLQL migrate / sync / seed..."
su - "$APP_USER" -c "
  set -euo pipefail
  export LANG=C.UTF-8 LC_ALL=C.UTF-8
  export PATH=\"\$HOME/.local/bin:\$HOME/.local/share/mise/shims:\$PATH\"
  cd '${APP_DIR}'
  bundle config set --local without 'development test'
  bundle install --jobs 4
  set -a
  source '${ENV_FILE}'
  set +a
  ./bin/setup
"

echo "==> 8. Installing & starting sake-cellar.service..."
cp "${APP_DIR}/deploy/proxmox/sake-cellar.service" /etc/systemd/system/sake-cellar.service
systemctl daemon-reload
systemctl enable --now sake-cellar.service

echo "==> 9. Verifying local healthz..."
for i in $(seq 1 20); do
  if curl -sf http://127.0.0.1:9292/healthz; then
    echo ""
    break
  fi
  sleep 0.5
done

echo ""
echo "==> Provisioning complete!"
echo "Next step: connect Cloudflare Tunnel (from Cloudflare Zero Trust -> Networks -> Tunnels):"
echo "  cloudflared service install <CLOUDFLARE_TUNNEL_TOKEN>"
echo "Route Public Hostname: sake.yancya.club -> http://127.0.0.1:9292"
