# Kylin native package build

`build.sh` produces a self-contained Multica server bundle for Kylin / offline
Linux:

```
dist/multica-native-vX.Y.Z-linux-x86_64.tar.gz
dist/multica-native-vX.Y.Z-linux-aarch64.tar.gz
```

The bundle contains a trimmed PostgreSQL 17 (from Maven Central's Zonky
embedded build), Node 22, the three static Go binaries, migrations and the
Next.js standalone output. It does not need Docker, a system PostgreSQL, a
system Node, or apt/yum on the target.

## Local build

```bash
# On an x86_64 host:
ARCH=x86_64 VERSION=v0.14.0 ./deploy/kylin-native/build.sh

# On an aarch64 host:
ARCH=aarch64 VERSION=v0.14.0 ./deploy/kylin-native/build.sh
```

Requirements: Go 1.26+, Node >= 22, pnpm (the repo pins `pnpm@10.28.2`),
`curl`, `unzip`, `openssl`, `objdump`, `file`. `GOTOOLCHAIN=auto` downloads the
toolchain required by `server/go.mod` when the local Go is older.

Useful overrides:

| Variable | Default | Meaning |
| --- | --- | --- |
| `ARCH` | `uname -m` | `x86_64` or `aarch64` |
| `VERSION` / `TAG` | `git describe` | release tag used in filenames |
| `PG_VERSION` | `17.12.0` | Zonky embedded PostgreSQL version |
| `NODE_VERSION` | `22.23.4` | Node runtime bundled into the package |
| `SKIP_WEB_BUILD` | `0` | reuse an existing `.next/standalone` |
| `SKIP_TYPECHECK` | `1` | patch `next.config.ts` to skip `next build`'s typecheck |
| `GENERATE_JWT` | `1` | replace `JWT_SECRET` with a random value at build time |
| `PACKAGE_JWT_SECRET` | random | pre-set the package's `JWT_SECRET` when `GENERATE_JWT=1` |
| `WORK` | `/tmp/multica-kylin-build` | scratch directory |
| `OUT` | `<repo>/dist` | output directory |

`build.sh` validates the result before archiving: static Go binaries, no glibc
symbols, PG extensions, the three web artefacts, migration count, replaced JWT
placeholder, and an absent `data/pgdata`.

## CI workflow

`.github/workflows/kylin-native.yml` runs daily at 03:00 UTC (11:00 CST) and:

1. reads the newest stable `vX.Y.Z` tag from `multica-ai/multica`;
2. pushes it to this fork if missing (a `GITHUB_TOKEN` push does not trigger
   the upstream tag-release workflow);
3. skips the build when a release for the tag already has both archives;
4. builds x86_64 and aarch64 in parallel and publishes the tarballs plus
   `SHA256SUMS`.

Release assets are public, so the workflow builds with `GENERATE_JWT=0`: the
package keeps the `__JWT_SECRET__` placeholder, and `scripts/10-init.sh`
generates a unique secret per deployment. Local builds (`GENERATE_JWT=1`)
replace it immediately for convenience.

Manual run: **Actions → Kylin Native Package → Run workflow**. Set `tag` to
build a specific version, or `force` to rebuild over an existing release.

Notes:

- The aarch64 leg uses the `ubuntu-24.04-arm` GitHub-hosted runner (available
  to public repositories). Remove that matrix entry if your plan does not
  provide it.
- Scheduled workflows are disabled after 60 days without repository activity.
- Do not replace `GITHUB_TOKEN` with a PAT in the tag push step unless you also
  disable the upstream `release.yml`: a PAT push would run that workflow in
  this fork.
- The upstream tag is checked out into `src/`; the workflow and build scripts
  come from this branch into `ci/`, so tags created before these files existed
  still build correctly.

## Package layout

```
multica-native/
├── bin/ server migrate multica
├── pg/  portable PostgreSQL 17
├── node/ Node 22
├── web/ Next standalone (web/apps/web/server.js)
├── migrations/ conf/ scripts/ systemd/
├── desktop.json.example
├── data/ logs/ run/ backups/
└── VERSION
```

Runtime scripts: `00-check`, `10-init`, `20-start`, `25-restart`, `30-stop`,
`40-status`, `50-backup`, `60-install-systemd`, `70-build-web`.

## Architecture

`sharp` (Next image optimisation) and the PostgreSQL binaries are
architecture-bound. An x86_64 bundle cannot run on Phytium/Kunpeng. The CI
builds both natively: Go with `GOARCH`, PostgreSQL from the matching Zonky
Maven artifact, Node from the matching official tarball, and the web build on
the target runner so `pnpm install` fetches the right sharp package.
