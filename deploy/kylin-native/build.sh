#!/usr/bin/env bash
# Build a self-contained Multica server package for Kylin / generic Linux.
#
#   VERSION=v0.14.0 ARCH=x86_64 ./deploy/kylin-native/build.sh
#
# Output:
#   dist/multica-native-<tag>-linux-<arch>.tar.gz
#   dist/multica-native-<tag>-linux-<arch>.tar.gz.sha256
#
# Everything the runtime needs is vendored (PostgreSQL, Node, the Go binaries
# and the prebuilt Next.js standalone output), so the target machine does not
# need Docker, PostgreSQL, Node or internet access.
set -euo pipefail

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
REPO_ROOT=${REPO_ROOT:-$(cd "$SCRIPT_DIR/../.." && pwd)}
OUT=${OUT:-$REPO_ROOT/dist}
WORK=${WORK:-/tmp/multica-kylin-build}

TAG=${TAG:-${VERSION:-$(git -C "$REPO_ROOT" describe --tags --always 2>/dev/null || echo dev)}}
VERSION=${VERSION:-$TAG}
COMMIT=${COMMIT:-$(git -C "$REPO_ROOT" rev-parse --short=12 HEAD 2>/dev/null || echo unknown)}
BUILD_DATE=${BUILD_DATE:-$(date -u +%Y-%m-%dT%H:%M:%SZ)}

ARCH=${ARCH:-$(uname -m)}
case "$ARCH" in
  x86_64 | amd64)
    PKG_ARCH=x86_64
    GOARCH=amd64
    PG_ARCH=amd64
    NODE_ARCH=x64
    ;;
  aarch64 | arm64)
    PKG_ARCH=aarch64
    GOARCH=arm64
    PG_ARCH=arm64v8
    NODE_ARCH=arm64
    ;;
  *)
    echo "unsupported ARCH=$ARCH (want x86_64/amd64 or aarch64/arm64)" >&2
    exit 1
    ;;
esac

PG_VERSION=${PG_VERSION:-17.12.0}
NODE_VERSION=${NODE_VERSION:-22.23.4}
SKIP_WEB_BUILD=${SKIP_WEB_BUILD:-0}
SKIP_TYPECHECK=${SKIP_TYPECHECK:-1}

PKG="$WORK/multica-native"
OUT_BIN="$WORK/out"
LOG_PREFIX="[kylin-native]"

log() { printf '%s %s\n' "$LOG_PREFIX" "$*"; }
die() {
  printf '%s ERROR: %s\n' "$LOG_PREFIX" "$*" >&2
  exit 1
}
require() {
  command -v "$1" >/dev/null 2>&1 || die "missing command: $1${2:+ ($2)}"
}

require curl
require tar
require unzip
require go "install Go 1.26+ or let GOTOOLCHAIN=auto download it"
require node "Node >= 22"
require pnpm "corepack enable && corepack prepare pnpm@10.28.2 --activate"
require openssl
require objdump "binutils"
require file

node -e 'const [a,b]=process.versions.node.split(".").map(Number);process.exit(a>22||(a===22&&b>=0)?0:1)' \
  || die "the build host needs Node >= 22 (found $(node -v))"

[ -f "$REPO_ROOT/server/go.mod" ] || die "REPO_ROOT does not look like the multica checkout: $REPO_ROOT"
[ -d "$REPO_ROOT/apps/web" ] || die "missing apps/web in $REPO_ROOT"

rm -rf "$PKG" "$OUT_BIN"
mkdir -p "$PKG" "$OUT_BIN" "$OUT" "$WORK" "$WORK/pgx" "$WORK/node"

