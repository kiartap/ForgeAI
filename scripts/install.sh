#!/usr/bin/env bash
# ============================================================================
# ForgeAI 一键安装脚本（Linux / Windows 单文件）
#
# 用法：
#   Linux/macOS : bash install.sh
#   Windows     : 在 PowerShell 中运行 install.ps1（薄壳，调用本文件内嵌的 Windows 实现），
#                 或在 Git Bash 中运行 bash install.sh
#
# 功能：
#   1. 选择安装模式：Docker（隔离，推荐）或 原生直装（独立可执行文件，无需 Docker）
#   2. 自动补全缺失环境（curl/tar/git、Docker、Compose 等），安装前展示命令与所需权限
#   3. 生成访问 Token，启动服务并检测公网可达性：有公网给出公网地址，否则给出内网地址
#   4. 数据目录固定为 <安装目录>/data，工作区为 <安装目录>/workspace，后续更新不丢失
#
# 可选参数：
#   --mode docker|native   直接指定模式（跳过菜单）
#   --port <port>          访问端口（默认 8787，被占用时自动顺延）
#   --token <token>        指定访问 Token（默认随机生成并复用已有 Token）
#   --home <dir>           安装目录（默认 ~/ForgeAI，或环境变量 FORGEAI_HOME）
#   --public               强制按公网地址展示（跳过自动检测）
#   --no-upnp              不使用 UPnP 尝试端口映射
#   --yes, -y              自动确认安装计划
#   --help, -h             显示帮助
#
# 环境变量：
#   FORGEAI_HOME           安装目录
#   FORGEAI_REPO           GitHub 仓库（默认 kiartap/ForgeAI）
#   FORGEAI_ASSET_BASE     自定义发布资源下载前缀（镜像/内网测试用）
#   FORGEAI_RELEASE_TAG    指定版本号（用于展示/记录，默认取 latest）
# ============================================================================
set -uo pipefail

# Windows（Git Bash / MSYS / Cygwin）：本文件内嵌了 PowerShell 实现，自动切换过去
case "$(uname -s 2>/dev/null || echo unknown)" in
  MINGW*|MSYS*|CYGWIN*)
    if command -v powershell.exe >/dev/null 2>&1; then
      _tmp="${TMPDIR:-/tmp}/forgeai-install-$$.ps1"
      awk '/^#__FORGEAI_PS_START__$/{f=1;next} /^#__FORGEAI_PS_END__$/{f=0} f' "$0" > "$_tmp"
      _win_tmp="$_tmp"
      if command -v cygpath >/dev/null 2>&1; then _win_tmp="$(cygpath -w "$_tmp")"; fi
      powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$_win_tmp" "$@"
      _rc=$?
      rm -f "$_tmp"
      exit $_rc
    else
      echo "检测到 Windows 但未找到 powershell.exe。请在 PowerShell 中运行 install.ps1。" >&2
      exit 1
    fi
    ;;
esac

# ------------------------------ 基础样式 ------------------------------------
if [ -t 1 ]; then
  C_RESET=$'\033[0m'; C_BOLD=$'\033[1m'; C_DIM=$'\033[2m'
  C_BLUE=$'\033[38;5;33m'; C_GREEN=$'\033[38;5;35m'; C_YELLOW=$'\033[38;5;172m'; C_RED=$'\033[38;5;160m'
else
  C_RESET=""; C_BOLD=""; C_DIM=""; C_BLUE=""; C_GREEN=""; C_YELLOW=""; C_RED=""
fi
step() { printf '%s==>%s %s\n' "$C_BLUE$C_BOLD" "$C_RESET" "$*"; }
ok()   { printf '%s[OK]%s %s\n' "$C_GREEN" "$C_RESET" "$*"; }
warn() { printf '%s[!]%s %s\n' "$C_YELLOW" "$C_RESET" "$*" >&2; }
die()  { printf '%s[错误]%s %s\n' "$C_RED" "$C_RESET" "$*" >&2; exit 1; }
hr()   { printf '%s------------------------------------------------------------%s\n' "$C_DIM" "$C_RESET"; }

FORGEAI_REPO="${FORGEAI_REPO:-kiartap/ForgeAI}"
FORGEAI_HOME="${FORGEAI_HOME:-$HOME/ForgeAI}"
MODE=""; PORT_ARG=""; TOKEN_ARG=""; ASSUME_YES=0; FORCE_PUBLIC=0; NO_UPNP=0
LANG_CN=1

usage() {
  sed -n '2,32p' "$0" | sed 's/^# \{0,1\}//'
}

while [ $# -gt 0 ]; do
  case "$1" in
    --mode|-m) MODE="${2:-}"; shift 2 ;;
    --port|-p) PORT_ARG="${2:-}"; shift 2 ;;
    --token) TOKEN_ARG="${2:-}"; shift 2 ;;
    --home) FORGEAI_HOME="${2:-}"; shift 2 ;;
    --public) FORCE_PUBLIC=1; shift ;;
    --no-upnp) NO_UPNP=1; shift ;;
    --yes|-y) ASSUME_YES=1; shift ;;
    --help|-h) usage; exit 0 ;;
    *) die "未知参数：$1（使用 --help 查看用法）" ;;
  esac
done

case "$(uname -s)" in
  Linux) : ;;
  Darwin) die "macOS 暂未提供一键安装包，请使用 Docker 模式并手动执行 docker compose up -d，或参考 docs/HEADLESS.md。" ;;
  *) die "不支持的系统：$(uname -s)" ;;
esac

if [ "$(id -u)" -ne 0 ]; then SUDO="sudo"; else SUDO=""; fi
ARCH="$(uname -m)"
case "$ARCH" in
  x86_64|amd64) ARCH_TAG="x64" ;;
  aarch64|arm64) ARCH_TAG="arm64" ;;
  *) ARCH_TAG="$ARCH" ;;
esac

ENV_FILE="$FORGEAI_HOME/.env"
PID_FILE="$FORGEAI_HOME/data/forgeai.pid"

# ------------------------------ 交互选择 ------------------------------------
choose_mode() {
  if [ -n "$MODE" ]; then
    case "$MODE" in
      docker|native) return ;;
      1) MODE=docker; return ;;
      2) MODE=native; return ;;
      *) die "--mode 只能是 docker 或 native" ;;
    esac
  fi
  printf '\n%sForgeAI 一键安装%s\n' "$C_BOLD" "$C_RESET"
  hr
  printf '  %s1)%s Docker 模式（推荐）  容器隔离运行，自动安装/启动 Docker，数据卷持久化\n' "$C_BOLD" "$C_RESET"
  printf '  %s2)%s 原生直装（无需 Docker）下载官方预编译无头服务，装完即用，自动补全运行环境\n' "$C_BOLD" "$C_RESET"
  printf '  %s3)%s 退出\n' "$C_BOLD" "$C_RESET"
  hr
  local choice=""
  read -r -p "请选择安装模式 [1/2/3]: " choice || true
  case "${choice:-}" in
    1) MODE=docker ;;
    2) MODE=native ;;
    3|q|Q) echo "已取消。"; exit 0 ;;
    *) die "无效选择：${choice:-空}" ;;
  esac
}
choose_mode

# ------------------------------ 工具函数 ------------------------------------
have() { command -v "$1" >/dev/null 2>&1; }

PKG_MGR=""
detect_pkg_mgr() {
  if have apt-get; then PKG_MGR=apt
  elif have dnf; then PKG_MGR=dnf
  elif have yum; then PKG_MGR=yum
  elif have pacman; then PKG_MGR=pacman
  elif have zypper; then PKG_MGR=zypper
  elif have apk; then PKG_MGR=apk
  else PKG_MGR=""; fi
}
detect_pkg_mgr

# 安装系统包（调用前已在计划中展示且获得确认）
pkg_install() {
  [ $# -eq 0 ] && return 0
  if [ -z "$PKG_MGR" ]; then
    die "未识别的包管理器，请手动安装：$*"
  fi
  if [ "$PKG_MGR" = "apt" ]; then
    $SUDO apt-get update -y
    $SUDO env DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends "$@"
  elif [ "$PKG_MGR" = "dnf" ]; then
    $SUDO dnf install -y "$@"
  elif [ "$PKG_MGR" = "yum" ]; then
    $SUDO yum install -y "$@"
  elif [ "$PKG_MGR" = "pacman" ]; then
    $SUDO pacman -Sy --noconfirm "$@"
  elif [ "$PKG_MGR" = "zypper" ]; then
    $SUDO zypper --non-interactive install "$@"
  elif [ "$PKG_MGR" = "apk" ]; then
    $SUDO apk add --no-cache "$@"
  fi
}

# 按包管理器把通用包名映射为系统包名
pkg_name() {
  case "$PKG_MGR:$1" in
    *:curl) echo curl ;;
    *:tar) echo tar ;;
    *:gzip) echo gzip ;;
    *:git) echo git ;;
    *:unzip) echo unzip ;;
    *:ca-certificates) if [ "$PKG_MGR" = "apk" ]; then echo ca-certificates; else echo ca-certificates; fi ;;
    apt:miniupnpc) echo miniupnpc ;;
    dnf:miniupnpc|yum:miniupnpc|zypper:miniupnpc) echo miniupnpc ;;
    pacman:miniupnpc) echo miniupnpc ;;
    apk:miniupnpc) echo miniupnpc ;;
    *:miniupnpc) echo miniupnpc ;;
    *) echo "$1" ;;
  esac
}

# 确保基础命令存在，缺失则安装
ensure_cmds() {
  local missing=() c p
  local pkgs=()
  for c in "$@"; do
    have "$c" && continue
    missing+=("$c")
    pkgs+=("$(pkg_name "$c")")
  done
  if [ ${#pkgs[@]} -gt 0 ]; then
    step "补全基础命令：${missing[*]}（需要系统包管理权限${SUDO:+，将使用 sudo}）"
    pkg_install "${pkgs[@]}"
    for c in "${missing[@]}"; do have "$c" || die "安装后仍找不到命令：$c"; done
  fi
}

gen_token() {
  # 24 字节随机数 → 48 位十六进制，URL/Shell 均安全
  if have od && [ -r /dev/urandom ]; then
    od -An -N24 -tx1 /dev/urandom | tr -d ' \n'
  elif have openssl; then
    openssl rand -hex 24
  else
    date +%s%N | sha256sum | cut -c1-48
  fi
}

is_private_ip() {
  local ip="$1"
  echo "$ip" | grep -Eq '^(10\.|127\.|192\.168\.|169\.254\.|172\.(1[6-9]|2[0-9]|3[01])\.|100\.(6[4-9]|[7-9][0-9]|1[01][0-9]|12[0-7])\.|0\.)'
}
is_ipv4() { echo "$1" | grep -Eq '^([0-9]{1,3}\.){3}[0-9]{1,3}$'; }

lan_ipv4() {
  local ip=""
  if have hostname; then
    ip="$(hostname -I 2>/dev/null | tr ' ' '\n' | grep -E '^[0-9]+(\.[0-9]+){3}$' | grep -v '^127\.' | head -1 || true)"
  fi
  if [ -z "$ip" ] && have ip; then
    ip="$(ip -4 route get 1.1.1.1 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="src"){print $(i+1); exit}}' || true)"
  fi
  echo "$ip"
}

public_ipv4() {
  local ip="" u
  for u in "http://api.ipify.org" "https://ifconfig.me/ip" "https://ipinfo.io/ip"; do
    ip="$(curl -4 -fsS --max-time 6 "$u" 2>/dev/null | tr -d ' \r\n' || true)"
    if is_ipv4 "$ip" && ! is_private_ip "$ip"; then echo "$ip"; return 0; fi
  done
  echo ""
}

# 尝试从公网抓取本机服务页面（第三方只读代理），验证公网端口是否可达
probe_public_reachable() {
  local pub="$1" port="$2" body=""
  body="$(curl -fsSL --max-time 12 "https://r.jina.ai/http://${pub}:${port}/" 2>/dev/null || true)"
  case "$body" in
    *ForgeAI*) return 0 ;;
    *) return 1 ;;
  esac
}

