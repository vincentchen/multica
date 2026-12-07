#!/usr/bin/env bash
# 启动 PostgreSQL → 执行迁移 → 启动 API → 启动 Web。
# 幂等：已在运行的组件会跳过。
set -euo pipefail

. "$(dirname "$0")/_common.sh"
ensure_jwt
load_env
assert_dsn_port
require_non_root

[ -s "$PGDATA/PG_VERSION" ] || die "$PGDATA is not initialized; run scripts/10-init.sh first"
[ -x "$ROOT/bin/server" ] || die "missing bin/server"
[ -n "$NODE_BIN" ] && [ -x "$NODE_BIN" ] || die "no Node runtime; expected $ROOT/node/bin/node"
[ -f "$ROOT/web/server.js" ] || die "missing web/server.js"

mkdir -p "$LOG_DIR" "$RUN_DIR"

if pg_running; then
  running_port=$(pg_running_port || true)
  if [ -n "$running_port" ] && [ "$running_port" != "$PG_PORT" ]; then
    die "PostgreSQL is already running on port $running_port but PG_PORT=$PG_PORT (this data directory came from an older package); run scripts/30-stop.sh, then scripts/20-start.sh again"
  fi
  info "PostgreSQL already running on 127.0.0.1:$PG_PORT"
else
  sync_pg_conf_port
  info "starting PostgreSQL on 127.0.0.1:$PG_PORT"
  # -p is explicit on purpose: a postgresql.conf carried over from an older
  # package may still say 5432, and DATABASE_URL points at PG_PORT.
  "$PG_BIN/pg_ctl" -D "$PGDATA" -l "$LOG_DIR/postgres.log" -o "-p $PG_PORT" -w -t 60 start >/dev/null
fi

info "applying database migrations"
if ! (cd "$ROOT" && "$ROOT/bin/migrate" up) >>"$LOG_DIR/migrate.log" 2>&1; then
  show_log_tail "$LOG_DIR/migrate.log"
  die "database migration failed; see logs/migrate.log"
fi

if pid=$(pid_of "$RUN_DIR/server.pid"); then
  info "server already running (pid $pid)"
else
  info "starting API on :$PORT"
  (
    cd "$ROOT"
    nohup "$ROOT/bin/server" >>"$LOG_DIR/server.log" 2>&1 &
    echo $! >"$RUN_DIR/server.pid"
  )
fi

if ! wait_http "http://127.0.0.1:$PORT/readyz" 120; then
  show_log_tail "$LOG_DIR/server.log"
  die "API did not become ready on :$PORT/readyz"
fi
info "API is ready (db + migrations ok)"

if pid=$(pid_of "$RUN_DIR/web.pid"); then
  info "web already running (pid $pid)"
else
  info "starting web on :$FRONTEND_PORT"
  (
    cd "$ROOT/web"
    PORT="$FRONTEND_PORT" HOSTNAME=0.0.0.0 \
      nohup "$NODE_BIN" server.js >>"$LOG_DIR/web.log" 2>&1 &
    echo $! >"$RUN_DIR/web.pid"
  )
fi

if ! wait_http "http://127.0.0.1:$FRONTEND_PORT/login" 90; then
  show_log_tail "$LOG_DIR/web.log"
  die "web did not answer on :$FRONTEND_PORT/login"
fi
info "web is ready"

cat <<EOF

Multica is running:
  Web      http://<host>:$FRONTEND_PORT
  API      http://<host>:$PORT/readyz
  PG      127.0.0.1:$PG_PORT (data: $PGDATA)
  Logs    $LOG_DIR/

If this machine is reachable from other hosts, update FRONTEND_ORIGIN,
MULTICA_APP_URL and MULTICA_PUBLIC_URL in conf/multica.env, then run
scripts/25-restart.sh.
EOF
