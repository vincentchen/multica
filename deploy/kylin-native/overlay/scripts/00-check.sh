#!/usr/bin/env bash
# 交付前/启动前自检：架构、glibc、文件完整性、Node 版本、端口占用。
set -euo pipefail

. "$(dirname "$0")/_common.sh"
load_env

fail=0
ok() { printf '  [ OK ] %s\n' "$*"; }
bad() {
  printf '  [FAIL] %s\n' "$*" >&2
  fail=1
}
note() { printf '  [note] %s\n' "$*"; }

info "Multica native preflight"
info "root=$ROOT"

# PostgreSQL cannot run as root. Only install-systemd is expected to be root.
if is_root; then
  bad "running as root; PostgreSQL refuses to start as root. Use an unprivileged user."
else
  ok "non-root user: $(id -un)"
fi

# Architecture must match the binaries in this package (sharp is native).
pkg_arch=$(sed -n 's/^ARCH=//p' "$ROOT/VERSION" 2>/dev/null || true)
host_arch=$(uname -m)
case "$host_arch" in
  x86_64 | amd64) host_cmp=x86_64 ;;
  aarch64 | arm64) host_cmp=aarch64 ;;
  *) host_cmp=$host_arch ;;
esac
if [ -n "$pkg_arch" ] && [ "$pkg_arch" != "$host_cmp" ]; then
  bad "package is $pkg_arch but host is $host_cmp; rebuild the web frontend on the target architecture"
else
  ok "architecture: $host_arch"
fi

# PG needs glibc >= 2.25, the bundled Node needs >= 2.28.
glibc=$(getconf GNU_LIBC_VERSION 2>/dev/null | awk '{print $2}' || true)
if [ -n "$glibc" ]; then
  lowest=$(printf '%s\n2.28\n' "$glibc" | sort -V | head -n1)
  if [ "$lowest" = "2.28" ]; then
    ok "glibc $glibc (>= 2.28 required by Node)"
  else
    bad "glibc $glibc is older than 2.28; the bundled Node cannot run"
  fi
else
  note "cannot read glibc version (getconf GNU_LIBC_VERSION)"
fi

for f in \
  bin/server bin/migrate bin/multica \
  pg/bin/postgres pg/bin/initdb pg/bin/pg_ctl \
  pg/share/postgresql/extension/pgcrypto.control \
  pg/share/postgresql/extension/pg_trgm.control \
  web/server.js web/apps/web/server.js \
  web/apps/web/.next/static web/apps/web/public \
  conf/multica.env migrations; do
  if [ -e "$ROOT/$f" ]; then
    ok "present: $f"
  else
    bad "missing: $f"
  fi
done

if [ -n "$NODE_BIN" ] && [ -x "$NODE_BIN" ]; then
  node_version=$("$NODE_BIN" -v 2>/dev/null || echo unknown)
  if "$NODE_BIN" -e 'const [a,b]=process.versions.node.split(".").map(Number);process.exit(a>20||(a===20&&b>=9)?0:1)' 2>/dev/null; then
    ok "node: $node_version ($NODE_BIN)"
  else
    bad "node $node_version is older than 20.9"
  fi
else
  bad "no Node runtime found (expected $ROOT/node/bin/node)"
fi

up_count=$(find "$ROOT/migrations" -name '*.up.sql' 2>/dev/null | wc -l)
if [ "$up_count" -gt 0 ]; then
  ok "migrations: $up_count up files"
else
  bad "no migrations found"
fi

if grep -q 'JWT_SECRET=__JWT_SECRET__' "$ENV_FILE"; then
  note "JWT_SECRET will be generated on first init/start (per-install secret)"
else
  ok "JWT_SECRET configured"
fi

for d in data logs run backups; do
  if [ -w "$ROOT/$d" ]; then
    ok "writable: $d"
  else
    bad "not writable: $d (chown -R $(id -un) \"$ROOT\")"
  fi
done

# Port checks only make sense while this package is stopped.
if ! pg_running && ! pid_of "$RUN_DIR/server.pid" >/dev/null && ! pid_of "$RUN_DIR/web.pid" >/dev/null; then
  if command -v ss >/dev/null 2>&1; then
    for p in "$PORT" "$FRONTEND_PORT" "$PG_PORT"; do
      if ss -ltn "sport = :$p" 2>/dev/null | grep -q LISTEN; then
        bad "port $p is already in use"
      else
        ok "port $p free"
      fi
    done
  else
    note "ss not found; skipping port checks"
  fi
else
  note "stack appears to be running; skipping port checks"
fi

if [ "$fail" -ne 0 ]; then
  die "preflight failed"
fi
info "preflight passed"
