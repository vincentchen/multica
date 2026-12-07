#!/usr/bin/env bash
# 在目标架构上重建前端（ARM 麒麟 / 升级后重打都使用它）。
#
#   scripts/70-build-web.sh /path/to/multica-checkout [tag]
#
# 需要：源码 checkout + 本包自带的 Node（>= 22）。pnpm 由 corepack 准备，
# 首次运行需要能访问 npm registry（或配置内网镜像）。
set -euo pipefail

. "$(dirname "$0")/_common.sh"
load_env

SRC=${1:-}
[ -n "$SRC" ] || die "usage: $0 /path/to/multica-checkout [tag]"
[ -f "$SRC/apps/web/next.config.ts" ] || die "$SRC does not look like the multica monorepo"
[ -w "$SRC" ] || die "$SRC is not writable by $(id -un); chown the checkout or run as its owner"
[ -x "$ROOT/node/bin/node" ] || die "missing $ROOT/node/bin/node"
[ -f "$ROOT/node/bin/corepack" ] || die "missing corepack in the bundled Node"

export PATH="$ROOT/node/bin:$PATH"
export NEXT_TELEMETRY_DISABLED=1

node_major=$(node -p 'process.versions.node.split(".")[0]')
[ "$node_major" -ge 22 ] || die "bundled Node is too old: $(node -v)"

TAG=${2:-$(git -C "$SRC" describe --tags --always 2>/dev/null || echo dev)}
info "building web for $TAG on $(uname -m)"

pnpm_version=$(node -p 'require(process.argv[1]).packageManager' "$SRC/package.json" | cut -d@ -f2)
info "activating pnpm $pnpm_version"
# corepack prepare alone does not create the pnpm shim; enable it first.
corepack enable pnpm >/dev/null 2>&1 || true
corepack prepare "pnpm@$pnpm_version" --activate >/dev/null
command -v pnpm >/dev/null 2>&1 || die "corepack could not provide pnpm; check node/bin permissions"

info "installing @multica/web dependencies"
(
  cd "$SRC"
  pnpm install --frozen-lockfile --filter "@multica/web..."
)

NEXTCONFIG="$SRC/apps/web/next.config.ts"
BAK=$(mktemp)
cp "$NEXTCONFIG" "$BAK"
restore() { cp -f "$BAK" "$NEXTCONFIG"; rm -f "$BAK"; }
trap restore EXIT

if ! grep -q 'ignoreBuildErrors' "$NEXTCONFIG"; then
  # Type checking is optional at runtime and very slow on 2 core Kylin hosts.
  # Run `pnpm --filter @multica/web typecheck` separately when you need the gate.
  if command -v python3 >/dev/null 2>&1; then
    python3 - "$NEXTCONFIG" <<'PY'
import sys
path = sys.argv[1]
src = open(path, encoding="utf-8").read()
needle = "const nextConfig: NextConfig = {"
if needle not in src:
    raise SystemExit("cannot find nextConfig object")
open(path, "w", encoding="utf-8").write(src.replace(needle, needle + "\n  typescript: { ignoreBuildErrors: true },", 1))
PY
  else
    sed -i 's/const nextConfig: NextConfig = {/const nextConfig: NextConfig = {\n  typescript: { ignoreBuildErrors: true },/' "$NEXTCONFIG"
  fi
fi

info "running next build"
(
  cd "$SRC"
  STANDALONE=true \
    NEXT_PUBLIC_API_URL= \
    NEXT_PUBLIC_WS_URL= \
    NEXT_PUBLIC_APP_VERSION="$TAG" \
    pnpm --filter @multica/web build
)
restore
trap - EXIT

STANDALONE="$SRC/apps/web/.next/standalone"
[ -f "$STANDALONE/apps/web/server.js" ] || die "standalone output is missing"

info "replacing $ROOT/web"
rm -rf "$ROOT/web.new"
mkdir -p "$ROOT/web.new/apps/web/.next"
cp -a "$STANDALONE/." "$ROOT/web.new/"
cp -a "$SRC/apps/web/.next/static" "$ROOT/web.new/apps/web/.next/static"
cp -a "$SRC/apps/web/public" "$ROOT/web.new/apps/web/public"
cat >"$ROOT/web.new/server.js" <<'JS'
#!/usr/bin/env node
process.chdir(require("node:path").join(__dirname, "apps", "web"));
require("./apps/web/server.js");
JS
chmod 0755 "$ROOT/web.new/server.js"

rm -rf "$ROOT/web.old"
mv "$ROOT/web" "$ROOT/web.old"
mv "$ROOT/web.new" "$ROOT/web"
rm -rf "$ROOT/web.old"

info "web rebuilt: $TAG"
info "restart with scripts/25-restart.sh"
