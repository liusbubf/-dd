# 部署说明 —— X86 云手机平台 Demo

本目录是**部署层**：Docker 编排 + Redroid 实例脚本 + STF 群控 + 宿主机准备 + iOS 皮肤流程。
后端（FastAPI）与前端（Vue）源码分别在 `../backend`、`../frontend`，本层不改它们的业务代码。

平台支持两种设备后端（由 `CLOUD_DEVICE_BACKEND` 切换）：

- **simulator（默认）**：无需 Docker/内核模块/adb，任意平台（macOS/Windows/Linux）即可跑通
  §1 主流程闭环的全部 8 条验收，用于演示与联调。
- **redroid**：真实 Docker + Redroid + adb，仅 Linux 宿主机，是最终形态。

---

## 端口约定（全栈自洽）

| 服务 | 端口 | 说明 |
|---|---|---|
| 后端 backend | **8000** | uvicorn，API 前缀 `/api`，WebSocket `/api/ws`，健康 `/api/health` |
| 前端 frontend | **5173**（宿主）→ 80（容器 nginx） | nginx 反代 `/api`、`/api/ws` 到 backend:8000 |
| PostgreSQL | **5432** | 主库，账号库名均为 `cloud` |
| Redis | **6379** | 预留（会话/广播/批量队列位） |
| Redroid 实例 | **5555 + device_id** | 与后端一致：容器 `redroid_{id}`，宿主端口 5555+id |
| STF Web | **7100** | 群控后台 |
| STF provider | 7400–7500 | 投屏/控制端口段 |
| RethinkDB | **8080 / 28015** | STF 的库（Web / 驱动） |

---

## 场景 0：公网部署（Caddy 自动 HTTPS，对外可访问）

面向「一台有公网 IP 的 Linux 服务器 + 一个域名」，一条命令起全套并自动签发证书。

前置：Ubuntu 22.04+ / 2C4G 起，已装 Docker 与 Compose v2；域名 A 记录已指向该服务器；
云厂商安全组放行 **80 / 443**。

```bash
# 1) 首次运行：自动生成 deploy/prod/.env（含随机 JWT 密钥、数据库口令、管理员口令）
bash deploy/scripts/deploy-prod.sh
#    按提示编辑 deploy/prod/.env，把 DOMAIN / ACME_EMAIL 改成真实值后再次执行
bash deploy/scripts/deploy-prod.sh

# 2) 之后更新代码
git pull && bash deploy/scripts/deploy-prod.sh --rebuild
```

组成（`deploy/prod/docker-compose.prod.yml`）：

| 服务 | 对外 | 说明 |
|---|---|---|
| caddy | **80 / 443** | 自动申请续期 Let's Encrypt 证书，反代到 frontend:80 |
| frontend | 否（内网） | nginx 托管 dist，反代 `/api`、`/api/ws` 到 backend:8000 |
| backend | 否（内网） | FastAPI，`CLOUD_DEBUG=false`，强制校验非默认密钥/口令 |
| postgres | 否（内网） | 数据卷 `postgres_data` 持久化 |

要点：
- 生产口令全部随机生成并写入 `deploy/prod/.env`（权限 600，已被 `.gitignore` 忽略，不会入库）。
- 只有服务器本身有公网 IP 才能签证书；纯 IP 无域名时把 `DOMAIN` 设为 `:80` 走 HTTP（不推荐，登录凭据会明文传输）。
- 切换真实云手机仍是改 `CLOUD_DEVICE_BACKEND=redroid`，并按场景 B 挂载 `/var/run/docker.sock` 与内核模块。
- 证书签发失败先看 `docker compose -f deploy/prod/docker-compose.prod.yml logs -f caddy`，多数是 DNS 未生效或 80 端口被占。

---

## 场景 A：simulator demo（任意主机，推荐先跑这个）

一条命令拉起 postgres + redis + backend + frontend：

```bash
cd ..                       # 到仓库根目录（docker-compose.yml 所在）
docker compose up -d --build

# 打开：
#   前端管理系统   http://localhost:5173
#   后端 API 文档  http://localhost:8000/docs
#   初始管理员     admin / admin123
```

说明：
- 后端默认 `CLOUD_DEVICE_BACKEND=simulator`，无需任何安卓/Docker-in-Docker。
- 数据库自动指向 compose 内的 postgres（`postgresql+asyncpg://cloud:cloud@postgres:5432/cloud`）。
- 前端由 nginx 托管并反代 `/api`、`/api/ws`，前后端同源，无需额外 CORS 配置。

> 注：`../frontend` 需存在标准 Vite 工程（`package.json` + `npm run build` 产出 `dist/`）。
> 若前端源码尚未落地，可先只起后端做 API 联调：`docker compose up -d --build postgres redis backend`。

停止 / 清库：

```bash
docker compose down          # 停服务，保留数据卷
docker compose down -v       # 连同 postgres/redis 数据卷一起删
```

---

## 场景 B：真实 Redroid（Linux 宿主机）

### B1. 宿主机就绪（PoC D2）

```bash
cd deploy/scripts
chmod +x host-setup.sh
sudo ./host-setup.sh         # 装 binder/ashmem 内核模块 + docker + adb + scrcpy，并校验
```

### B2. 起云手机实例（PoC D3/D9，一机一码）

