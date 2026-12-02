#!/usr/bin/env bash
# 停止 Web → API → PostgreSQL。幂等，停止数据库使用 fast 模式。
set -euo pipefail

. "$(dirname "$0")/_common.sh"
load_env

stop_pidfile "$RUN_DIR/web.pid" "web"
stop_pidfile "$RUN_DIR/server.pid" "server"

if pg_running; then
  info "stopping PostgreSQL"
  "$PG_BIN/pg_ctl" -D "$PGDATA" -m fast -w -t 60 stop >/dev/null
else
  info "PostgreSQL is not running"
fi

info "stopped"
