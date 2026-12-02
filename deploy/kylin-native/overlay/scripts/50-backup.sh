#!/usr/bin/env bash
# 冷备份：停栈 → tar data/pgdata + conf + VERSION → 重新启动。
#
# 便携 PostgreSQL 没有 pg_dump，所以这里用停库打包换取“离线可用”。
# 备份期间有秒级服务中断，建议在低峰执行。
set -euo pipefail

. "$(dirname "$0")/_common.sh"
load_env
require_non_root

KEEP_BACKUPS=${KEEP_BACKUPS:-7}
case "$KEEP_BACKUPS" in
  '' | *[!0-9]*) die "KEEP_BACKUPS must be a number" ;;
esac

[ -s "$PGDATA/PG_VERSION" ] || die "$PGDATA is not initialized"

mkdir -p "$BACKUP_DIR"
stamp=$(date +%Y%m%d-%H%M%S)
backup="$BACKUP_DIR/multica-backup-$stamp.tar.gz"

was_running=0
if pg_running || pid_of "$RUN_DIR/server.pid" >/dev/null || pid_of "$RUN_DIR/web.pid" >/dev/null; then
  was_running=1
  info "stopping the stack for a consistent copy"
  "$ROOT/scripts/30-stop.sh"
fi

restore_stack() {
  if [ "$was_running" -eq 1 ]; then
    if ! "$ROOT/scripts/20-start.sh"; then
      warn "the stack did not restart after the backup; run scripts/20-start.sh manually"
    fi
  fi
}
trap restore_stack EXIT

info "writing $backup"
tar -czf "$backup" -C "$ROOT" data/pgdata conf/multica.env VERSION
( cd "$BACKUP_DIR" && sha256sum "$(basename "$backup")" >"$(basename "$backup").sha256" )

# Keep only the newest N archives (plus their checksum files).
mapfile -t old < <(find "$BACKUP_DIR" -maxdepth 1 -name 'multica-backup-*.tar.gz' -printf '%T@ %p\n' |
  sort -rn | tail -n +"$((KEEP_BACKUPS + 1))" | cut -d' ' -f2-)
for f in "${old[@]:-}"; do
  [ -n "$f" ] || continue
  info "pruning $(basename "$f")"
  rm -f "$f" "$f.sha256"
done

info "backup complete: $(du -h "$backup" | cut -f1)  $(basename "$backup")"
