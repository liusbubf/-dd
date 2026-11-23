#!/usr/bin/env bash
# 一键公网部署：生成生产配置 -> 构建镜像 -> 启动 -> 等待健康检查 -> 输出访问地址。
#
# 前置条件：
#   1) 一台有公网 IP 的 Linux 服务器（2C4G 起），已装 Docker + Docker Compose v2
#   2) 已把域名 A 记录解析到该服务器，服务器 80/443 端口放行
#
# 用法（仓库根目录）：
#   bash deploy/scripts/deploy-prod.sh              # 首次：自动生成 .env（需先填 DOMAIN）
#   bash deploy/scripts/deploy-prod.sh --rebuild    # 强制重建镜像后重启
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
PROD_DIR="$ROOT/deploy/prod"
ENV_FILE="$PROD_DIR/.env"
COMPOSE=(docker compose -f "$PROD_DIR/docker-compose.prod.yml" --env-file "$ENV_FILE")
COMPOSE_CMD="docker compose -f deploy/prod/docker-compose.prod.yml --env-file deploy/prod/.env"

log() { printf '\033[1;36m==> %s\033[0m\n' "$*"; }
die() { printf '\033[1;31m错误：%s\033[0m\n' "$*" >&2; exit 1; }

# ---------- 0. 依赖检查 ----------
command -v docker >/dev/null 2>&1 || die "未安装 Docker，请先安装：https://docs.docker.com/engine/install/"
docker compose version >/dev/null 2>&1 || die "未安装 Docker Compose v2（docker compose 子命令不可用）"
docker info >/dev/null 2>&1 || die "当前用户无法访问 Docker（试试 sudo，或把用户加入 docker 组）"

# ---------- 1. 生成生产配置 ----------
if [ ! -f "$ENV_FILE" ]; then
  log "首次部署：从 .env.example 生成 deploy/prod/.env，并填入随机密钥"
  cp "$PROD_DIR/.env.example" "$ENV_FILE"

  gen_hex() { openssl rand -hex "${1:-32}" 2>/dev/null || head -c "${1:-32}" /dev/urandom | od -An -tx1 | tr -d ' \n'; }
  gen_pwd() { openssl rand -base64 18 2>/dev/null | tr '+/' '-_' | tr -d '=' || head -c 18 /dev/urandom | base64 | tr '+/' '-_'; }

  pg_pwd="$(gen_hex 16)"
  jwt="$(gen_hex 32)"
  admin_pwd="$(gen_pwd)"

  sed -i "s|^POSTGRES_PASSWORD=.*|POSTGRES_PASSWORD=${pg_pwd}|" "$ENV_FILE"
  sed -i "s|^CLOUD_JWT_SECRET=.*|CLOUD_JWT_SECRET=${jwt}|" "$ENV_FILE"
  sed -i "s|^CLOUD_ADMIN_PASSWORD=.*|CLOUD_ADMIN_PASSWORD=${admin_pwd}|" "$ENV_FILE"
  chmod 600 "$ENV_FILE"

  echo ""
  echo "  已生成：$ENV_FILE"
  echo "  初始管理员：admin / ${admin_pwd}"
  echo "  （口令已写入该文件，请妥善保存；如需修改，改完重新执行本脚本即可）"
  echo ""
  die "请先编辑 $ENV_FILE，把 DOMAIN 改成你的域名（并确认已解析到本机），再重新运行本脚本"
fi

# shellcheck disable=SC1090
set -a; . "$ENV_FILE"; set +a

[ -n "${DOMAIN:-}" ] || die "deploy/prod/.env 中 DOMAIN 未设置"
case "${DOMAIN:-}" in
  cloud.example.com) die "请把 deploy/prod/.env 中的 DOMAIN 改成真实域名（或 :80 走纯 HTTP）" ;;
  *example.com*)     die "DOMAIN 仍是示例域名：${DOMAIN}" ;;
esac
case "${CLOUD_JWT_SECRET:-}" in ""|CHANGE_ME*) die "CLOUD_JWT_SECRET 未设置（删掉 deploy/prod/.env 重新运行本脚本可自动生成）" ;; esac
case "${CLOUD_ADMIN_PASSWORD:-}" in ""|CHANGE_ME*|admin123) die "CLOUD_ADMIN_PASSWORD 仍是默认值，生产环境会拒绝启动" ;; esac
case "${POSTGRES_PASSWORD:-}" in ""|CHANGE_ME*) die "POSTGRES_PASSWORD 未设置" ;; esac
case "${ACME_EMAIL:-}" in
  ""|*example.com) die "请在 deploy/prod/.env 中填写真实的 ACME_EMAIL（证书通知邮箱）" ;;
esac

if [ "${DOMAIN}" = ":80" ]; then
  BASE_URL="http://$(curl -fsS --max-time 5 https://api.ipify.org 2>/dev/null || echo 127.0.0.1)"
else
  BASE_URL="https://${DOMAIN}"
fi

# ---------- 2. 构建并启动 ----------
if [ "${1:-}" = "--rebuild" ]; then
  log "清理旧容器并重建镜像"
  "${COMPOSE[@]}" down --remove-orphans
  "${COMPOSE[@]}" build --pull
fi

log "启动服务（postgres -> backend -> frontend -> caddy）"
"${COMPOSE[@]}" up -d --build --remove-orphans

# ---------- 3. 等就绪 ----------
log "等待服务就绪（首次启动要建表 + 播种管理员，证书签发也在这段时间完成）"
ready=0
for _ in $(seq 1 60); do
  if curl -fsS --max-time 5 "${BASE_URL}/api/health" >/dev/null 2>&1 \
     || curl -fsS --max-time 5 "http://127.0.0.1/api/health" >/dev/null 2>&1; then
    ready=1; break
  fi
  sleep 5
done

if [ "$ready" -ne 1 ]; then
  echo ""
  echo "服务已启动但健康检查未在 5 分钟内通过，请查看日志排查："
  echo "  ${COMPOSE_CMD} logs --tail=100 backend"
  echo "  ${COMPOSE_CMD} logs --tail=50 caddy    # 证书签发失败通常在这里"
  exit 1
fi

# ---------- 4. 输出结果 ----------
echo ""
printf '\033[1;32m部署完成\033[0m\n'
echo "  访问地址：${BASE_URL}"
echo "  API 文档：${BASE_URL}/docs"
echo "  登录账号：${CLOUD_ADMIN_USERNAME:-admin}"
echo "  登录口令：${CLOUD_ADMIN_PASSWORD}（同时保存在 deploy/prod/.env）"
echo ""
echo "常用运维命令："
echo "  ${COMPOSE_CMD} ps"
echo "  ${COMPOSE_CMD} logs -f --tail=100 backend"
echo "  ${COMPOSE_CMD} restart backend"
echo "  更新代码：git pull && bash deploy/scripts/deploy-prod.sh --rebuild"
