#!/usr/bin/env bash
# Shared helpers for the Multica native package scripts.
# Sourced by the numbered scripts; not meant to be executed directly.

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
ENV_FILE="$ROOT/conf/multica.env"
DATA_DIR="$ROOT/data"
PGDATA="$DATA_DIR/pgdata"
PG_BIN="$ROOT/pg/bin"
LOG_DIR="$ROOT/logs"
RUN_DIR="$ROOT/run"
BACKUP_DIR="$ROOT/backups"

# PostgreSQL must always resolve its own libssl/libicu/libxml2 first. Never
# copy these .so files into /usr/lib: that breaks the system's ssh/curl.
export LD_LIBRARY_PATH="$ROOT/pg/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"

if [ -x "$ROOT/node/bin/node" ]; then
  NODE_BIN="$ROOT/node/bin/node"
else
  NODE_BIN=$(command -v node || true)
fi

info() { printf '[multica] %s\n' "$*"; }
warn() { printf '[multica] WARNING: %s\n' "$*" >&2; }
die() {
  printf '[multica] ERROR: %s\n' "$*" >&2
  exit 1
}

is_root() { [ "$(id -u)" -eq 0 ]; }

require_non_root() {
  if is_root; then
    die "PostgreSQL refuses to run as root. Run this command as an unprivileged user (for example: useradd -r -m -d $ROOT multica && chown -R multica:multica $ROOT)."
  fi
}

generate_hex_secret() {
  if command -v openssl >/dev/null 2>&1; then
    openssl rand -hex 32
  elif [ -n "$NODE_BIN" ] && [ -x "$NODE_BIN" ]; then
    "$NODE_BIN" -e 'process.stdout.write(require("node:crypto").randomBytes(32).toString("hex"))'
  else
    die "cannot generate JWT_SECRET: install openssl or keep node/bin/node"
  fi
}

# Release archives leave JWT_SECRET as a placeholder on purpose: the asset is
# public, so a baked secret would be shared by every deployment. Generate a
# per-install value on first init/start.
ensure_jwt() {
  [ -f "$ENV_FILE" ] || return 0
  grep -q '^JWT_SECRET=__JWT_SECRET__$' "$ENV_FILE" || return 0
  local secret tmp
  secret=$(generate_hex_secret)
  tmp="$ENV_FILE.tmp.$$"
  sed "s|^JWT_SECRET=.*|JWT_SECRET=$secret|" "$ENV_FILE" >"$tmp"
  chmod 0600 "$tmp" 2>/dev/null || true
  mv -f "$tmp" "$ENV_FILE"
  info "generated a per-install JWT_SECRET in conf/multica.env"
}

load_env() {
  [ -f "$ENV_FILE" ] || die "missing $ENV_FILE"
  [ -r "$ENV_FILE" ] || die "cannot read $ENV_FILE; run: sudo chown -R $(id -un) \"$ROOT\""
  set -a
  # shellcheck disable=SC1090
  . "$ENV_FILE"
  set +a
  : "${PORT:=8080}"
  : "${FRONTEND_PORT:=3000}"
  : "${PG_PORT:=54329}"
  : "${PG_USER:=multica}"
  : "${PG_DB:=multica}"
  : "${REMOTE_API_URL:=http://127.0.0.1:$PORT}"
}

pg_running() {
  [ -x "$PG_BIN/pg_ctl" ] || return 1
  [ -s "$PGDATA/PG_VERSION" ] || return 1
  "$PG_BIN/pg_ctl" -D "$PGDATA" status >/dev/null 2>&1
}

# pg_running_port prints the port of the running postmaster. postmaster.pid
# line 4 is the port; line 1 is the pid.
pg_running_port() {
  [ -f "$PGDATA/postmaster.pid" ] || return 1
  sed -n '4p' "$PGDATA/postmaster.pid" 2>/dev/null | tr -d '[:space:]'
}