# ---------------------------------------------------------------------------
# 1) Go backend: fully static, no libc, no glibc symbol at all.
# ---------------------------------------------------------------------------
log "building Go binaries for linux/$GOARCH ($TAG)"
(
  cd "$REPO_ROOT/server"
  export CGO_ENABLED=0 GOOS=linux GOARCH="$GOARCH" GOTOOLCHAIN=auto
  go build -trimpath -buildvcs=false \
    -ldflags "-s -w -X main.version=$VERSION -X main.commit=$COMMIT" \
    -o "$OUT_BIN/server" ./cmd/server
  go build -trimpath -buildvcs=false \
    -ldflags "-s -w" \
    -o "$OUT_BIN/migrate" ./cmd/migrate
  go build -trimpath -buildvcs=false \
    -ldflags "-s -w -X main.version=$VERSION -X main.commit=$COMMIT -X main.date=$BUILD_DATE" \
    -o "$OUT_BIN/multica" ./cmd/multica
)

# ---------------------------------------------------------------------------
# 2) Portable PostgreSQL (Zonky embedded build from Maven Central).
#    The jar contains a single postgres-linux-*.txz with bin/lib/share.
# ---------------------------------------------------------------------------
PG_JAR="$WORK/embedded-postgres-$PG_ARCH-$PG_VERSION.jar"
PG_URL="https://repo1.maven.org/maven2/io/zonky/test/postgres/embedded-postgres-binaries-linux-$PG_ARCH/$PG_VERSION/embedded-postgres-binaries-linux-$PG_ARCH-$PG_VERSION.jar"
if [ ! -s "$PG_JAR" ]; then
  log "downloading PostgreSQL $PG_VERSION ($PG_ARCH)"
  curl -fL --retry 3 --retry-delay 2 -o "$PG_JAR" "$PG_URL"
fi

rm -rf "$WORK/pgx"
mkdir -p "$WORK/pgx"
(
  cd "$WORK/pgx"
  unzip -oq "$PG_JAR"
  txz=$(find . -maxdepth 1 -name '*.txz' -print -quit)
  [ -n "$txz" ] || die "no .txz inside $PG_JAR"
  tar xf "$txz"
  rm -f "$txz"
  rm -rf share/doc share/man include lib/pkgconfig
)
[ -x "$WORK/pgx/bin/postgres" ] || die "portable PostgreSQL extraction failed"
[ -f "$WORK/pgx/share/postgresql/extension/pgcrypto.control" ] || die "pgcrypto is missing from PostgreSQL"
[ -f "$WORK/pgx/share/postgresql/extension/pg_trgm.control" ] || die "pg_trgm is missing from PostgreSQL"

# ---------------------------------------------------------------------------
# 3) Node runtime. Kylin V10 ships Node 10/12; Next 16 needs >= 20.9.
# ---------------------------------------------------------------------------
NODE_TAR="$WORK/node-v$NODE_VERSION-linux-$NODE_ARCH.tar.xz"
if [ ! -s "$NODE_TAR" ]; then
  log "downloading Node $NODE_VERSION ($NODE_ARCH)"
  curl -fL --retry 3 --retry-delay 2 -o "$NODE_TAR" \
    "https://nodejs.org/dist/v$NODE_VERSION/node-v$NODE_VERSION-linux-$NODE_ARCH.tar.xz"
fi
rm -rf "$WORK/node"
mkdir -p "$WORK/node"
tar -xJf "$NODE_TAR" -C "$WORK/node" --strip-components=1
rm -rf "$WORK/node/include" "$WORK/node/share/doc" "$WORK/node/share/man"
[ -x "$WORK/node/bin/node" ] || die "Node extraction failed"
"$WORK/node/bin/node" -e 'const [a,b]=process.versions.node.split(".").map(Number); if(a<20||(a===20&&b<9)) process.exit(1)' \
  || die "vendored Node is too old for Next"