```bash
cd deploy/redroid
chmod +x start-instance.sh batch-start.sh

# 单台（Intel/AMD 核显用 --gpu-mode host；NVIDIA/无核显用 guest）
./start-instance.sh --id 0 --model "Pixel 6" --brand google --width 720 --height 1280 --dpi 320
scrcpy -s localhost:5555     # 看画面

# 批量起 10 台（端口/数据目录/机型各自独立）
./batch-start.sh -n 10
```

### B3.（可选）套 iOS 皮肤（D2）

见 `deploy/ios-skin/README.md`：对目标实例 `adb install` Lawnchair fork + 图标包 + 壁纸。

### B4. 群控投屏（PoC D6/D7）

```bash
cd deploy/stf
# 先让宿主连上要纳管的实例
for p in 5555 5556 5557; do adb connect localhost:$p; done
adb devices
# 拉起 STF + RethinkDB（host 网络共享宿主 adb server）
HOST_IP=$(hostname -I | awk '{print $1}') docker compose -f docker-compose.stf.yml up -d
echo "打开 http://$HOST_IP:7100"
```

### B5. 把后端切到 redroid

两种方式，任选其一：

**方式一：后端直接跑在宿主机（推荐，最稳）**
```bash
cd backend
export CLOUD_DEVICE_BACKEND=redroid
export CLOUD_REDROID_GPU_MODE=host          # Intel/AMD 核显；NVIDIA 用 guest
export CLOUD_REDROID_DATA_DIR=/data/redroid
export CLOUD_DATABASE_URL=postgresql+asyncpg://cloud:cloud@localhost:5432/cloud
uvicorn app.main:app --host 0.0.0.0 --port 8000
```
后端会用 Docker SDK 起 `redroid_{id}` 容器（宿主端口 5555+id），并用 adb 下发操控。

**方式二：后端仍在 compose 容器内**
编辑根目录 `docker-compose.yml` 的 `backend` 段：把 `CLOUD_DEVICE_BACKEND` 改为 `redroid`，
并取消该段中 `volumes`（挂 `/var/run/docker.sock` 与 `/data/redroid`）与 `network_mode: host`
的注释（详见 compose 文件内说明）。注意 `network_mode: host` 与 `ports` 互斥，二选一。

### B6. 密度压测（PoC D10 / 计划 D19）

```bash
cd deploy/scripts
chmod +x density-test.sh
./density-test.sh -n 20 --gpu-mode host     # 起 20 台 720p，打印 docker stats + free -h
./density-test.sh --cleanup                 # 压测后清理
```

---

## 目录结构

```
deploy/
├── README.md                     # 本文
├── nginx/
│   └── default.conf              # 前端 nginx 反代 /api、/api/ws -> backend:8000
├── redroid/
│   ├── props-template.env        # 一机一码 props 模板（机型/序列号/分辨率/GPU/代理）
│   ├── start-instance.sh         # 起单台实例（props 注入 + adb connect，对齐后端）
│   └── batch-start.sh            # 批量起 N 台（端口/数据目录/机型各异）
├── stf/
│   └── docker-compose.stf.yml    # STF/DeviceFarmer + RethinkDB，纳管 redroid
├── scripts/
│   ├── host-setup.sh             # Ubuntu 宿主就绪：内核模块 + docker + adb + scrcpy
│   └── density-test.sh           # 批量 20 台 720p，docker stats + free -h
└── ios-skin/
    └── README.md                 # iOS 皮肤应用流程（Lawnchair fork + 图标 + 壁纸 + Dock）

# 另外（在各自目录，供 compose 构建）：
../docker-compose.yml             # 整套 demo 栈（postgres/redis/backend/frontend）
../backend/Dockerfile             # 后端镜像（python:3.12-slim + uvicorn:8000）
../frontend/Dockerfile            # 前端镜像（node:22 + pnpm 构建 -> nginx:alpine 托管）
```

---

## 验收清单映射（§5「主流程跑通」8 条 → 本层支撑点）

| # | 验收项 | 由什么支撑 |
|---|---|---|
| 1 | 登录 | backend 鉴权 + frontend（compose 场景 A 一键起） |
| 2 | 建机（显示 iOS 皮肤） | `redroid/start-instance.sh` / `batch-start.sh` + `ios-skin/README.md` |
| 3 | 开网页 | 实例内 Chromium/WebView（start-instance 末尾 `am start VIEW` 已验证路径） |
| 4 | 独立身份（标识/IP/指纹各异） | `props-template.env` + 后端 `fingerprint.py` 注入；`--proxy` 独立出口 |
| 5 | 投屏预览（Web & PC 多画面） | `stf/docker-compose.stf.yml`（minicap）+ 后端 WS `/api/ws` 预览帧 |
| 6 | 单台操控 | STF minitouch + 后端 `/api/devices/{id}/control/*` |
| 7 | 批量同步（1 控 N） | 后端 `/api/batch/*` + `batch-start.sh` 起的多实例 |
| 8 | App 端 + 脚本 | 复用后端 API；脚本引擎见计划 D13（Airtest，PoC D8） |

> 说明：simulator 后端即可端到端演示以上 8 条（画面为渲染帧）；redroid 后端把「画面」换成
> 真实安卓，其余链路一致。这正是「本月每一块都是全量方案真子集」的落点。