# 输出：第一行 public|lan，第二行 主访问地址，第三行 备选内网地址（可能为空），第四行 公网 IP（可能为空）
detect_access() {
  local port="$1" lan pub url="" alt="" kind="lan" reachable=0
  lan="$(lan_ipv4)"
  [ -z "$lan" ] && lan="127.0.0.1"
  pub="$(public_ipv4)"
  alt="http://${lan}:${port}"
  if [ "$FORCE_PUBLIC" = "1" ] && [ -n "$pub" ]; then
    kind="public"; reachable=1
  elif [ -n "$pub" ]; then
    if ! is_private_ip "$lan"; then
      reachable=1
    elif [ "$NO_UPNP" != "1" ] && have upnpc; then
      if upnpc -a "$lan" "$port" "$port" TCP >/dev/null 2>&1; then
        printf '%s[OK]%s 已通过 UPnP 在路由器上添加端口映射：%s:%s -> %s:%s\n' "$C_GREEN" "$C_RESET" "$pub" "$port" "$lan" "$port" >&2
        reachable=1
      fi
    fi
    if [ "$reachable" != "1" ]; then
      if probe_public_reachable "$pub" "$port"; then reachable=1; fi
    fi
    if [ "$reachable" = "1" ]; then kind="public"; fi
  fi
  if [ "$kind" = "public" ]; then
    url="http://${pub}:${port}"
  else
    url="http://${lan}:${port}"
  fi
  if [ "$alt" = "$url" ]; then alt=""; fi
  printf '%s\n%s\n%s\n%s\n' "$kind" "$url" "$alt" "$pub"
}

port_free() {
  local p="$1"
  if have ss; then
    if ss -ltn 2>/dev/null | awk '{print $4}' | grep -Eq "[:.]${p}$"; then return 1; fi
    return 0
  elif have lsof; then
    if lsof -iTCP:"$p" -sTCP:LISTEN -P -n >/dev/null 2>&1; then return 1; fi
    return 0
  else
    if (echo >/dev/tcp/127.0.0.1/"$p") >/dev/null 2>&1; then return 1; fi
    return 0
  fi
}

# 判断端口是否由本安装目录的 ForgeAI Docker 容器占用（重装时保留原端口）
docker_port_self() {
  local p="$1" out=""
  have docker || return 1
  out="$(docker ps --filter 'name=^/forgeai$' --format '{{.Ports}}' 2>/dev/null || true)"
  [ -n "$out" ] || out="$($SUDO docker ps --filter 'name=^/forgeai$' --format '{{.Ports}}' 2>/dev/null || true)"
  case "$out" in
    *":${p}->"*) return 0 ;;
    *) return 1 ;;
  esac
}

http_code() {
  curl -s -o /dev/null -w '%{http_code}' --max-time 2 "$1" 2>/dev/null || true
}

wait_health() {
  local port="$1" tries="${2:-60}" i=0 code=""
  while [ "$i" -lt "$tries" ]; do
    code="$(http_code "http://127.0.0.1:${port}/")"
    case "$code" in 200|301|302|401) return 0 ;; esac
    sleep 2; i=$((i + 1))
  done
  return 1
}

# ------------------------------ 读取已有配置 --------------------------------
declare -A OLD_ENV=()
if [ -f "$ENV_FILE" ]; then
  set -a
  # shellcheck disable=SC1090
  . "$ENV_FILE" 2>/dev/null || true
  set +a
  for k in FORGEAI_MODE FORGEAI_PORT FORGEAI_TOKEN FORGEAI_VERSION FORGEAI_RUNTIME FORGEAI_SRC FORGEAI_ACCESS_URL FORGEAI_ACCESS_KIND FORGEAI_DATA_DIR FORGEAI_WORKSPACE FORGEAI_INSTALLED_AT; do
    [ -n "${!k:-}" ] && OLD_ENV["$k"]="${!k}"
  done
fi

# 选择端口：优先参数，其次已有配置，其次 8787；被非 ForgeAI 占用则顺延
SELF_RUNNING=0
if [ -f "$PID_FILE" ] && kill -0 "$(cat "$PID_FILE" 2>/dev/null || echo 0)" 2>/dev/null; then SELF_RUNNING=1; fi
PORT="${PORT_ARG:-${OLD_ENV[FORGEAI_PORT]:-8787}}"
if ! [[ "$PORT" =~ ^[0-9]+$ ]] || [ "$PORT" -lt 1 ] || [ "$PORT" -gt 65535 ]; then
  die "无效端口：$PORT"
fi
if [ "$SELF_RUNNING" != "1" ] && ! port_free "$PORT"; then
  if [ "${OLD_ENV[FORGEAI_MODE]:-}" = "docker" ] && docker_port_self "$PORT"; then
    SELF_RUNNING=1
  else
    warn "端口 $PORT 已被其他程序占用，自动寻找可用端口…"
    while ! port_free "$PORT" && [ "$PORT" -lt 65000 ]; do PORT=$((PORT + 1)); done
    ok "改用端口：$PORT"
  fi
fi

# Token：参数优先，否则复用已有，否则随机生成
if [ -n "$TOKEN_ARG" ]; then
  TOKEN="$TOKEN_ARG"
elif [ -n "${OLD_ENV[FORGEAI_TOKEN]:-}" ]; then
  TOKEN="${OLD_ENV[FORGEAI_TOKEN]:-}"
else
  TOKEN="$(gen_token)"
fi
[ -n "$TOKEN" ] || die "Token 生成失败"

INSTALLED_AT="${OLD_ENV[FORGEAI_INSTALLED_AT]:-$(date '+%Y-%m-%d %H:%M:%S')}"
DATA_DIR="$FORGEAI_HOME/data"
WORKSPACE_DIR="$FORGEAI_HOME/workspace"

# ------------------------------ 安装计划展示 --------------------------------
NEED_CURL=0; have curl || NEED_CURL=1
NEED_TAR=0; have tar || NEED_TAR=1
NEED_GZIP=0; have gzip || NEED_GZIP=1
NEED_DOCKER=0; have docker || NEED_DOCKER=1
NEED_COMPOSE=0
if have docker && docker compose version >/dev/null 2>&1; then NEED_COMPOSE=0; else NEED_COMPOSE=1; fi
if [ "$MODE" = "native" ] && [ "$ARCH_TAG" != "x64" ]; then
  warn "当前架构 $ARCH 暂无官方预编译包，原生模式将回退为源码运行（需要 git 与 Dart SDK）。"
fi
NEED_GIT=0; have git || NEED_GIT=1
NEED_UPNPC=0
if [ "$MODE" = "docker" ] && [ "$NO_UPNP" != "1" ] && ! have upnpc && [ -n "$PKG_MGR" ]; then NEED_UPNPC=1; fi

printf '\n'
step "安装计划"
hr
printf '  安装模式  : %s\n' "$([ "$MODE" = docker ] && echo 'Docker 模式（容器隔离，数据卷持久化）' || echo '原生直装（独立可执行文件，无需 Docker）')"
printf '  安装目录  : %s\n' "$FORGEAI_HOME"
printf '  数据目录  : %s（密钥/模型配置/Token 密文/机器种子，更新不丢失）\n' "$DATA_DIR"
printf '  工作区目录: %s（项目文件）\n' "$WORKSPACE_DIR"
printf '  访问端口  : %s\n' "$PORT"
printf '  访问 Token: %s（已生成，安装完成后会再次展示）\n' "$TOKEN"
printf '\n  将执行的操作与权限：\n'
if [ "$MODE" = "docker" ]; then
  printf '    - 创建目录与 .env（Token 权限 600，仅当前用户可读）\n'
  printf '    - 生成 docker-compose.yml（端口 0.0.0.0:%s，挂载 ./data 与 ./workspace）\n' "$PORT"
  if [ "$NEED_DOCKER" = "1" ]; then
    printf '    - 安装 Docker Engine：curl -fsSL https://get.docker.com | sh（需要 root/sudo 权限）\n'
  fi
  if [ "$NEED_COMPOSE" = "1" ]; then
    printf '    - 补全 Docker Compose 插件：下载到 ~/.docker/cli-plugins（或 sudo 安装到 /usr/local/lib/docker/cli-plugins）\n'
  fi
  if [ "$NEED_UPNPC" = "1" ]; then
    printf '    - 可选安装 miniupnpc（UPnP 自动端口映射探测用，需要 sudo 权限）\n'
  fi
  printf '    - 拉取镜像 ghcr.io/kiartap/forgeai:latest；若镜像不可用则克隆源码本地构建（需要 git）\n'
  printf '    - 启动容器：docker compose up -d\n'
else
  if [ "$NEED_CURL$NEED_TAR$NEED_GZIP" != "000" ]; then
    printf '    - 安装基础命令（curl/tar/gzip，需要 sudo 权限）\n'
  fi
  printf '    - 下载官方预编译无头服务 forgeai-headless-linux-%s.tar.gz 到 %s/versions/\n' "$ARCH_TAG" "$FORGEAI_HOME"
  printf '    - 若官方发布资源不可用：回退为源码运行（安装 git，下载 Dart SDK 到 %s/tools，执行 dart pub get）\n' "$FORGEAI_HOME"
  printf '    - 生成启动脚本 start.sh（无需 root，后台运行，日志在 logs/server.log）\n'
fi
hr
if [ "$ASSUME_YES" != "1" ]; then
  read -r -p "确认继续？输入 yes 继续（其他键取消）: " answer || true
  if [ "${answer:-}" != "yes" ]; then echo "已取消，未做任何更改。"; exit 0; fi
fi

# ------------------------------ 创建目录 ------------------------------------
umask 077
mkdir -p "$FORGEAI_HOME" "$DATA_DIR" "$WORKSPACE_DIR" "$FORGEAI_HOME/logs" "$FORGEAI_HOME/versions"
chmod 700 "$DATA_DIR" 2>/dev/null || true

write_env() {
  local runtime="$1" src="$2" version="$3" url="$4" kind="$5" public_url="$6" lan_url="$7"
  local mode="$8"
  local tmp="$ENV_FILE.tmp"
  {
    echo "# ForgeAI 运行配置（由 install.sh 生成；权限 600，请勿外传）"
    echo "FORGEAI_MODE='$mode'"
    echo "FORGEAI_PORT='$PORT'"
    echo "FORGEAI_TOKEN='$TOKEN'"
    echo "FORGEAI_HOME='$FORGEAI_HOME'"
    echo "FORGEAI_DATA_DIR='$DATA_DIR'"
    echo "FORGEAI_WORKSPACE='$WORKSPACE_DIR'"
    echo "FORGEAI_RUNTIME='$runtime'"
    echo "FORGEAI_SRC='$src'"
    echo "FORGEAI_VERSION='$version'"
    echo "FORGEAI_ACCESS_URL='$url'"
    echo "FORGEAI_ACCESS_KIND='$kind'"
    echo "FORGEAI_PUBLIC_URL='$public_url'"
    echo "FORGEAI_LAN_URL='$lan_url'"
    echo "FORGEAI_INSTALLED_AT='$INSTALLED_AT'"
  } > "$tmp"
  mv "$tmp" "$ENV_FILE"
  chmod 600 "$ENV_FILE" 2>/dev/null || true
}