# ---------------------------------------------------------------------------
# 4) Next.js standalone build.
#    The API/web URLs stay unset at build time; they are injected at runtime.
# ---------------------------------------------------------------------------
STANDALONE_DIR="$REPO_ROOT/apps/web/.next/standalone"
if [ "$SKIP_WEB_BUILD" != "1" ]; then
  log "installing web dependencies"
  (
    cd "$REPO_ROOT"
    NEXT_TELEMETRY_DISABLED=1 pnpm install --frozen-lockfile --filter "@multica/web..."
  )

  NEXTCONFIG="$REPO_ROOT/apps/web/next.config.ts"
  NEXTCONFIG_BAK="$WORK/next.config.ts.bak"
  restore_nextconfig() {
    if [ -f "$NEXTCONFIG_BAK" ]; then
      mv -f "$NEXTCONFIG_BAK" "$NEXTCONFIG"
    fi
  }
  trap restore_nextconfig EXIT
  if [ "$SKIP_TYPECHECK" = "1" ] && ! grep -q 'ignoreBuildErrors' "$NEXTCONFIG"; then
    cp "$NEXTCONFIG" "$NEXTCONFIG_BAK"
    # Next 16's typecheck can take 10+ minutes / OOM on a 2 core 3 GB build host.
    # Types are erased at runtime, so this only skips the build-time gate.
    if command -v python3 >/dev/null 2>&1; then
      python3 - "$NEXTCONFIG" <<'PY'
import sys
path = sys.argv[1]
src = open(path, encoding="utf-8").read()
needle = "const nextConfig: NextConfig = {"
if needle not in src:
    raise SystemExit("cannot find nextConfig object")
src = src.replace(needle, needle + "\n  typescript: { ignoreBuildErrors: true },", 1)
open(path, "w", encoding="utf-8").write(src)
PY
    else
      sed -i 's/const nextConfig: NextConfig = {/const nextConfig: NextConfig = {\n  typescript: { ignoreBuildErrors: true },/' "$NEXTCONFIG"
    fi
    log "type checking disabled for this build (run pnpm --filter @multica/web typecheck separately in CI)"
  fi

  log "building Next.js standalone output"
  (
    cd "$REPO_ROOT"
    STANDALONE=true \
      SKIP_TYPECHECK="$SKIP_TYPECHECK" \
      NEXT_TELEMETRY_DISABLED=1 \
      NEXT_PUBLIC_API_URL= \
      NEXT_PUBLIC_WS_URL= \
      NEXT_PUBLIC_APP_VERSION="$TAG" \
      pnpm --filter @multica/web build
  )
  restore_nextconfig
  trap - EXIT
fi
[ -f "$STANDALONE_DIR/apps/web/server.js" ] || die "Next standalone output missing; build apps/web first"

# ---------------------------------------------------------------------------
# 5) Assemble the package.
# ---------------------------------------------------------------------------
log "assembling $PKG"
mkdir -p "$PKG"/{bin,pg,migrations,web,conf,scripts,systemd,data,logs,run,backups}

install -m 0755 "$OUT_BIN/server" "$PKG/bin/server"
install -m 0755 "$OUT_BIN/migrate" "$PKG/bin/migrate"
install -m 0755 "$OUT_BIN/multica" "$PKG/bin/multica"

cp -a "$WORK/pgx/." "$PKG/pg/"
cp -a "$REPO_ROOT/server/migrations/." "$PKG/migrations/"
cp -a "$WORK/node/." "$PKG/node/"

# Keep the upstream standalone layout (web/apps/web/server.js) because the
# traced node_modules live at the standalone root. web/server.js is a thin
# convenience wrapper used by scripts/systemd.
cp -a "$STANDALONE_DIR/." "$PKG/web/"
mkdir -p "$PKG/web/apps/web/.next"
cp -a "$REPO_ROOT/apps/web/.next/static" "$PKG/web/apps/web/.next/static"
cp -a "$REPO_ROOT/apps/web/public" "$PKG/web/apps/web/public"
cat >"$PKG/web/server.js" <<'JS'
#!/usr/bin/env node
// Convenience entry point. Next's standalone server lives in apps/web and
// resolves its traced node_modules from the standalone root.
process.chdir(require("node:path").join(__dirname, "apps", "web"));
require("./apps/web/server.js");
JS
chmod 0755 "$PKG/web/server.js"

cp -a "$SCRIPT_DIR/overlay/." "$PKG/"

# License notice required by the upstream license.
for f in LICENSE NOTICE; do
  [ -f "$REPO_ROOT/$f" ] && cp -a "$REPO_ROOT/$f" "$PKG/$f"
