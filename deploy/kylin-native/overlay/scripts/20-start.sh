#!/usr/bin/env bash
# 启动 PostgreSQL → 执行迁移 → 启动 API → 启动 Web。
# 幂等：已在运行的组件会跳过。
set -euo pipefail

. "$(dirname "$0")/_common.sh"
ensure_jwt
load_env
require_non_root

[ -s "$PGDATA/PG_VERSION" ] || die "$PGDATA is not initialized; run scripts/10-init.sh first"
[ -x "$ROOT/bin/server" ] || die "missing bin/server"
[ -n "$NODE_BIN" ] && [ -x "$NODE_BIN" ] || die "no Node runtime; expected $ROOT/node/bin/node"
[ -f "$ROOT/web/server.js" ] || die "missing web/server.js"

mkdir -p "$LOG_DIR" "$RUN_DIR"

if pg_running; then
  info "PostgreSQL already running"
else
  info "starting PostgreSQL on 127.0.0.1:$PG_PORT"
  "$PG_BIN/pg_ctl" -D "$PGDATA" -l "$LOG_DIR/postgres.log" -w -t 60 start >/dev/null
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