# ------------------------------ Docker 模式 ---------------------------------
install_docker_engine() {
  if have docker; then return 0; fi
  if [ "$(id -u)" -eq 0 ]; then
    curl -fsSL https://get.docker.com -o /tmp/forgeai-get-docker.sh || die "下载 Docker 安装脚本失败"
    sh /tmp/forgeai-get-docker.sh || die "Docker Engine 安装失败"
  else
    have sudo || die "安装 Docker 需要 root 或 sudo 权限，请以 root 身份重新运行。"
    curl -fsSL https://get.docker.com -o /tmp/forgeai-get-docker.sh || die "下载 Docker 安装脚本失败"
    sudo sh /tmp/forgeai-get-docker.sh || die "Docker Engine 安装失败"
  fi
  rm -f /tmp/forgeai-get-docker.sh
  have docker || die "Docker 安装后仍不可用，请检查 /usr/bin/docker"
}

ensure_docker_running() {
  if docker info >/dev/null 2>&1; then
    DOCKER_CMD=(docker); return 0
  fi
  if have systemctl; then
    $SUDO systemctl enable --now docker >/dev/null 2>&1 || true
  elif have service; then
    $SUDO service docker start >/dev/null 2>&1 || true
  fi
  if docker info >/dev/null 2>&1; then
    DOCKER_CMD=(docker); return 0
  fi
  if $SUDO docker info >/dev/null 2>&1; then
    DOCKER_CMD=($SUDO docker)
    warn "当前用户尚未加入 docker 组（执行 docker 需要 sudo）；已用 sudo 启动容器。"
    warn "如需免 sudo：执行 sudo usermod -aG docker \"$USER\" 后重新登录。"
    return 0
  fi
  die "Docker 服务未运行且无法启动，请检查 systemctl status docker。"
}

install_compose_plugin() {
  if docker compose version >/dev/null 2>&1 || ${DOCKER_CMD[*]} compose version >/dev/null 2>&1; then return 0; fi
  step "补全 Docker Compose 插件…"
  local asset="docker-compose-linux-x86_64"
  [ "$ARCH_TAG" = "arm64" ] && asset="docker-compose-linux-aarch64"
  local url="https://github.com/docker/compose/releases/latest/download/${asset}"
  local tmp="/tmp/${asset}"
  curl -fL --retry 3 --max-time 180 -o "$tmp" "$url" || die "下载 Docker Compose 插件失败：$url"
  chmod +x "$tmp"
  if [ "${DOCKER_CMD[0]}" = "sudo" ] || [ "$(id -u)" -eq 0 ]; then
    $SUDO mkdir -p /usr/local/lib/docker/cli-plugins
    $SUDO mv "$tmp" /usr/local/lib/docker/cli-plugins/docker-compose
  else
    mkdir -p "$HOME/.docker/cli-plugins"
    mv "$tmp" "$HOME/.docker/cli-plugins/docker-compose"
  fi
  hash -r 2>/dev/null || true
  ${DOCKER_CMD[*]} compose version >/dev/null 2>&1 || die "Docker Compose 插件安装后仍不可用"
  ok "Docker Compose 插件已就绪"
}

write_compose_file() {
  cat > "$FORGEAI_HOME/docker-compose.yml" <<'YAML'
# ForgeAI Docker 部署（由 install.sh 生成；数据持久化：./data 与 ./workspace）
services:
  forgeai:
    image: ghcr.io/kiartap/forgeai:latest
    build:
      context: ./src
      dockerfile: docker/Dockerfile
    container_name: forgeai
    restart: unless-stopped
    ports:
      - "0.0.0.0:${FORGEAI_PORT:-8787}:8787"
    environment:
      FORGEAI_ACCESS_TOKEN: ${FORGEAI_TOKEN:?FORGEAI_TOKEN 未设置，请重新运行 install.sh}
      FORGEAI_DATA_DIR: /data
    volumes:
      - ./data:/data
      - ./workspace:/workspace
YAML
  chmod 600 "$FORGEAI_HOME/docker-compose.yml" 2>/dev/null || true
}

install_docker_mode() {
  step "Docker 模式：检查运行环境…"
  if [ "$NEED_CURL" = "1" ] || [ "$NEED_TAR" = "1" ]; then
    local need=()
    [ "$NEED_CURL" = "1" ] && need+=(curl)
    [ "$NEED_TAR" = "1" ] && need+=(tar)
    pkg_install "${need[@]}"
  fi
  if [ "$NEED_DOCKER" = "1" ]; then
    step "未检测到 Docker，安装 Docker Engine（官方脚本 get.docker.com）…"
    install_docker_engine
  fi
  ok "Docker 已安装：$(docker --version 2>/dev/null || echo docker)"
  ensure_docker_running
  install_compose_plugin
  if [ "$NEED_UPNPC" = "1" ]; then
    step "安装 miniupnpc（用于公网可达时的自动端口映射）…"
    pkg_install "$(pkg_name miniupnpc)" >/dev/null 2>&1 || warn "miniupnpc 安装失败，跳过 UPnP 映射（不影响安装）。"
  fi

  write_compose_file
  : > "$ENV_FILE"; chmod 600 "$ENV_FILE"
  # 先写入基础 env（compose 需要），最后再写入完整信息
  {
    echo "FORGEAI_MODE='docker'"
    echo "FORGEAI_PORT='$PORT'"
    echo "FORGEAI_TOKEN='$TOKEN'"
    echo "FORGEAI_HOME='$FORGEAI_HOME'"
    echo "FORGEAI_DATA_DIR='$DATA_DIR'"
    echo "FORGEAI_WORKSPACE='$WORKSPACE_DIR'"
  } >> "$ENV_FILE"

  if [ "${OLD_ENV[FORGEAI_MODE]:-}" = "native" ] && [ -x "$FORGEAI_HOME/start.sh" ]; then
    step "停止旧的本地服务…"
    "$FORGEAI_HOME/start.sh" stop >/dev/null 2>&1 || true
  fi

  step "启动容器（首次会拉取镜像或本地构建，可能需要几分钟）…"
  local pulled=0
  # 必须在安装目录执行，确保 docker compose 读取同目录的 .env（FORGEAI_TOKEN 等）
  if (cd "$FORGEAI_HOME" && "${DOCKER_CMD[@]}" compose pull) >/dev/null 2>&1; then
    pulled=1
    ok "已拉取镜像 ghcr.io/kiartap/forgeai:latest"
  else
    warn "镜像拉取失败（GHCR 镜像可能未公开或网络受限），改用源码本地构建…"
  fi
  if [ "$pulled" != "1" ]; then
    ensure_cmds git curl tar
    if [ -d "$FORGEAI_HOME/src/.git" ]; then
      git -C "$FORGEAI_HOME/src" fetch --depth 1 origin main >/dev/null 2>&1 || true
      git -C "$FORGEAI_HOME/src" reset --hard origin/main >/dev/null 2>&1 || git -C "$FORGEAI_HOME/src" pull --ff-only || true
    else
      rm -rf "$FORGEAI_HOME/src"
      git clone --depth 1 "https://github.com/${FORGEAI_REPO}.git" "$FORGEAI_HOME/src" || die "克隆仓库失败，无法本地构建镜像"
    fi
    (cd "$FORGEAI_HOME" && "${DOCKER_CMD[@]}" compose build) || die "本地构建镜像失败"
  fi
  (cd "$FORGEAI_HOME" && "${DOCKER_CMD[@]}" compose up -d --remove-orphans) || die "启动容器失败"

  step "等待服务就绪…"
  if ! wait_health "$PORT" 60; then
    (cd "$FORGEAI_HOME" && "${DOCKER_CMD[@]}" compose logs --tail 40) >&2 || true
    die "服务未在预期时间内就绪，请查看上方容器日志。"
  fi

  local kind url alt pub
  { read -r kind; read -r url; read -r alt; read -r pub; } < <(detect_access "$PORT")
  local version="docker-latest"
  [ -n "${FORGEAI_RELEASE_TAG:-}" ] && version="docker-${FORGEAI_RELEASE_TAG}"
  local pub_url="" lan_url="$url"
  if [ "$kind" = "public" ]; then pub_url="$url"; lan_url="$alt"; fi
  write_env "docker" "" "$version" "$url" "$kind" "$pub_url" "$lan_url" "docker"
  write_access_file "$kind" "$url" "$alt" "$pub" "docker"
  print_summary "$kind" "$url" "$alt" "$pub" "docker" "$version"
}