done

JWT_VALUE=""
if [ "${GENERATE_JWT:-1}" = "1" ]; then
  JWT_VALUE=${PACKAGE_JWT_SECRET:-$(openssl rand -hex 32)}
  sed -i "s|__JWT_SECRET__|$JWT_VALUE|g" "$PKG/conf/multica.env"
fi
chmod 0600 "$PKG/conf/multica.env"

cat >"$PKG/VERSION" <<EOF
VERSION=$TAG
COMMIT=$COMMIT
ARCH=$PKG_ARCH
PG_VERSION=$PG_VERSION
NODE_VERSION=$NODE_VERSION
BUILT_AT=$BUILD_DATE
EOF

chmod 0755 "$PKG"/bin/* "$PKG"/pg/bin/* "$PKG"/node/bin/node
find "$PKG/scripts" -maxdepth 1 -name '*.sh' -exec chmod 0755 {} +

# ---------------------------------------------------------------------------
# 6) Validation: fail the build instead of shipping a half-working package.
# ---------------------------------------------------------------------------
log "validating package"
file "$PKG/bin/server" | grep -q 'statically linked' \
  || die "bin/server is not statically linked: $(file -b "$PKG/bin/server")"
for b in server migrate multica; do
  if [ "$(uname -m)" = "$PKG_ARCH" ] || { [ "$PKG_ARCH" = x86_64 ] && [ "$(uname -m)" = amd64 ]; }; then
    if objdump -T "$PKG/bin/$b" 2>/dev/null | grep -q 'GLIBC_'; then
      die "bin/$b still references glibc"
    fi
  fi
done
[ -f "$PKG/web/apps/web/server.js" ] || die "web/apps/web/server.js missing"
[ -d "$PKG/web/apps/web/.next/static" ] || die "web .next/static missing"
[ -d "$PKG/web/apps/web/public" ] || die "web public missing"
[ -f "$PKG/conf/multica.env" ] || die "conf/multica.env missing"
[ -f "$PKG/pg/share/postgresql/extension/pgcrypto.control" ] || die "pgcrypto missing"
[ -f "$PKG/pg/share/postgresql/extension/pg_trgm.control" ] || die "pg_trgm missing"
src_up=$(find "$REPO_ROOT/server/migrations" -name '*.up.sql' | wc -l)
pkg_up=$(find "$PKG/migrations" -name '*.up.sql' | wc -l)
[ "$src_up" = "$pkg_up" ] || die "migration count mismatch: src=$src_up pkg=$pkg_up"
if [ "${GENERATE_JWT:-1}" = "1" ]; then
  ! grep -q '__JWT_SECRET__' "$PKG/conf/multica.env" || die "JWT_SECRET placeholder was not replaced"
  ! grep -q '__' "$PKG/conf/multica.env" || die "unreplaced placeholder in conf/multica.env"
else
  grep -q '^JWT_SECRET=__JWT_SECRET__$' "$PKG/conf/multica.env" \
    || die "GENERATE_JWT=0 but conf/multica.env has no JWT placeholder"
fi
while IFS= read -r s; do bash -n "$s" || die "shell syntax error in $s"; done < <(find "$PKG/scripts" -name '*.sh')
# A stale test database must never be distributed.
[ ! -e "$PKG/data/pgdata" ] || die "data/pgdata leaked into the package"

# ---------------------------------------------------------------------------
# 7) Archive.
# ---------------------------------------------------------------------------
TARBALL="$OUT/multica-native-$TAG-linux-$PKG_ARCH.tar.gz"
rm -f "$TARBALL" "$TARBALL.sha256"
log "creating $TARBALL"
tar -C "$WORK" -czf "$TARBALL" multica-native
(
  cd "$OUT"
  sha256sum "$(basename "$TARBALL")" >"$(basename "$TARBALL").sha256"
)
log "done: $(du -h "$TARBALL" | cut -f1)  $(basename "$TARBALL")"
log "sha256: $(cut -d' ' -f1 "$TARBALL.sha256")"