# Keep postgresql.conf in step with PG_PORT. A data directory created by an
# older package (which passed -p on the pg_ctl command line) can still say
# 5432 here, and pg_ctl without -p would then start on 5432 while
# DATABASE_URL still points at PG_PORT.
sync_pg_conf_port() {
  local conf="$PGDATA/postgresql.conf"
  [ -f "$conf" ] || return 0
  grep -q "^port = $PG_PORT$" "$conf" && return 0
  if grep -q '^port = ' "$conf"; then
    sed -i "s/^port = .*/port = $PG_PORT/" "$conf"
  else
    printf '\nport = %s\n' "$PG_PORT" >>"$conf"
  fi
  info "postgresql.conf: port set to $PG_PORT"
}

# libpq silently defaults to 5432 when the DSN has no port, so a DATABASE_URL
# that lost its port migrates the system PostgreSQL instead of the packaged
# one. Fail before touching anything.
assert_dsn_port() {
  [ -n "${DATABASE_URL:-}" ] || die "DATABASE_URL is not set in conf/multica.env"
  local port
  port=$(printf '%s\n' "$DATABASE_URL" | sed -n 's#^[^:]*://[^/]*:\([0-9][0-9]*\)/.*#\1#p')
  if [ -z "$port" ]; then
    die "DATABASE_URL has no explicit port, so libpq would default to 5432 instead of the packaged PostgreSQL on $PG_PORT; write 127.0.0.1:$PG_PORT in conf/multica.env"
  fi
  [ "$port" = "$PG_PORT" ] || die "DATABASE_URL points at port $port but the packaged PostgreSQL runs on PG_PORT=$PG_PORT; fix conf/multica.env before starting"
}

pid_of() {
  local file=$1
  [ -f "$file" ] || return 1
  local pid
  pid=$(cat "$file" 2>/dev/null || true)
  case "$pid" in
    '' | *[!0-9]*) return 1 ;;
  esac
  kill -0 "$pid" 2>/dev/null || return 1
  printf '%s\n' "$pid"
}

http_ok() {
  local url=$1
  if command -v curl >/dev/null 2>&1; then
    curl -fsSL -m 5 -o /dev/null "$url" >/dev/null 2>&1
  elif [ -n "$NODE_BIN" ]; then
    "$NODE_BIN" -e 'fetch(process.argv[1]).then(r=>process.exit(r.ok?0:1)).catch(()=>process.exit(1))' "$url" >/dev/null 2>&1
  else
    return 1
  fi
}

http_body() {
  local url=$1
  if command -v curl >/dev/null 2>&1; then
    curl -fsS -m 5 "$url" 2>/dev/null
  elif [ -n "$NODE_BIN" ]; then
    "$NODE_BIN" -e 'fetch(process.argv[1]).then(r=>r.text()).then(t=>process.stdout.write(t)).catch(()=>process.exit(1))' "$url"
  fi
}

wait_http() {
  local url=$1
  local timeout=${2:-60}
  local i=0
  while [ "$i" -lt "$timeout" ]; do
    if http_ok "$url"; then
      return 0
    fi
    i=$((i + 1))
    sleep 1
  done
  return 1
}

stop_pidfile() {
  local file=$1
  local name=$2
  local pid
  if ! pid=$(pid_of "$file"); then
    rm -f "$file"
    return 0
  fi
  info "stopping $name (pid $pid)"
  kill -TERM "$pid" 2>/dev/null || true
  local i=0
  while kill -0 "$pid" 2>/dev/null && [ "$i" -lt 30 ]; do
    i=$((i + 1))
    sleep 1
  done
  if kill -0 "$pid" 2>/dev/null; then
    warn "$name did not exit in 30s, sending SIGKILL"
    kill -KILL "$pid" 2>/dev/null || true
  fi
  rm -f "$file"
}

show_log_tail() {
  local file=$1
  [ -f "$file" ] || return 0
  warn "last lines of $file:"
  tail -n 20 "$file" >&2 || true
}
