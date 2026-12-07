#!/usr/bin/env bash
# 查看进程、/readyz、/health 和 Web 状态。全部正常返回 0，否则返回 1。
set -euo pipefail

. "$(dirname "$0")/_common.sh"
load_env

fail=0
mark() {
  if [ "$1" -eq 0 ]; then
    printf '  [ OK ] %s\n' "$2"
  else
    printf '  [FAIL] %s\n' "$2" >&2
    fail=1
  fi
}

info "Multica status ($ROOT)"
if [ -f "$ROOT/VERSION" ]; then
  sed 's/^/  /' "$ROOT/VERSION"
fi

if pg_running; then
  mark 0 "PostgreSQL running (127.0.0.1:$PG_PORT)"
else
  mark 1 "PostgreSQL is not running"
fi

if pid=$(pid_of "$RUN_DIR/server.pid"); then
  mark 0 "API process running (pid $pid)"
else
  mark 1 "API process is not running"
fi

if pid=$(pid_of "$RUN_DIR/web.pid"); then
  mark 0 "Web process running (pid $pid)"
else
  mark 1 "Web process is not running"
fi

if body=$(http_body "http://127.0.0.1:$PORT/health"); then
  mark 0 "GET /health: $body"
else
  mark 1 "GET /health failed on :$PORT"
fi

if body=$(http_body "http://127.0.0.1:$PORT/readyz"); then
  mark 0 "GET /readyz: $body"
else
  mark 1 "GET /readyz failed on :$PORT"
fi

if http_ok "http://127.0.0.1:$FRONTEND_PORT/login"; then
  mark 0 "GET :$FRONTEND_PORT/login"
else
  mark 1 "GET :$FRONTEND_PORT/login failed"
fi

if [ -d "$PGDATA" ]; then
  info "PG data size: $(du -sh "$PGDATA" 2>/dev/null | cut -f1 || echo unknown)"
fi
info "backups: $(find "$ROOT/backups" -maxdepth 1 -name 'multica-backup-*.tar.gz' 2>/dev/null | wc -l)"
info "free space: $(df -h "$ROOT" | awk 'NR==2 {print $4}')"
info "log files:"
for f in "$LOG_DIR"/*.log; do
  [ -f "$f" ] || continue
  printf '  %-32s %s\n' "$(basename "$f")" "$(du -h "$f" | cut -f1)"
done

exit "$fail"
