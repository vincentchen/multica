#!/usr/bin/env bash
# 安装 systemd 单元（可选但生产推荐）。需要 root：
#   sudo scripts/60-install-systemd.sh [--start]
#
# 会创建/复用一个系统用户（默认 multica），把 data/logs/run/backups 交给他，
# 然后安装 multica-postgres / multica-server / multica-web 三个 unit。
set -euo pipefail

. "$(dirname "$0")/_common.sh"
ensure_jwt
load_env

if ! is_root; then
  die "run as root: sudo $ROOT/scripts/60-install-systemd.sh"
fi

SERVICE_USER=${SERVICE_USER:-multica}
SERVICE_GROUP=${SERVICE_GROUP:-$SERVICE_USER}
START_NOW=0
[ "${1:-}" = "--start" ] && START_NOW=1

case "$ROOT" in
  *'#'* | *$'\n'*) die "the package path contains characters that are unsafe for systemd templates" ;;
esac

[ -n "$NODE_BIN" ] && [ -x "$NODE_BIN" ] || die "missing $ROOT/node/bin/node"

if ! id -u "$SERVICE_USER" >/dev/null 2>&1; then
  info "creating system user $SERVICE_USER"
  nologin=$(command -v nologin || echo /bin/false)
  useradd --system --no-create-home --home-dir "$ROOT" --shell "$nologin" "$SERVICE_USER"
fi
SERVICE_GROUP=$(id -gn "$SERVICE_USER")

info "granting $SERVICE_USER ownership of runtime directories"
chown -R "$SERVICE_USER:$SERVICE_GROUP" "$ROOT/data" "$ROOT/logs" "$ROOT/run" "$ROOT/backups"
chown "$SERVICE_USER:$SERVICE_GROUP" "$ROOT/conf/multica.env"
chmod 0600 "$ROOT/conf/multica.env"

render() {
  local src=$1 dst=$2 content
  content=$(<"$src")
  content=${content//__ROOT__/$ROOT}
  content=${content//__USER__/$SERVICE_USER}
  content=${content//__GROUP__/$SERVICE_GROUP}
  content=${content//__NODE__/$NODE_BIN}
  content=${content//__FRONTEND_PORT__/$FRONTEND_PORT}
  content=${content//__REMOTE_API_URL__/$REMOTE_API_URL}
  content=${content//__PG_PORT__/$PG_PORT}
  printf '%s\n' "$content" >"$dst"
}

units=(multica-postgres multica-server multica-web)
for u in "${units[@]}"; do
  tpl="$ROOT/systemd/$u.service.tpl"
  [ -f "$tpl" ] || die "missing $tpl"
  info "installing /etc/systemd/system/$u.service"
  render "$tpl" "/etc/systemd/system/$u.service"
  chmod 0644 "/etc/systemd/system/$u.service"
done

systemctl daemon-reload
systemctl enable "${units[@]}" >/dev/null

if [ "$START_NOW" -eq 1 ]; then
  systemctl restart "${units[@]}"
  info "services started; check with: systemctl status multica-server multica-web"
else
  info "units installed and enabled. Start them with:"
  printf '  systemctl start %s\n' "${units[*]}"
fi

cat <<EOF

Note for Kylin V10:
  - Keep the whole package under one directory (for example /opt/multica) and
    add that directory to KySec's trusted application path if execution is
    blocked.
  - Never copy pg/lib/libssl.so.1.1 into /usr/lib: the systemd units set
    LD_LIBRARY_PATH so PostgreSQL uses its own copy.
EOF
