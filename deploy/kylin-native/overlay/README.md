# Multica 原生包（麒麟 / 离线 Linux）

解压即跑，不依赖 Docker、系统 PostgreSQL、系统 Node 或 apt/yum。包内自带
PostgreSQL 17、Node 22、Go 静态二进制和预编译前端。

## 目录

```
multica-native/
├── bin/            server · migrate · multica（Go 静态二进制）
├── pg/             便携 PostgreSQL 17（bin/lib/share，含 pgcrypto/pg_trgm）
├── node/           便携 Node 22
├── web/            Next.js standalone（web/apps/web/server.js）
├── migrations/     数据库迁移
├── conf/           运行配置（端口 / DB / JWT_SECRET / SMTP）
├── scripts/        00-check … 70-build-web
├── systemd/        三个 unit 模板
├── data/           PostgreSQL 数据（首次 init 后生成 data/pgdata）
├── logs/ run/ backups/
└── VERSION         版本与架构
```

## 运行要求

- Linux x86_64 或 aarch64，glibc ≥ 2.28（麒麟 V10 桌面 2.31 / 服务器 2.28）。
- 不要用 root 运行 PostgreSQL。建议单独建用户并拥有整个目录：

```bash
sudo useradd -r -m -d /opt/multica multica
sudo chown -R multica:multica /opt/multica
```

- 端口默认：Web 3000、API 8080、PostgreSQL 54329（只监听 127.0.0.1）。

## 快速开始（手动）

```bash
cd /opt/multica
./scripts/00-check.sh          # 架构 / glibc / 文件 / 端口自检
./scripts/10-init.sh           # initdb + 创建 multica 库（只跑一次）
./scripts/20-start.sh          # 启动 PG → 迁移 → API → Web
curl http://127.0.0.1:8080/readyz
```

打开 `http://<服务器IP>:3000`。首次注册的验证码默认打印在
`logs/server.log`（未配置 SMTP/RESEND 时）。

日常命令：

```bash
./scripts/40-status.sh
./scripts/25-restart.sh
./scripts/30-stop.sh
./scripts/50-backup.sh
```

## systemd（生产推荐）

```bash
sudo ./scripts/60-install-systemd.sh --start
systemctl status multica-postgres multica-server multica-web
```

脚本会创建 `multica` 系统用户、把 `data/logs/run/backups` 交给它，并安装：

- `multica-postgres.service`：`pg_ctl` 启动便携 PG
- `multica-server.service`：先 `migrate up`，再启动 API
- `multica-web.service`：用包内 Node 启动 Next

## 改成局域网 / 域名访问

编辑 `conf/multica.env`：

```ini
FRONTEND_ORIGIN=http://192.168.1.20:3000
MULTICA_APP_URL=http://192.168.1.20:3000
MULTICA_PUBLIC_URL=http://192.168.1.20:8080
```

然后 `./scripts/25-restart.sh`。前端在运行时读取 `REMOTE_API_URL` 做服务端
代理，所以改地址不需要重新 build。

生产环境建议在 Web/API 前放 nginx/Caddy 并启用 TLS，只暴露一个域名。
`JWT_SECRET` 在首次 `10-init.sh` / `20-start.sh` 时按部署随机生成；跨机迁移
时请连同 `conf/multica.env` 一起备份，换掉它会让所有登录态失效。

## 备份

```bash
./scripts/50-backup.sh
```

便携 PostgreSQL 没有 `pg_dump`，因此采用「停库 → tar data/pgdata」的冷备，
中断为秒级。默认保留最近 7 份，可用 `KEEP_BACKUPS=14` 调整。

恢复：

```bash
./scripts/30-stop.sh
tar -xzf backups/multica-backup-YYYYmmdd-HHMMSS.tar.gz -C /opt/multica
./scripts/20-start.sh
```

## 升级

升级替换 `bin/`、`migrations/`、`web/`、`scripts/` 四样；只保留 `conf/` 和
`data/`。升级前先 `50-backup.sh`，启动时 `migrate up` 会自动补齐迁移，
`/readyz` 返回 `migrations: ok` 即完成。

`scripts/` 也要换：旧包的 `20-start.sh` 调用 `pg_ctl` 时不带 `-p`，会按旧数据
目录里的 `postgresql.conf`（5432）启动，而 `DATABASE_URL` 指向 54329 —— 新版
脚本显式传 `-p $PG_PORT` 并修正 conf，换包时请不要保留旧脚本。

`migrations/` 必须和 `bin/` 来自同一个 release。0.14.1 的 `bin/migrate` 在连库
之前就会拒绝 0.14.0 的 696 个迁移（`migrations directory is from an older
release`），`bin/server` 也会拒绝落后于二进制的 schema —— 所以「只换 bin 不换
migrations」现在会立刻失败并说明原因，而不是等到缺表时才崩。

`DATABASE_URL` 必须写显式端口（`127.0.0.1:54329`）。省略端口时 libpq 会默认
5432，可能迁移到系统 PostgreSQL；`10-init.sh` / `20-start.sh` 会先校验并直接
报错。从旧包升级上来的数据目录即使 `postgresql.conf` 还写着 5432，
`20-start.sh` 也会用 `-p $PG_PORT` 启动并把它改正。

不要跨大版本直接降级：迁移没有自动回滚，回退只能恢复 pgdata。

## ARM（飞腾 / 鲲鹏）包

本包按构建机架构产出，不能把 x86_64 包直接搬到 aarch64（sharp 是原生模块）。
在 aarch64 机器上执行：

```bash
./scripts/70-build-web.sh /path/to/multica-checkout v0.14.0
```

Go 与 PostgreSQL 由打包脚本按架构重新下载/编译；见仓库
`deploy/kylin-native/README.md`。

## 麒麟 V10 注意事项

1. **KySec 应用执行控制**：从非标准路径执行二进制可能被拦截，表现为
   `Permission denied`。把整个包放在 `/opt/multica` 这类单一目录并在安全中心
   添加信任目录，或使用 systemd 安装后的路径。
2. **不要覆盖系统 libssl**：`pg/lib/libssl.so.1.1` 只能通过
   `LD_LIBRARY_PATH` 命中。绝不能拷到 `/usr/lib64`，否则会影响 ssh/curl。
3. **glibc**：麒麟服务器版 2.28 是底线，包内 Node 官方构建要求 ≥ 2.28。

## 已知限制

- 无 `psql` / `pg_dump` / `createdb`：建库走 `postgres --single`，备份走冷备。
- 包内 PostgreSQL 使用 `trust` 认证且只监听 127.0.0.1；不要直接把 54329
  暴露到网络。
- 首页 GitHub release 信息在无外网时可能 403，只影响一行日志。
- 前端构建默认跳过 TypeScript 检查；需要时单独运行
  `pnpm --filter @multica/web typecheck`。

## 校验

```bash
cat VERSION
cd .. && sha256sum -c multica-native-<tag>-linux-<arch>.tar.gz.sha256
cd multica-native && file bin/server    # statically linked
curl -s http://127.0.0.1:8080/readyz
```
