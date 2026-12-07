#!/usr/bin/env bash
# 初始化包内 PostgreSQL：initdb → 写端口/套接字配置 → 创建业务库。
# 幂等：已经初始化过会直接返回。
set -euo pipefail

. "$(dirname "$0")/_common.sh"
ensure_jwt
load_env
assert_dsn_port
require_non_root

[ -x "$PG_BIN/initdb" ] || die "missing $PG_BIN/initdb"

case "$PG_USER$PG_DB" in
  *[!A-Za-z0-9_]*) die "PG_USER/PG_DB may only contain letters, digits and underscore" ;;
esac
case "$DATA_DIR" in
  *"'"*) die "the package path must not contain a single quote" ;;
esac

mkdir -p "$DATA_DIR" "$LOG_DIR" "$RUN_DIR" "$ROOT/backups"
chmod 0755 "$DATA_DIR" "$LOG_DIR" "$RUN_DIR" "$ROOT/backups"

if [ -s "$PGDATA/PG_VERSION" ]; then
  sync_pg_conf_port
  info "PostgreSQL is already initialized at $PGDATA"
  exit 0
fi
if [ -d "$PGDATA" ] && [ -n "$(ls -A "$PGDATA" 2>/dev/null)" ]; then
  die "$PGDATA exists and is not empty; move it away or remove it before initializing"
fi

info "initializing PostgreSQL in $PGDATA"
init_ok=0
for loc in C.UTF-8 C.utf8 C; do
  rm -rf "$PGDATA"
  if "$PG_BIN/initdb" \
    -D "$PGDATA" \
    -U "$PG_USER" \
    --auth=trust \
    --encoding=UTF8 \
    --locale="$loc" \
    >"$LOG_DIR/initdb.log" 2>&1; then
    info "initdb locale: $loc"
    init_ok=1
    break
  fi
done
if [ "$init_ok" -ne 1 ]; then
  show_log_tail "$LOG_DIR/initdb.log"
  die "initdb failed"
fi

cat >>"$PGDATA/postgresql.conf" <<EOF

# --- multica native package ---
port = $PG_PORT
listen_addresses = '127.0.0.1'
unix_socket_directories = '$DATA_DIR'
max_connections = 200
EOF

info "creating database $PG_DB"
# The portable build has no createdb/psql. Single-user mode is the only
# offline way to run DDL before the server starts.
if ! printf 'CREATE DATABASE "%s" OWNER "%s";\n' "$PG_DB" "$PG_USER" |
  "$PG_BIN/postgres" --single -D "$PGDATA" postgres >>"$LOG_DIR/initdb.log" 2>&1; then
  show_log_tail "$LOG_DIR/initdb.log"
  die "failed to create database $PG_DB"
fi

chmod 0700 "$PGDATA" 2>/dev/null || true
info "initialization complete. Next: scripts/20-start.sh"