# ------------------------------ 原生模式 ------------------------------------
latest_tag() {
  if [ -n "${FORGEAI_RELEASE_TAG:-}" ]; then echo "$FORGEAI_RELEASE_TAG"; return; fi
  local loc=""
  loc="$(curl -fsSI --max-time 10 "https://github.com/${FORGEAI_REPO}/releases/latest" 2>/dev/null | tr -d '\r' | awk 'tolower($1)=="location:"{print $2}' | tail -1 || true)"
  case "$loc" in
    */tag/*) basename "$loc" ;;
    *) echo "" ;;
  esac
}

asset_url() {
  local name="$1"
  if [ -n "${FORGEAI_ASSET_BASE:-}" ]; then
    echo "${FORGEAI_ASSET_BASE%/}/${name}"
  else
    echo "https://github.com/${FORGEAI_REPO}/releases/latest/download/${name}"
  fi
}

download_to() {
  local url="$1" out="$2"
  curl -fsSL --retry 2 --connect-timeout 15 --max-time 600 -o "$out" "$url"
}

write_start_script() {
  cat > "$FORGEAI_HOME/start.sh" <<'START_SH'
#!/usr/bin/env bash
# ForgeAI 启动脚本：./start.sh [start|stop|status|restart]
set -uo pipefail
HOME_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if [ ! -f "$HOME_DIR/.env" ]; then echo "未找到 $HOME_DIR/.env，请先运行 install.sh" >&2; exit 1; fi
set -a
# shellcheck disable=SC1091
. "$HOME_DIR/.env"
set +a
# 服务进程读取 FORGEAI_ACCESS_TOKEN（.env 中统一以 FORGEAI_TOKEN 保存）
export FORGEAI_ACCESS_TOKEN="${FORGEAI_TOKEN:-}"
mkdir -p "$HOME_DIR/logs" "$FORGEAI_DATA_DIR" "$FORGEAI_WORKSPACE"

build_cmd() {
  if [ "${FORGEAI_RUNTIME:-binary}" = "source" ]; then
    local dart="$HOME_DIR/tools/dart-sdk/bin/dart"
    CMD=("$dart" "$FORGEAI_SRC/headless/bin/serve.dart" --host 0.0.0.0 --confirm-lan --port "${FORGEAI_PORT:-8787}" --web-root "$FORGEAI_SRC/core/lib/src/headless" --project-root "$FORGEAI_WORKSPACE")
  else
    CMD=("$HOME_DIR/current/forgeai-headless" --host 0.0.0.0 --confirm-lan --port "${FORGEAI_PORT:-8787}" --web-root "$HOME_DIR/current" --project-root "$FORGEAI_WORKSPACE")
  fi
}
is_running() {
  local pf="$FORGEAI_DATA_DIR/forgeai.pid"
  [ -f "$pf" ] || return 1
  local pid; pid="$(cat "$pf" 2>/dev/null || true)"
  [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null
}
case "${1:-start}" in
  stop)
    build_cmd
    "${CMD[@]}" --stop 2>/dev/null || true
    sleep 1
    echo "已停止 ForgeAI"
    ;;
  status)
    build_cmd
    "${CMD[@]}" --status 2>/dev/null || true
    ;;
  restart)
    "$0" stop
    sleep 1
    exec "$0" start
    ;;
  start)
    if is_running; then echo "ForgeAI 已在运行（pid $(cat "$FORGEAI_DATA_DIR/forgeai.pid")）"; exit 0; fi
    build_cmd
    # shellcheck disable=SC2086
    nohup "${CMD[@]}" >> "$HOME_DIR/logs/server.log" 2>&1 &
    echo "ForgeAI 启动中（pid $!），日志：$HOME_DIR/logs/server.log"
    for i in $(seq 1 30); do
      if is_running; then
        code="$(curl -s -o /dev/null -w '%{http_code}' --max-time 2 "http://127.0.0.1:${FORGEAI_PORT:-8787}/" 2>/dev/null || true)"
        case "$code" in 200|301|302|401) echo "服务已就绪"; exit 0 ;; esac
      fi
      sleep 1
    done
    echo "服务未在 30 秒内就绪，请查看 $HOME_DIR/logs/server.log" >&2
    exit 1
    ;;
  *) echo "用法: $0 [start|stop|status|restart]"; exit 1 ;;
esac
START_SH
  chmod +x "$FORGEAI_HOME/start.sh"
}

install_source_fallback() {
  warn "官方预编译资源不可用，回退为源码运行（需要 git 与 Dart SDK）…"
  ensure_cmds curl tar gzip git unzip
  local dart_dir="$FORGEAI_HOME/tools/dart-sdk"
  if [ ! -x "$dart_dir/bin/dart" ]; then
    local dart_asset="dartsdk-linux-${ARCH_TAG}-release.zip"
    [ "$ARCH_TAG" = "arm64" ] && dart_asset="dartsdk-linux-arm64-release.zip"
    local z="$FORGEAI_HOME/tools/dart-sdk.zip"
    mkdir -p "$FORGEAI_HOME/tools"
    step "下载 Dart SDK：$dart_asset（约 200MB）…"
    download_to "https://storage.googleapis.com/dart-archive/channels/stable/release/latest/sdk/${dart_asset}" "$z" || die "下载 Dart SDK 失败"
    rm -rf "$FORGEAI_HOME/tools/.dart-unzip" "$dart_dir"
    mkdir -p "$FORGEAI_HOME/tools/.dart-unzip"
    unzip -q "$z" -d "$FORGEAI_HOME/tools/.dart-unzip" || die "解压 Dart SDK 失败"
    mv "$FORGEAI_HOME/tools/.dart-unzip/dart-sdk" "$dart_dir"
    rm -rf "$FORGEAI_HOME/tools/.dart-unzip" "$z"
  fi
  local dart="$dart_dir/bin/dart"
  "$dart" --version || die "Dart SDK 不可用"
  local src="$FORGEAI_HOME/src"
  if [ -d "$src/.git" ]; then
    git -C "$src" fetch --depth 1 origin main >/dev/null 2>&1 || true
    git -C "$src" reset --hard origin/main >/dev/null 2>&1 || git -C "$src" pull --ff-only || true
  else
    rm -rf "$src"
    git clone --depth 1 "https://github.com/${FORGEAI_REPO}.git" "$src" || die "克隆仓库失败"
  fi
  step "获取 Dart 依赖…"
  (cd "$src/core" && "$dart" pub get) || die "core 依赖安装失败"
  (cd "$src/headless" && "$dart" pub get) || die "headless 依赖安装失败"
  SRC_DIR="$src"
  VERSION="source-$(git -C "$src" rev-parse --short HEAD 2>/dev/null || echo unknown)"
  RUNTIME="source"
}

install_native_mode() {
  step "原生直装：检查运行环境…"
  local need=()
  [ "$NEED_CURL" = "1" ] && need+=(curl)
  [ "$NEED_TAR" = "1" ] && need+=(tar)
  [ "$NEED_GZIP" = "1" ] && need+=(gzip)
  [ ${#need[@]} -gt 0 ] && pkg_install "${need[@]}"

  # 已安装过则先停止旧实例，避免文件占用
  if [ -x "$FORGEAI_HOME/start.sh" ] && [ -f "$FORGEAI_HOME/.env" ]; then
    step "停止正在运行的旧服务…"
    "$FORGEAI_HOME/start.sh" stop >/dev/null 2>&1 || true
  fi
  if [ "${OLD_ENV[FORGEAI_MODE]:-}" = "docker" ] && have docker; then
    step "停止旧的 Docker 容器…"
    (docker rm -f forgeai >/dev/null 2>&1 || $SUDO docker rm -f forgeai >/dev/null 2>&1 || true)
  fi

  local tag asset="$FORGEAI_HOME/forgeai-headless-download.tar.gz"
  tag="$(latest_tag)"; [ -z "$tag" ] && tag="latest"
  step "下载预编译无头服务（版本 ${tag}，架构 ${ARCH_TAG}）…"
  RUNTIME="binary"; SRC_DIR=""; VERSION="$tag"
  rm -f "$asset"
  if [ "$ARCH_TAG" = "x64" ] && download_to "$(asset_url "forgeai-headless-linux-x64.tar.gz")" "$asset"; then
    local dest="$FORGEAI_HOME/versions/${tag}"
    rm -rf "${dest}.tmp"; mkdir -p "${dest}.tmp"
    tar xzf "$asset" -C "${dest}.tmp" || die "解压无头服务包失败"
    [ -f "${dest}.tmp/forgeai-headless" ] || die "下载包中缺少 forgeai-headless"
    chmod +x "${dest}.tmp/forgeai-headless"
    rm -rf "$dest"; mv "${dest}.tmp" "$dest"; rm -f "$asset"
    rm -rf "$FORGEAI_HOME/current"
    ln -sfn "versions/${tag}" "$FORGEAI_HOME/current"
    ok "已安装无头服务：$FORGEAI_HOME/current/forgeai-headless"
  else
    rm -f "$asset"
    install_source_fallback
  fi

  write_start_script
  write_env "$RUNTIME" "$SRC_DIR" "$VERSION" "" "" "" "" "native"

  step "启动 ForgeAI 服务…"
  "$FORGEAI_HOME/start.sh" start || {
    warn "服务启动失败，输出最近日志："
    tail -n 40 "$FORGEAI_HOME/logs/server.log" 2>/dev/null || true
    die "ForgeAI 启动失败"
  }
  if ! wait_health "$PORT" 30; then
    tail -n 40 "$FORGEAI_HOME/logs/server.log" 2>/dev/null || true
    die "服务未在预期时间内就绪"
  fi

  local kind url alt pub
  { read -r kind; read -r url; read -r alt; read -r pub; } < <(detect_access "$PORT")
  local pub_url="" lan_url="$url"
  if [ "$kind" = "public" ]; then pub_url="$url"; lan_url="$alt"; fi
  write_env "$RUNTIME" "$SRC_DIR" "$VERSION" "$url" "$kind" "$pub_url" "$lan_url" "native"
  write_access_file "$kind" "$url" "$alt" "$pub" "native"
  print_summary "$kind" "$url" "$alt" "$pub" "native" "$VERSION"
}

# ------------------------------ 结果输出 ------------------------------------
write_access_file() {
  local kind="$1" url="$2" alt="$3" pub="$4" mode="$5"
  local f="$FORGEAI_HOME/访问信息.txt"
  local up_cmd="$FORGEAI_HOME/start.sh"
  if [ "$mode" = "docker" ]; then up_cmd="cd \"$FORGEAI_HOME\" && docker compose up -d（停止：docker compose down）"; fi
  {
    echo "ForgeAI 访问信息（权限 600，请勿外传）"
    echo "生成时间: $(date '+%Y-%m-%d %H:%M:%S')"
    echo "安装模式: $mode"
    echo "访问方式: $([ "$kind" = public ] && echo '公网' || echo '内网（局域网）')"
    echo "访问地址: $url"
    echo "访问 Token: $TOKEN"
    [ -n "$alt" ] && echo "其他地址: $alt"
    [ -n "$pub" ] && [ "$kind" != public ] && echo "公网 IP: $pub（当前端口未验证可达：可能处于 NAT 后或未做端口转发/防火墙未放行）"
    echo "数据目录: $DATA_DIR"
    echo "工作区: $WORKSPACE_DIR"
    echo "启动/停止: $up_cmd"
    echo "更新: 运行 scripts/update.sh（Windows 运行 scripts/update.ps1），会保留 data 与 workspace"
  } > "$f"
  chmod 600 "$f" 2>/dev/null || true
}

print_summary() {
  local kind="$1" url="$2" alt="$3" pub="$4" mode="$5" version="$6"
  printf '\n%s============================================================%s\n' "$C_GREEN$C_BOLD" "$C_RESET"
  printf '%s ForgeAI 安装完成%s\n' "$C_GREEN$C_BOLD" "$C_RESET"
  hr
  printf '  安装模式  : %s（版本 %s）\n' "$mode" "$version"
  printf '  访问方式  : %s\n' "$([ "$kind" = public ] && echo '公网（公网端口已验证可达）' || echo '内网（局域网）')"
  printf '  %s访问地址  : %s%s\n' "$C_BOLD" "$url" "$C_RESET"
  printf '  %s访问 Token: %s%s\n' "$C_BOLD" "$TOKEN" "$C_RESET"
  if [ -n "$alt" ]; then printf '  其他地址  : %s\n' "$alt"; fi
  if [ -n "$pub" ] && [ "$kind" != public ]; then
    printf '  公网 IP   : %s（未检测到公网端口可达；如需公网访问请在防火墙/安全组放行 %s 端口并做端口转发后重跑 --public）\n' "$pub" "$PORT"
  fi
  printf '  工作区    : %s\n' "$WORKSPACE_DIR"
  printf '  数据目录  : %s\n' "$DATA_DIR"
  if [ "$mode" = "docker" ]; then
    printf '  启动/停止 : cd "%s" && docker compose up -d / docker compose down\n' "$FORGEAI_HOME"
  else
    printf '  启动/停止 : %s/start.sh [start|stop|status|restart]\n' "$FORGEAI_HOME"
  fi
  printf '  访问信息已保存: %s/访问信息.txt（含 Token，权限 600）\n' "$FORGEAI_HOME"
  printf '  更新（保留数据）: bash scripts/update.sh\n'
  printf '%s============================================================%s\n\n' "$C_GREEN$C_BOLD" "$C_RESET"
  printf '现在打开浏览器访问 %s，输入上方 Token 即可登录。\n\n' "$url"
}

# ------------------------------ 主流程 --------------------------------------
if [ "$MODE" = "docker" ]; then
  install_docker_mode
else
  install_native_mode
fi
exit 0
: <<'__FORGEAI_PS_PAYLOAD__'
#__FORGEAI_PS_START__
# ============================================================================
# ForgeAI 一键安装脚本（Windows 实现）
# 由 install.sh 内嵌；通过 scripts/install.ps1（薄壳）调用，或 Git Bash 运行 install.sh 自动切换。
# ============================================================================
$ErrorActionPreference = 'Stop'
try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch {}
try { [System.Net.ServicePointManager]::SecurityProtocol = [System.Net.SecurityProtocolType]::Tls12 } catch {}

$script:Repo = 'kiartap/ForgeAI'
if ($env:FORGEAI_REPO) { $script:Repo = $env:FORGEAI_REPO }
if ($env:FORGEAI_HOME) { $script:HomeDir = $env:FORGEAI_HOME } else { $script:HomeDir = Join-Path $env:USERPROFILE 'ForgeAI' }

# ------------------------------ 参数解析 ------------------------------------
$Mode = ''
$PortArg = 0
$AssumeYes = $false
$ForcePublic = $false
$NoUpnp = $false
$TokenArg = ''
$idxArg = 0
while ($idxArg -lt $args.Count) {
  $a = [string]$args[$idxArg]
  switch ($a) {
    '--mode' { if ($idxArg + 1 -lt $args.Count) { $Mode = [string]$args[$idxArg + 1]; $idxArg++ } }
    '-m' { if ($idxArg + 1 -lt $args.Count) { $Mode = [string]$args[$idxArg + 1]; $idxArg++ } }
    '--port' { if ($idxArg + 1 -lt $args.Count) { $PortArg = [int]$args[$idxArg + 1]; $idxArg++ } }
    '-p' { if ($idxArg + 1 -lt $args.Count) { $PortArg = [int]$args[$idxArg + 1]; $idxArg++ } }
    '--token' { if ($idxArg + 1 -lt $args.Count) { $TokenArg = [string]$args[$idxArg + 1]; $idxArg++ } }
    '--home' { if ($idxArg + 1 -lt $args.Count) { $script:HomeDir = [string]$args[$idxArg + 1]; $idxArg++ } }
    '--public' { $ForcePublic = $true }
    '--no-upnp' { $NoUpnp = $true }
    '--yes' { $AssumeYes = $true }
    '-y' { $AssumeYes = $true }
    '--help' {
      Write-Host 'ForgeAI 一键安装脚本（Windows）'
      Write-Host '参数：--mode docker|native  --port <port>  --token <token>  --home <dir>  --public  --no-upnp  --yes'
      exit 0
    }
    '-h' {
      Write-Host 'ForgeAI 一键安装脚本（Windows）'
      Write-Host '参数：--mode docker|native  --port <port>  --token <token>  --home <dir>  --public  --no-upnp  --yes'
      exit 0
    }
    default { Write-Host ("[错误] 未知参数：" + $a); exit 1 }
  }
}

# ------------------------------ 输出函数 ------------------------------------
function Write-Step([string]$m) { Write-Host ("==> " + $m) -ForegroundColor Cyan }
function Write-Ok([string]$m) { Write-Host ("[OK] " + $m) -ForegroundColor Green }
function Write-WarnMsg([string]$m) { Write-Host ("[!] " + $m) -ForegroundColor Yellow }
function Write-ErrMsg([string]$m) { Write-Host ("[错误] " + $m) -ForegroundColor Red }
function Write-Hr { Write-Host '------------------------------------------------------------' -ForegroundColor DarkGray }
function Die([string]$m) { Write-ErrMsg $m; exit 1 }

function Test-Admin {
  try {
    $id = [System.Security.Principal.WindowsIdentity]::GetCurrent()
    $p = New-Object System.Security.Principal.WindowsPrincipal($id)
    return $p.IsInRole([System.Security.Principal.WindowsBuiltInRole]::Administrator)
  } catch { return $false }
}

function Protect-File([string]$path) {
  try { & icacls $path /inheritance:r /grant:r ($env:USERNAME + ":(R,W)") *> $null } catch {}
}

function Write-TextFile([string]$path, [string]$text, [bool]$bom) {
  $enc = New-Object System.Text.UTF8Encoding($bom)
  [System.IO.File]::WriteAllText($path, $text, $enc)
}

# ------------------------------ 模式选择 ------------------------------------
if (-not $Mode) {
  Write-Host ''
  Write-Host 'ForgeAI 一键安装' -ForegroundColor White
  Write-Hr
  Write-Host '  1) Docker 模式（推荐）  容器隔离运行，自动安装/启动 Docker Desktop，数据卷持久化'
  Write-Host '  2) 原生直装（无需 Docker）下载官方预编译无头服务，装完即用，自动补全运行环境'
  Write-Host '  3) 退出'
  Write-Hr
  $choice = Read-Host '请选择安装模式 [1/2/3]'
  switch ($choice) {
    '1' { $Mode = 'docker' }
    '2' { $Mode = 'native' }
    '3' { Write-Host '已取消。'; exit 0 }
    'q' { Write-Host '已取消。'; exit 0 }
    default {
      if ($choice -eq 'docker' -or $choice -eq 'native') { $Mode = $choice }
      else { Die ("无效选择：" + $choice) }
    }
  }
}
if ($Mode -eq '1') { $Mode = 'docker' }
if ($Mode -eq '2') { $Mode = 'native' }
if ($Mode -ne 'docker' -and $Mode -ne 'native') { Die '-Mode 只能是 docker 或 native' }

# ------------------------------ 环境变量文件 --------------------------------
$script:EnvFile = Join-Path $script:HomeDir '.env'
$script:OldEnv = @{}

function Read-EnvFile([string]$path) {
  $h = @{}
  if (-not (Test-Path $path)) { return $h }
  foreach ($line in [System.IO.File]::ReadAllLines($path, [System.Text.Encoding]::UTF8)) {
    $t = $line.Trim()
    if ($t.Length -eq 0 -or $t.StartsWith('#')) { continue }
    $eq = $t.IndexOf('=')
    if ($eq -lt 1) { continue }
    $k = $t.Substring(0, $eq).Trim()
    $v = $t.Substring($eq + 1).Trim()
    if ($v.Length -ge 2 -and (($v.StartsWith("'") -and $v.EndsWith("'")) -or ($v.StartsWith('"') -and $v.EndsWith('"')))) {
      $v = $v.Substring(1, $v.Length - 2)
    }
    $h[$k] = $v
  }
  return $h
}

function Write-EnvFile([string]$path, [hashtable]$map) {
  $order = @('FORGEAI_MODE', 'FORGEAI_PORT', 'FORGEAI_TOKEN', 'FORGEAI_HOME', 'FORGEAI_DATA_DIR', 'FORGEAI_WORKSPACE', 'FORGEAI_RUNTIME', 'FORGEAI_SRC', 'FORGEAI_VERSION', 'FORGEAI_ACCESS_URL', 'FORGEAI_ACCESS_KIND', 'FORGEAI_PUBLIC_URL', 'FORGEAI_LAN_URL', 'FORGEAI_INSTALLED_AT')
  $lines = New-Object System.Collections.Generic.List[string]
  $lines.Add('# ForgeAI runtime config (generated by install; keep private)')
  foreach ($k in $order) {
    if ($map.ContainsKey($k)) {
      $v = [string]$map[$k]
      $v = $v.Replace("'", '')
      $lines.Add($k + "='" + $v + "'")
    }
  }
  Write-TextFile $path (($lines -join "`r`n") + "`r`n") $false
  Protect-File $path
}

if (Test-Path $script:EnvFile) { $script:OldEnv = Read-EnvFile $script:EnvFile }

function New-Token {
  $bytes = New-Object byte[] 24
  $rng = [System.Security.Cryptography.RandomNumberGenerator]::Create()
  $rng.GetBytes($bytes)
  $rng.Dispose()
  $parts = @()
  foreach ($b in $bytes) { $parts += $b.ToString('x2') }
  return ($parts -join '')
}

function Test-PortFree([int]$p) {
  $client = $null
  try {
    $client = New-Object System.Net.Sockets.TcpClient
    $ar = $client.BeginConnect('127.0.0.1', $p, $null, $null)
    $okWait = $ar.AsyncWaitHandle.WaitOne(300, $false)
    if ($okWait -and $client.Connected) { return $false }
    return $true
  } catch {
    return $true
  } finally {
    if ($client) { try { $client.Close() } catch {} }
  }
}

function Test-HttpReady([int]$p) {
  try {
    $r = Invoke-WebRequest -Uri ("http://127.0.0.1:" + $p + "/") -UseBasicParsing -TimeoutSec 3
    if ($r.StatusCode -ge 200 -and $r.StatusCode -lt 500) { return $true }
    return $false
  } catch {
    try {
      if ($_.Exception.Response -and ([int]$_.Exception.Response.StatusCode -ge 200 -and [int]$_.Exception.Response.StatusCode -lt 500)) { return $true }
    } catch {}
    return $false
  }
}

function Wait-Health([int]$p, [int]$tries) {
  $i = 0
  while ($i -lt $tries) {
    if (Test-HttpReady $p) { return $true }
    Start-Sleep -Seconds 2
    $i++
  }
  return $false
}

$Running = $false
$pidPath = Join-Path $script:HomeDir 'data\forgeai.pid'
if (Test-Path $pidPath) {
  $oldPid = 0
  $pidText = ''
  try { $pidText = (Get-Content -Raw $pidPath).Trim() } catch {}
  if ([int]::TryParse($pidText, [ref]$oldPid)) {
    if (Get-Process -Id $oldPid -ErrorAction SilentlyContinue) { $Running = $true }
  }
}

if ($PortArg -gt 0) { $Port = $PortArg }
elseif ($script:OldEnv.ContainsKey('FORGEAI_PORT')) { $Port = [int]$script:OldEnv['FORGEAI_PORT'] }
else { $Port = 8787 }
if ($Port -lt 1 -or $Port -gt 65535) { Die ("无效端口：" + $Port) }
if (-not $Running -and -not (Test-PortFree $Port)) {
  $ownDockerPort = $false
  if ($script:OldEnv.ContainsKey('FORGEAI_MODE') -and $script:OldEnv['FORGEAI_MODE'] -eq 'docker') {
    try {
      $portsText = (& docker ps --filter 'name=^/forgeai$' --format '{{.Ports}}' 2>$null) -join ' '
      if ($portsText -match (':' + $Port + '->')) { $ownDockerPort = $true }
    } catch {}
  }
  if ($ownDockerPort) { $Running = $true }
  else {
    Write-WarnMsg ("端口 " + $Port + " 已被其他程序占用，自动寻找可用端口...")
    while (-not (Test-PortFree $Port) -and $Port -lt 65000) { $Port++ }
    Write-Ok ("改用端口：" + $Port)
  }
}

if ($TokenArg) { $Token = $TokenArg }
elseif ($script:OldEnv.ContainsKey('FORGEAI_TOKEN') -and $script:OldEnv['FORGEAI_TOKEN']) { $Token = $script:OldEnv['FORGEAI_TOKEN'] }
else { $Token = New-Token }
if (-not $Token) { Die 'Token 生成失败' }

if ($script:OldEnv.ContainsKey('FORGEAI_INSTALLED_AT') -and $script:OldEnv['FORGEAI_INSTALLED_AT']) {
  $InstalledAt = $script:OldEnv['FORGEAI_INSTALLED_AT']
} else {
  $InstalledAt = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss')
}

$DataDir = Join-Path $script:HomeDir 'data'
$WorkspaceDir = Join-Path $script:HomeDir 'workspace'

# ------------------------------ 安装计划 ------------------------------------
Write-Host ''
Write-Step '安装计划'
Write-Hr
if ($Mode -eq 'docker') { Write-Host '  安装模式  : Docker 模式（容器隔离，数据卷持久化）' }
else { Write-Host '  安装模式  : 原生直装（独立可执行文件，无需 Docker）' }
Write-Host ("  安装目录  : " + $script:HomeDir)
Write-Host ("  数据目录  : " + $DataDir + "（密钥/模型配置/Token 密文/机器种子，更新不丢失）")
Write-Host ("  工作区目录: " + $WorkspaceDir + "（项目文件）")
Write-Host ("  访问端口  : " + $Port)
Write-Host ("  访问 Token: " + $Token + "（已生成，安装完成后会再次展示）")
Write-Host ''
Write-Host '  将执行的操作与权限：'
if ($Mode -eq 'docker') {
  Write-Host '    - 创建目录与 .env（Token 权限仅当前用户可读）'
  Write-Host ("    - 生成 docker-compose.yml（端口 0.0.0.0:" + $Port + "，挂载 ./data 与 ./workspace）")
  if (-not (Get-Command docker -ErrorAction SilentlyContinue)) {
    Write-Host '    - 通过 winget 安装 Docker Desktop（winget install Docker.DockerDesktop，可能需要管理员权限）'
  }
  Write-Host '    - 拉取镜像 ghcr.io/kiartap/forgeai:latest；若不可用则克隆源码本地构建（需要 git）'
  Write-Host '    - 启动容器：docker compose up -d'
  Write-Host '    - 若为管理员：添加入站防火墙规则以允许局域网/公网访问该端口'
} else {
  Write-Host '    - 下载官方预编译无头服务 forgeai-headless-windows-x64.zip 到安装目录 versions\'
  Write-Host '    - 若官方发布资源不可用：回退为源码运行（winget 安装 git，下载 Dart SDK 到 tools，执行 dart pub get）'
  Write-Host '    - 生成 start.ps1 / stop.ps1（后台运行，日志在 logs\）'
  Write-Host '    - 若为管理员：添加入站防火墙规则以允许局域网/公网访问该端口'
}
Write-Hr
if (-not $AssumeYes) {
  $answer = Read-Host '确认继续？输入 yes 继续（其他键取消）'
  if ($answer -ne 'yes') { Write-Host '已取消，未做任何更改。'; exit 0 }
}

# ------------------------------ 目录准备 ------------------------------------
foreach ($d in @($script:HomeDir, $DataDir, $WorkspaceDir, (Join-Path $script:HomeDir 'logs'), (Join-Path $script:HomeDir 'versions'))) {
  if (-not (Test-Path $d)) { New-Item -ItemType Directory -Force -Path $d | Out-Null }
}

function Update-SessionPath {
  $machine = [Environment]::GetEnvironmentVariable('Path', 'Machine')
  $user = [Environment]::GetEnvironmentVariable('Path', 'User')
  $env:Path = [string]$machine + ';' + [string]$user
}

function Download-File([string]$url, [string]$out) {
  $wc = New-Object System.Net.WebClient
  $wc.Encoding = [System.Text.Encoding]::UTF8
  $wc.Headers.Add('User-Agent', 'ForgeAI-Installer')
  try {
    $wc.DownloadFile($url, $out)
  } finally {
    $wc.Dispose()
  }
}

function Get-LatestTag {
  if ($env:FORGEAI_RELEASE_TAG) { return $env:FORGEAI_RELEASE_TAG }
  try {
    $req = [System.Net.HttpWebRequest]::Create('https://github.com/' + $script:Repo + '/releases/latest')
    $req.AllowAutoRedirect = $false
    $req.Method = 'HEAD'
    $req.Timeout = 10000
    $req.UserAgent = 'ForgeAI-Installer'
    $resp = $req.GetResponse()
    $loc = [string]$resp.Headers['Location']
    $resp.Close()
    if ($loc -match '/tag/([^/]+)$') { return $Matches[1] }
  } catch {}
  return ''
}

function Get-AssetUrl([string]$name) {
  if ($env:FORGEAI_ASSET_BASE) { return ($env:FORGEAI_ASSET_BASE.TrimEnd('/') + '/' + $name) }
  return ('https://github.com/' + $script:Repo + '/releases/latest/download/' + $name)
}

function Install-WingetPackage([string]$id, [string]$label) {
  if (-not (Get-Command winget -ErrorAction SilentlyContinue)) {
    Die ('未找到 winget，无法自动安装 ' + $label + '，请手动安装后重试。')
  }
  Write-Step ('通过 winget 安装 ' + $label + '（包 ID：' + $id + '，可能需要管理员权限）...')
  & winget install --id $id -e --accept-source-agreements --accept-package-agreements
  Update-SessionPath
  Start-Sleep -Seconds 2
  Update-SessionPath
}

# ------------------------------ 网络地址检测 --------------------------------
function Test-PrivateIp([string]$ip) {
  return ($ip -match '^(10\.|127\.|192\.168\.|169\.254\.|172\.(1[6-9]|2[0-9]|3[01])\.|100\.(6[4-9]|[7-9][0-9]|1[01][0-9]|12[0-7])\.|0\.)')
}

function Get-LanIPv4 {
  try {
    $addrs = Get-NetIPAddress -AddressFamily IPv4 -ErrorAction SilentlyContinue | Where-Object {
      $_.IPAddress -notmatch '^(127\.|169\.254\.)' -and $_.InterfaceAlias -notmatch 'Loopback|vEthernet|WSL|Docker|虚拟机网络'
    }
    $priv = $addrs | Where-Object { $_.IPAddress -match '^(10\.|192\.168\.|172\.(1[6-9]|2[0-9]|3[01])\.)' } | Select-Object -First 1
    if ($priv) { return $priv.IPAddress }
    $any = $addrs | Select-Object -First 1
    if ($any) { return $any.IPAddress }
  } catch {}
  try {
    $hostEntry = [System.Net.Dns]::GetHostAddresses($env:COMPUTERNAME)
    foreach ($ip in $hostEntry) {
      if ($ip.AddressFamily -eq [System.Net.Sockets.AddressFamily]::InterNetwork -and -not (Test-PrivateIp $ip.IPAddressToString) -or ($ip.IPAddressToString -match '^(10\.|192\.168\.|172\.)')) {
        if ($ip.IPAddressToString -notmatch '^127\.') { return $ip.IPAddressToString }
      }
    }
  } catch {}
  return '127.0.0.1'
}

function Get-PublicIPv4 {
  $urls = @('http://api.ipify.org', 'https://ifconfig.me/ip', 'https://ipinfo.io/ip')
  foreach ($u in $urls) {
    try {
      $ip = [string](Invoke-RestMethod -Uri $u -TimeoutSec 8).Trim()
      if ($ip -match '^([0-9]{1,3}\.){3}[0-9]{1,3}$' -and -not (Test-PrivateIp $ip)) { return $ip }
    } catch {}
  }
  return ''
}

function Test-PublicReachable([string]$pub, [int]$p) {
  try {
    $r = Invoke-WebRequest -Uri ('https://r.jina.ai/http://' + $pub + ':' + $p + '/') -UseBasicParsing -TimeoutSec 12
    if ($r.Content -match 'ForgeAI') { return $true }
  } catch {}
  return $false
}

function Detect-Access([int]$p) {
  $lan = Get-LanIPv4
  if (-not $lan) { $lan = '127.0.0.1' }
  $pub = Get-PublicIPv4
  $kind = 'lan'
  $lanUrl = 'http://' + $lan + ':' + $p
  $reachable = $false
  if ($pub) {
    if ($ForcePublic) { $reachable = $true }
    elseif (-not (Test-PrivateIp $lan)) { $reachable = $true }
    elseif ($NoUpnp) { $reachable = $false }
    else {
      if (Test-PublicReachable $pub $p) { $reachable = $true }
    }
  }
  if ($reachable -and $pub) { $kind = 'public' }
  $url = $lanUrl
  $alt = ''
  if ($kind -eq 'public') { $url = 'http://' + $pub + ':' + $p; $alt = $lanUrl }
  return @{ Kind = $kind; Url = $url; Alt = $alt; Public = $pub }
}

function Ensure-Firewall([int]$p) {
  $name = 'ForgeAI TCP ' + $p
  if (Test-Admin) {
    try {
      $existing = Get-NetFirewallRule -DisplayName $name -ErrorAction SilentlyContinue
      if (-not $existing) {
        New-NetFirewallRule -DisplayName $name -Direction Inbound -Protocol TCP -LocalPort $p -Action Allow -Profile Any | Out-Null
        Write-Ok ('已添加入站防火墙规则：' + $name)
      }
    } catch {
      Write-WarnMsg ('添加防火墙规则失败，如需局域网访问请手动放行 TCP ' + $p)
    }
  } else {
    Write-WarnMsg ('如需局域网/公网访问，请在管理员 PowerShell 放行入站 TCP ' + $p + '（首次启动如弹出防火墙提示请点击允许）。')
  }
}

function Write-AccessFile([hashtable]$access, [string]$modeName) {
  $lines = @()
  $lines += 'ForgeAI 访问信息（请勿外传）'
  $lines += ('生成时间: ' + (Get-Date).ToString('yyyy-MM-dd HH:mm:ss'))
  $lines += ('安装模式: ' + $modeName)
  if ($access.Kind -eq 'public') { $lines += '访问方式: 公网' } else { $lines += '访问方式: 内网（局域网）' }
  $lines += ('访问地址: ' + $access.Url)
  $lines += ('访问 Token: ' + $Token)
  if ($access.Alt) { $lines += ('其他地址: ' + $access.Alt) }
  if ($access.Public -and $access.Kind -ne 'public') {
    $lines += ('公网 IP: ' + $access.Public + '（当前端口未验证可达：可能处于 NAT 后或防火墙未放行）')
  }
  $lines += ('数据目录: ' + $DataDir)
  $lines += ('工作区: ' + $WorkspaceDir)
  if ($modeName -eq 'docker') { $lines += ('启动/停止: cd ' + $script:HomeDir + '; docker compose up -d / docker compose down') }
  else { $lines += ('启动/停止: ' + (Join-Path $script:HomeDir 'start.ps1') + ' [start|stop|status|restart]') }
  $lines += '更新: 运行 scripts\update.ps1（保留 data 与 workspace）'
  $p = Join-Path $script:HomeDir '访问信息.txt'
  Write-TextFile $p (($lines -join "`r`n") + "`r`n") $false
  Protect-File $p
}

function Show-Summary([hashtable]$access, [string]$modeName, [string]$ver) {
  Write-Host ''
  Write-Host '============================================================' -ForegroundColor Green
  Write-Host ' ForgeAI 安装完成' -ForegroundColor Green
  Write-Hr
  Write-Host ('  安装模式  : ' + $modeName + '（版本 ' + $ver + '）')
  if ($access.Kind -eq 'public') { Write-Host '  访问方式  : 公网（公网端口已验证可达）' }
  else { Write-Host '  访问方式  : 内网（局域网）' }
  Write-Host ('  访问地址  : ' + $access.Url) -ForegroundColor Cyan
  Write-Host ('  访问 Token: ' + $Token) -ForegroundColor Cyan
  if ($access.Alt) { Write-Host ('  其他地址  : ' + $access.Alt) }
  if ($access.Public -and $access.Kind -ne 'public') {
    Write-Host ('  公网 IP   : ' + $access.Public + '（未检测到公网端口可达；如需公网访问请在防火墙/路由器放行 ' + $Port + ' 端口后重跑并加 --public）') -ForegroundColor Yellow
  }
  Write-Host ('  工作区    : ' + $WorkspaceDir)
  Write-Host ('  数据目录  : ' + $DataDir)
  if ($modeName -eq 'docker') { Write-Host ('  启动/停止 : cd "' + $script:HomeDir + '"; docker compose up -d / docker compose down') }
  else { Write-Host ('  启动/停止 : ' + (Join-Path $script:HomeDir 'start.ps1') + ' [start|stop|status|restart]') }
  Write-Host ('  访问信息已保存: ' + (Join-Path $script:HomeDir '访问信息.txt') + '（含 Token，仅当前用户可读）')
  Write-Host '  更新（保留数据）: powershell -ExecutionPolicy Bypass -File scripts\update.ps1'
  Write-Host '============================================================' -ForegroundColor Green
  Write-Host ''
  Write-Host ('现在打开浏览器访问 ' + $access.Url + '，输入上方 Token 即可登录。')
  Write-Host ''
}

# ------------------------------ 启动脚本生成 --------------------------------
function Write-Log4NetNone { }

function Write-StartScripts {
  $startPath = Join-Path $script:HomeDir 'start.ps1'
  $stopPath = Join-Path $script:HomeDir 'stop.ps1'
  $startContent = @'
$ErrorActionPreference = 'Stop'
$homeDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$envFile = Join-Path $homeDir '.env'
if (-not (Test-Path $envFile)) { Write-Host 'Missing .env, please run install first.'; exit 1 }
foreach ($line in [System.IO.File]::ReadAllLines($envFile, [System.Text.Encoding]::UTF8)) {
  $t = $line.Trim()
  if ($t.Length -eq 0 -or $t.StartsWith('#')) { continue }
  $eq = $t.IndexOf('=')
  if ($eq -lt 1) { continue }
  $k = $t.Substring(0, $eq).Trim()
  $v = $t.Substring($eq + 1).Trim()
  if ($v.Length -ge 2 -and (($v.StartsWith("'") -and $v.EndsWith("'")) -or ($v.StartsWith('"') -and $v.EndsWith('"')))) {
    $v = $v.Substring(1, $v.Length - 2)
  }
  [Environment]::SetEnvironmentVariable($k, $v, 'Process')
}
if ($env:FORGEAI_TOKEN -and -not $env:FORGEAI_ACCESS_TOKEN) { [Environment]::SetEnvironmentVariable('FORGEAI_ACCESS_TOKEN', $env:FORGEAI_TOKEN, 'Process') }
$action = 'start'
if ($args.Count -gt 0) { $action = [string]$args[0] }
$dataDir = $env:FORGEAI_DATA_DIR
$workspace = $env:FORGEAI_WORKSPACE
$port = $env:FORGEAI_PORT
New-Item -ItemType Directory -Force -Path (Join-Path $homeDir 'logs') | Out-Null
if ($dataDir) { New-Item -ItemType Directory -Force -Path $dataDir | Out-Null }
if ($workspace) { New-Item -ItemType Directory -Force -Path $workspace | Out-Null }
$runtime = $env:FORGEAI_RUNTIME
if ($runtime -eq 'source') {
  $exe = Join-Path $homeDir 'tools\dart-sdk\bin\dart.exe'
  $baseArgs = @((Join-Path $env:FORGEAI_SRC 'headless\bin\serve.dart'))
  $webRoot = Join-Path $env:FORGEAI_SRC 'core\lib\src\headless'
} else {
  $exe = Join-Path $homeDir 'current\forgeai-headless.exe'
  $baseArgs = @()
  $webRoot = Join-Path $homeDir 'current'
}
$commonArgs = $baseArgs + @('--host', '0.0.0.0', '--confirm-lan', '--port', [string]$port, '--web-root', $webRoot, '--project-root', $workspace)
$pidFile = Join-Path $dataDir 'forgeai.pid'
function Get-RunningPid {
  if (-not (Test-Path $pidFile)) { return 0 }
  $text = ''
  try { $text = (Get-Content -Raw $pidFile).Trim() } catch { return 0 }
  $n = 0
  if (-not [int]::TryParse($text, [ref]$n)) { return 0 }
  if (Get-Process -Id $n -ErrorAction SilentlyContinue) { return $n }
  return 0
}
switch ($action) {
  'stop' {
    try { & $exe @commonArgs --stop | Out-Null } catch {}
    Start-Sleep -Milliseconds 800
    $rp = Get-RunningPid
    if ($rp -gt 0) { try { Stop-Process -Id $rp -Force -ErrorAction SilentlyContinue } catch {} }
    if (Test-Path $pidFile) { Remove-Item -Force $pidFile -ErrorAction SilentlyContinue }
    Write-Host 'ForgeAI stopped'
  }
  'status' {
    & $exe @commonArgs --status
    $rp = Get-RunningPid
    if ($rp -gt 0) { Write-Host ('PID: ' + $rp) } else { Write-Host 'Status: not running' }
  }
  'restart' {
    & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $MyInvocation.MyCommand.Path stop | Out-Null
    Start-Sleep -Seconds 1
    & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $MyInvocation.MyCommand.Path start
    exit $LASTEXITCODE
  }
  default {
    $rp = Get-RunningPid
    if ($rp -gt 0) { Write-Host ('ForgeAI already running (PID ' + $rp + ')'); exit 0 }
    $argParts = @()
    foreach ($c in $commonArgs) {
      $s = [string]$c
      if ($s -match '\s') { $argParts += ('"' + $s + '"') } else { $argParts += $s }
    }
    $argLine = $argParts -join ' '
    $outLog = Join-Path $homeDir 'logs\server.log'
    $errLog = Join-Path $homeDir 'logs\server.err.log'
    $p = Start-Process -FilePath $exe -ArgumentList $argLine -WorkingDirectory $homeDir -WindowStyle Hidden -RedirectStandardOutput $outLog -RedirectStandardError $errLog -PassThru
    Write-Host ('ForgeAI starting (PID ' + $p.Id + '), logs: ' + $outLog)
    $ready = $false
    for ($n = 0; $n -lt 40; $n++) {
      Start-Sleep -Milliseconds 800
      if ($p.HasExited) { break }
      try {
        $resp = Invoke-WebRequest -Uri ('http://127.0.0.1:' + $port + '/') -UseBasicParsing -TimeoutSec 2
        if ($resp.StatusCode -eq 200) { $ready = $true; break }
      } catch {
        try {
          $code = [int]$_.Exception.Response.StatusCode
          if ($code -eq 301 -or $code -eq 302 -or $code -eq 401) { $ready = $true; break }
        } catch {}
      }
    }
    if ($ready) { Write-Host 'ForgeAI is ready'; exit 0 }
    Write-Host ('Service not ready. See logs: ' + $errLog)
    exit 1
  }
}
'@
  Write-TextFile $startPath $startContent $true
  $stopContent = @'
$ErrorActionPreference = 'Stop'
$homeDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$startPath = Join-Path $homeDir 'start.ps1'
& powershell.exe -NoProfile -ExecutionPolicy Bypass -File $startPath stop
'@
  Write-TextFile $stopPath $stopContent $true
  $startCmd = "@echo off`r`nchcp 65001 >nul`r`npowershell -NoProfile -ExecutionPolicy Bypass -File `"%~dp0start.ps1`" %*`r`n"
  $stopCmd = "@echo off`r`nchcp 65001 >nul`r`npowershell -NoProfile -ExecutionPolicy Bypass -File `"%~dp0stop.ps1`" %*`r`n"
  Write-TextFile (Join-Path $script:HomeDir 'start.cmd') $startCmd $false
  Write-TextFile (Join-Path $script:HomeDir 'stop.cmd') $stopCmd $false
}

function Write-DockerLaunchers {
  $startCmd = "@echo off`r`ncd /d `"%~dp0`"`r`ndocker compose up -d`r`n"
  $stopCmd = "@echo off`r`ncd /d `"%~dp0`"`r`ndocker compose down`r`n"
  Write-TextFile (Join-Path $script:HomeDir 'start.cmd') $startCmd $false
  Write-TextFile (Join-Path $script:HomeDir 'stop.cmd') $stopCmd $false
}

function Write-ComposeFile {
  $compose = @'
# ForgeAI Docker deployment (generated by install; data persisted in ./data and ./workspace)
services:
  forgeai:
    image: ghcr.io/kiartap/forgeai:latest
    build:
      context: ./src
      dockerfile: docker/Dockerfile
    container_name: forgeai
    restart: unless-stopped
    ports:
      - "0.0.0.0:${FORGEAI_PORT:-8787}:8787"
    environment:
      FORGEAI_ACCESS_TOKEN: ${FORGEAI_TOKEN:?FORGEAI_TOKEN is not set, please rerun install}
      FORGEAI_DATA_DIR: /data
    volumes:
      - ./data:/data
      - ./workspace:/workspace
'@
  $p = Join-Path $script:HomeDir 'docker-compose.yml'
  Write-TextFile $p (($compose -replace "`r`n", "`n") + "`n") $false
  Protect-File $p
}

function Copy-CurrentDir([string]$fromDir) {
  $cur = Join-Path $script:HomeDir 'current'
  if (Test-Path $cur) { Remove-Item -Recurse -Force $cur }
  New-Item -ItemType Directory -Force -Path $cur | Out-Null
  Copy-Item -Path (Join-Path $fromDir '*') -Destination $cur -Recurse -Force
}

# ------------------------------ 保存环境信息 --------------------------------
function Save-Env([string]$runtime, [string]$srcDir, [string]$ver, [string]$url, [string]$kind, [string]$pubUrl, [string]$lanUrl, [string]$modeName) {
  $map = @{
    FORGEAI_MODE = $modeName
    FORGEAI_PORT = [string]$Port
    FORGEAI_TOKEN = $Token
    FORGEAI_HOME = $script:HomeDir
    FORGEAI_DATA_DIR = $DataDir
    FORGEAI_WORKSPACE = $WorkspaceDir
    FORGEAI_RUNTIME = $runtime
    FORGEAI_SRC = $srcDir
    FORGEAI_VERSION = $ver
    FORGEAI_ACCESS_URL = $url
    FORGEAI_ACCESS_KIND = $kind
    FORGEAI_PUBLIC_URL = $pubUrl
    FORGEAI_LAN_URL = $lanUrl
    FORGEAI_INSTALLED_AT = $InstalledAt
  }
  Write-EnvFile $script:EnvFile $map
}

# ------------------------------ Docker 模式 ---------------------------------
function Test-DockerInfo {
  if (-not (Get-Command docker -ErrorAction SilentlyContinue)) { return $false }
  try {
    & docker info *> $null
    return ($LASTEXITCODE -eq 0)
  } catch { return $false }
}

function Start-DockerDesktop {
  $candidates = @()
  if ($env:ProgramFiles) { $candidates += (Join-Path $env:ProgramFiles 'Docker\Docker\Docker Desktop.exe') }
  if (${env:ProgramFiles(x86)}) { $candidates += (Join-Path ${env:ProgramFiles(x86)} 'Docker\Docker\Docker Desktop.exe') }
  foreach ($c in $candidates) {
    if (Test-Path $c) {
      Write-Step '正在启动 Docker Desktop...'
      try { Start-Process -FilePath $c | Out-Null } catch {}
      return
    }
  }
}

function Install-DockerModeWin {
  Write-Step 'Docker 模式：检查运行环境...'
  if (-not (Get-Command docker -ErrorAction SilentlyContinue)) {
    Install-WingetPackage 'Docker.DockerDesktop' 'Docker Desktop'
    if (-not (Get-Command docker -ErrorAction SilentlyContinue)) {
      Die 'Docker 安装后仍不可用，可能需要注销/重启系统，或手动安装 Docker Desktop：https://www.docker.com/products/docker-desktop/'
    }
  }
  Write-Ok 'Docker 已安装。'
  if (-not (Test-DockerInfo)) {
    Start-DockerDesktop
    Write-Step '等待 Docker 服务就绪（最多 150 秒）...'
    $ready = $false
    for ($n = 0; $n -lt 50; $n++) {
      if (Test-DockerInfo) { $ready = $true; break }
      Start-Sleep -Seconds 3
    }
    if (-not $ready) {
      Die 'Docker 服务未运行：请手动启动 Docker Desktop，等待其就绪后重新运行安装脚本。'
    }
  }
  Write-Ok 'Docker 服务运行中。'
  try { & docker compose version *> $null } catch {}
  if ($LASTEXITCODE -ne 0) { Die '未找到 docker compose 插件，请更新/重装 Docker Desktop。' }

  Write-ComposeFile
  Write-BaseEnv 'docker'

  if ($script:OldEnv.ContainsKey('FORGEAI_MODE') -and $script:OldEnv['FORGEAI_MODE'] -eq 'native') {
    $oldStart = Join-Path $script:HomeDir 'start.ps1'
    if (Test-Path $oldStart) { try { & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $oldStart stop *> $null } catch {} }
  }

  Write-Step '启动容器（首次会拉取镜像或本地构建，可能需要几分钟）...'
  Push-Location $script:HomeDir
  $pulled = $false
  try {
    & docker compose pull *> $null
    if ($LASTEXITCODE -eq 0) { $pulled = $true }
  } catch { $pulled = $false }
  if ($pulled) {
    Write-Ok '已拉取镜像 ghcr.io/kiartap/forgeai:latest'
  } else {
    Write-WarnMsg '镜像拉取失败（GHCR 镜像可能未公开或网络受限），改用源码本地构建...'
    if (-not (Get-Command git -ErrorAction SilentlyContinue)) {
      Install-WingetPackage 'Git.Git' 'Git'
      if (-not (Get-Command git -ErrorAction SilentlyContinue)) { Pop-Location; Die '缺少 git，无法本地构建镜像。' }
    }
    $src = Join-Path $script:HomeDir 'src'
    $repoUrl = 'https://github.com/' + $script:Repo + '.git'
    if (Test-Path (Join-Path $src '.git')) {
      & git -C $src fetch --depth 1 origin main *> $null
      & git -C $src reset --hard origin/main *> $null
      if ($LASTEXITCODE -ne 0) { & git -C $src pull --ff-only | Out-Null }
    } else {
      if (Test-Path $src) { Remove-Item -Recurse -Force $src }
      & git clone --depth 1 $repoUrl $src
      if ($LASTEXITCODE -ne 0) { Pop-Location; Die '克隆仓库失败，无法本地构建镜像。' }
    }
    & docker compose build
    if ($LASTEXITCODE -ne 0) { Pop-Location; Die '本地构建镜像失败。' }
  }
  & docker compose up -d --remove-orphans
  if ($LASTEXITCODE -ne 0) { Pop-Location; Die '启动容器失败。' }
  Pop-Location

  Write-Step '等待服务就绪...'
  if (-not (Wait-Health $Port 60)) {
    Push-Location $script:HomeDir
    try { & docker compose logs --tail 40 } catch {}
    Pop-Location
    Die '服务未在预期时间内就绪，请查看上方容器日志。'
  }
  $access = Detect-Access $Port
  Ensure-Firewall $Port
  $version = 'docker-latest'
  if ($env:FORGEAI_RELEASE_TAG) { $version = 'docker-' + $env:FORGEAI_RELEASE_TAG }
  $pubUrl = ''
  $lanUrl = $access.Url
  if ($access.Kind -eq 'public') { $pubUrl = $access.Url; $lanUrl = $access.Alt }
  Save-Env 'docker' '' $version $access.Url $access.Kind $pubUrl $lanUrl 'docker'
  Write-AccessFile $access 'docker'
  Write-DockerLaunchers
  Show-Summary $access 'docker' $version
}

function Write-BaseEnv([string]$modeName) {
  $tmp = @{}
  foreach ($k in $script:OldEnv.Keys) { $tmp[$k] = $script:OldEnv[$k] }
  $tmp['FORGEAI_MODE'] = $modeName
  $tmp['FORGEAI_PORT'] = [string]$Port
  $tmp['FORGEAI_TOKEN'] = $Token
  $tmp['FORGEAI_HOME'] = $script:HomeDir
  $tmp['FORGEAI_DATA_DIR'] = $DataDir
  $tmp['FORGEAI_WORKSPACE'] = $WorkspaceDir
  $tmp['FORGEAI_INSTALLED_AT'] = $InstalledAt
  # 重置运行时字段，避免从源码模式切换到二进制模式时沿用旧值
  $tmp['FORGEAI_RUNTIME'] = 'binary'
  $tmp['FORGEAI_SRC'] = ''
  Write-EnvFile $script:EnvFile $tmp
}

# ------------------------------ 原生模式 ------------------------------------
function Install-SourceFallbackWin {
  if (-not (Get-Command git -ErrorAction SilentlyContinue)) {
    Install-WingetPackage 'Git.Git' 'Git'
    if (-not (Get-Command git -ErrorAction SilentlyContinue)) { Die '缺少 git，无法源码运行。' }
  }
  $src = Join-Path $script:HomeDir 'src'
  $repoUrl = 'https://github.com/' + $script:Repo + '.git'
  if (Test-Path (Join-Path $src '.git')) {
    & git -C $src fetch --depth 1 origin main *> $null
    & git -C $src reset --hard origin/main *> $null
    if ($LASTEXITCODE -ne 0) { & git -C $src pull --ff-only | Out-Null }
  } else {
    if (Test-Path $src) { Remove-Item -Recurse -Force $src }
    & git clone --depth 1 $repoUrl $src
    if ($LASTEXITCODE -ne 0) { Die '克隆仓库失败。' }
  }
  $dartDir = Join-Path $script:HomeDir 'tools\dart-sdk'
  $dartExe = Join-Path $dartDir 'bin\dart.exe'
  if (-not (Test-Path $dartExe)) {
    $toolsDir = Join-Path $script:HomeDir 'tools'
    New-Item -ItemType Directory -Force -Path $toolsDir | Out-Null
    $dzip = Join-Path $toolsDir 'dart-sdk.zip'
    Write-Step '下载 Dart SDK（约 300MB）...'
    Download-File 'https://storage.googleapis.com/dart-archive/channels/stable/release/latest/sdk/dartsdk-windows-x64-release.zip' $dzip
    Expand-Archive -Path $dzip -DestinationPath $toolsDir -Force
    Remove-Item -Force $dzip -ErrorAction SilentlyContinue
  }
  if (-not (Test-Path $dartExe)) { Die 'Dart SDK 解压失败。' }
  Write-Step '获取 Dart 依赖...'
  Push-Location (Join-Path $src 'core')
  & $dartExe pub get
  $c1 = $LASTEXITCODE
  Pop-Location
  Push-Location (Join-Path $src 'headless')
  & $dartExe pub get
  $c2 = $LASTEXITCODE
  Pop-Location
  if ($c1 -ne 0 -or $c2 -ne 0) { Die 'dart pub get 失败。' }
  $script:FallbackSrc = $src
  $short = ''
  try { $short = [string](& git -C $src rev-parse --short HEAD) } catch {}
  if (-not $short) { $short = 'unknown' }
  $script:FallbackVersion = 'source-' + $short
}

function Install-NativeModeWin {
  Write-Step '原生直装：准备运行环境...'
  $startPs1 = Join-Path $script:HomeDir 'start.ps1'
  if ((Test-Path $startPs1) -and (Test-Path $script:EnvFile)) {
    Write-Step '停止正在运行的旧服务...'
    try { & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $startPs1 stop *> $null } catch {}
  }
  if ($script:OldEnv.ContainsKey('FORGEAI_MODE') -and $script:OldEnv['FORGEAI_MODE'] -eq 'docker') {
    try { & docker rm -f forgeai *> $null } catch {}
  }
  $tag = Get-LatestTag
  if (-not $tag) { $tag = 'latest' }
  Write-Step ('下载预编译无头服务（版本 ' + $tag + '）...')
  $runtime = 'binary'
  $srcDir = ''
  $version = $tag
  $zip = Join-Path $script:HomeDir 'forgeai-headless-download.zip'
  $downloaded = $false
  try {
    Download-File (Get-AssetUrl 'forgeai-headless-windows-x64.zip') $zip
    if ((Test-Path $zip) -and ((Get-Item $zip).Length -gt 10000)) { $downloaded = $true }
  } catch { $downloaded = $false }
  if ($downloaded) {
    $verDir = Join-Path $script:HomeDir ('versions\' + $tag)
    $tmpDir = $verDir + '.tmp'
    if (Test-Path $tmpDir) { Remove-Item -Recurse -Force $tmpDir }
    New-Item -ItemType Directory -Force -Path $tmpDir | Out-Null
    Expand-Archive -Path $zip -DestinationPath $tmpDir -Force
    if (-not (Test-Path (Join-Path $tmpDir 'forgeai-headless.exe'))) { Remove-Item -Force $zip -ErrorAction SilentlyContinue; Die '下载包中缺少 forgeai-headless.exe' }
    if (Test-Path $verDir) { Remove-Item -Recurse -Force $verDir }
    Move-Item -Path $tmpDir -Destination $verDir
    Remove-Item -Force $zip -ErrorAction SilentlyContinue
    Copy-CurrentDir $verDir
    Write-Ok ('已安装无头服务：' + (Join-Path $script:HomeDir 'current\forgeai-headless.exe'))
  } else {
    Remove-Item -Force $zip -ErrorAction SilentlyContinue
    Write-WarnMsg '官方预编译资源不可用，回退为源码运行（需要 git 与 Dart SDK）...'
    Install-SourceFallbackWin
    $runtime = 'source'
    $srcDir = $script:FallbackSrc
    $version = $script:FallbackVersion
  }

  Write-StartScripts
  Write-BaseEnv 'native'
  Write-Step '启动 ForgeAI 服务...'
  & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $script:HomeDir 'start.ps1') start
  if ($LASTEXITCODE -ne 0) {
    $errLog = Join-Path $script:HomeDir 'logs\server.err.log'
    if (Test-Path $errLog) { Write-WarnMsg '服务启动失败，输出最近日志：'; Get-Content -Tail 40 $errLog | Write-Host }
    Die 'ForgeAI 启动失败'
  }
  if (-not (Wait-Health $Port 30)) {
    $errLog = Join-Path $script:HomeDir 'logs\server.err.log'
    if (Test-Path $errLog) { Get-Content -Tail 40 $errLog | Write-Host }
    Die '服务未在预期时间内就绪'
  }

  $access = Detect-Access $Port
  Ensure-Firewall $Port
  $pubUrl = ''
  $lanUrl = $access.Url
  if ($access.Kind -eq 'public') { $pubUrl = $access.Url; $lanUrl = $access.Alt }
  Save-Env $runtime $srcDir $version $access.Url $access.Kind $pubUrl $lanUrl 'native'
  Write-AccessFile $access 'native'
  Show-Summary $access 'native' $version
}

# ------------------------------ 主流程 --------------------------------------
if ($Mode -eq 'docker') {
  Install-DockerModeWin
} else {
  Install-NativeModeWin
}
exit 0
#__FORGEAI_PS_END__
__FORGEAI_PS_PAYLOAD__
