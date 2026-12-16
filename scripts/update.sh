#!/usr/bin/env bash
# ============================================================================
# ForgeAI 更新脚本（Linux / Windows 单文件；保留数据与 Token）
#
# 用法：
#   Linux  : bash scripts/update.sh
#   Windows: powershell -ExecutionPolicy Bypass -File scripts\update.ps1
#            （或 Git Bash 中运行 bash scripts/update.sh）
#
# 行为：
#   - Docker 模式：拉取最新镜像（失败时从源码重新构建）并重建容器；
#                  ./data（密钥/模型/Token 密文/机器种子）与 ./workspace 保持不变。
#   - 原生模式  ：下载最新预编译无头服务，原子切换版本并重启；
#                  失败自动回滚到旧版本；data/、workspace/、.env 保持不变。
#   - 源码回退模式：git 拉取最新源码并更新依赖后重启。
#
# 参数：
#   --force       强制重新安装当前最新版本（原生模式默认同版本跳过）
#   --check       只检查是否有新版本，不做修改
#   --home <dir>  安装目录（默认 ~/ForgeAI，或环境变量 FORGEAI_HOME）
#   --help, -h    显示帮助
# ============================================================================
set -uo pipefail

case "$(uname -s 2>/dev/null || echo unknown)" in
  MINGW*|MSYS*|CYGWIN*)
    if command -v powershell.exe >/dev/null 2>&1; then
      _tmp="${TMPDIR:-/tmp}/forgeai-update-$$.ps1"
      awk '/^#__FORGEAI_PS_UPDATE_START__$/{f=1;next} /^#__FORGEAI_PS_UPDATE_END__$/{f=0} f' "$0" > "$_tmp"
      _win_tmp="$_tmp"
      if command -v cygpath >/dev/null 2>&1; then _win_tmp="$(cygpath -w "$_tmp")"; fi
      powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$_win_tmp" "$@"
      _rc=$?
      rm -f "$_tmp"
      exit $_rc
    else
      echo "检测到 Windows 但未找到 powershell.exe。请在 PowerShell 中运行 update.ps1。" >&2
      exit 1
    fi
    ;;
esac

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
have() { command -v "$1" >/dev/null 2>&1; }

FORGEAI_REPO="${FORGEAI_REPO:-kiartap/ForgeAI}"
FORGEAI_HOME="${FORGEAI_HOME:-$HOME/ForgeAI}"
FORCE=0; CHECK_ONLY=0
while [ $# -gt 0 ]; do
  case "$1" in
    --force) FORCE=1; shift ;;
    --check) CHECK_ONLY=1; shift ;;
    --home) FORGEAI_HOME="${2:-}"; shift 2 ;;
    --help|-h) sed -n '2,26p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) die "未知参数：$1" ;;
  esac
done

ENV_FILE="$FORGEAI_HOME/.env"
[ -f "$ENV_FILE" ] || die "未找到安装配置 $ENV_FILE，请先运行 scripts/install.sh 安装。"
set -a
# shellcheck disable=SC1090
. "$ENV_FILE"
set +a
MODE="${FORGEAI_MODE:-}"
PORT="${FORGEAI_PORT:-8787}"
TOKEN="${FORGEAI_TOKEN:-}"
VERSION="${FORGEAI_VERSION:-unknown}"
RUNTIME="${FORGEAI_RUNTIME:-binary}"
SRC_DIR="${FORGEAI_SRC:-}"
ACCESS_URL="${FORGEAI_ACCESS_URL:-}"
LAN_URL="${FORGEAI_LAN_URL:-}"
DATA_DIR="${FORGEAI_DATA_DIR:-$FORGEAI_HOME/data}"
WORKSPACE_DIR="${FORGEAI_WORKSPACE:-$FORGEAI_HOME/workspace}"
[ -n "$MODE" ] || die "安装配置缺少 FORGEAI_MODE，请重新运行 install.sh。"

if [ "$(id -u)" -ne 0 ]; then SUDO="sudo"; else SUDO=""; fi
ARCH="$(uname -m)"
case "$ARCH" in x86_64|amd64) ARCH_TAG="x64" ;; aarch64|arm64) ARCH_TAG="arm64" ;; *) ARCH_TAG="$ARCH" ;; esac

http_code() { curl -s -o /dev/null -w '%{http_code}' --max-time 2 "$1" 2>/dev/null || true; }
wait_health() {
  local port="$1" tries="${2:-60}" i=0 code=""
  while [ "$i" -lt "$tries" ]; do
    code="$(http_code "http://127.0.0.1:${port}/")"
    case "$code" in 200|301|302|401) return 0 ;; esac
    sleep 2; i=$((i + 1))
  done
  return 1
}

set_env_value() {
  local key="$1" value="$2" tmp="$ENV_FILE.tmp"
  grep -v "^${key}=" "$ENV_FILE" > "$tmp" 2>/dev/null || true
  printf "%s='%s'\n" "$key" "$(printf '%s' "$value" | tr -d "'")" >> "$tmp"
  mv "$tmp" "$ENV_FILE"
  chmod 600 "$ENV_FILE" 2>/dev/null || true
}

latest_tag() {
  if [ -n "${FORGEAI_RELEASE_TAG:-}" ]; then echo "$FORGEAI_RELEASE_TAG"; return; fi
  local loc=""
  loc="$(curl -fsSI --max-time 10 "https://github.com/${FORGEAI_REPO}/releases/latest" 2>/dev/null | tr -d '\r' | awk 'tolower($1)=="location:"{print $2}' | tail -1 || true)"
  case "$loc" in */tag/*) basename "$loc" ;; *) echo "" ;; esac
}
asset_url() {
  local name="$1"
  if [ -n "${FORGEAI_ASSET_BASE:-}" ]; then echo "${FORGEAI_ASSET_BASE%/}/${name}"
  else echo "https://github.com/${FORGEAI_REPO}/releases/latest/download/${name}"; fi
}

ensure_git() {
  have git && return 0
  step "补全 git（系统包管理权限）…"
  if have apt-get; then $SUDO apt-get update -y && $SUDO env DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends git
  elif have dnf; then $SUDO dnf install -y git
  elif have yum; then $SUDO yum install -y git
  elif have pacman; then $SUDO pacman -Sy --noconfirm git
  elif have zypper; then $SUDO zypper --non-interactive install git
  elif have apk; then $SUDO apk add --no-cache git
  else die "未识别的包管理器，请手动安装 git"; fi
  have git || die "git 安装失败"
}

refresh_docker_cmd() {
  have docker || die "Docker 未安装，请重新运行 install.sh 安装。"
  if docker info >/dev/null 2>&1; then DOCKER_CMD=(docker); return 0; fi
  if have systemctl; then $SUDO systemctl start docker >/dev/null 2>&1 || true; fi
  if docker info >/dev/null 2>&1; then DOCKER_CMD=(docker); return 0; fi
  if $SUDO docker info >/dev/null 2>&1; then DOCKER_CMD=($SUDO docker); return 0; fi
  die "Docker 服务未运行，请先启动 Docker 后重试。"
}

print_result() {
  local ver="$1"
  local url="$ACCESS_URL"; [ -n "$url" ] || url="http://127.0.0.1:${PORT}"
  local lan_now=""
  lan_now="$(hostname -I 2>/dev/null | tr ' ' '\n' | grep -E '^[0-9]+(\.[0-9]+){3}$' | grep -v '^127\.' | head -1 || true)"
  printf '\n%s============================================================%s\n' "$C_GREEN$C_BOLD" "$C_RESET"
  printf '%s ForgeAI 更新完成%s\n' "$C_GREEN$C_BOLD" "$C_RESET"
  hr
  printf '  安装模式  : %s\n' "$MODE"
  printf '  当前版本  : %s\n' "$ver"
  printf '  %s访问地址  : %s%s\n' "$C_BOLD" "$url" "$C_RESET"
  printf '  %s访问 Token: %s%s\n' "$C_BOLD" "$TOKEN" "$C_RESET"
  if [ -n "$lan_now" ]; then printf '  局域网地址: http://%s:%s\n' "$lan_now" "$PORT"; fi
  printf '  数据目录  : %s（已保留）\n' "$DATA_DIR"
  printf '  工作区    : %s（已保留）\n' "$WORKSPACE_DIR"
  printf '%s============================================================%s\n\n' "$C_GREEN$C_BOLD" "$C_RESET"
}

# ------------------------------ --check -------------------------------------
if [ "$CHECK_ONLY" = "1" ]; then
  printf '当前版本: %s（模式 %s）\n' "$VERSION" "$MODE"
  if [ "$MODE" = "native" ] && [ "$RUNTIME" != "source" ]; then
    t="$(latest_tag)"; [ -n "$t" ] || t="(无法获取，可稍后重试)"
    printf '最新版本: %s\n' "$t"
  elif [ "$MODE" = "docker" ]; then
    printf 'Docker 模式：镜像 tag 为 ghcr.io/kiartap/forgeai:latest（运行 update.sh 即可拉取最新）\n'
  else
    printf '源码模式：运行 update.sh 将拉取 main 分支最新提交\n'
  fi
  exit 0
fi

# ------------------------------ Docker 更新 ---------------------------------
update_docker() {
  step "Docker 模式更新（数据目录与工作区保持不变）…"
  refresh_docker_cmd
  [ -f "$FORGEAI_HOME/docker-compose.yml" ] || die "缺少 $FORGEAI_HOME/docker-compose.yml，请重新运行 install.sh。"
  cd "$FORGEAI_HOME" || die "无法进入 $FORGEAI_HOME"
  local pulled=0
  step "拉取最新镜像 ghcr.io/kiartap/forgeai:latest …"
  if "${DOCKER_CMD[@]}" compose pull >/dev/null 2>&1; then
    pulled=1; ok "镜像已更新到最新"
  else
    warn "镜像拉取失败（可能未公开或网络受限），改用源码构建最新版本…"
  fi
  if [ "$pulled" != "1" ]; then
    ensure_git
    local src="$FORGEAI_HOME/src" repo="https://github.com/${FORGEAI_REPO}.git"
    if [ -d "$src/.git" ]; then
      git -C "$src" fetch --depth 1 origin main >/dev/null 2>&1 || true
      git -C "$src" reset --hard origin/main >/dev/null 2>&1 || git -C "$src" pull --ff-only || true
    else
      rm -rf "$src"
      git clone --depth 1 "$repo" "$src" || die "克隆仓库失败"
    fi
    "${DOCKER_CMD[@]}" compose build || die "本地构建镜像失败（旧容器仍在运行，数据未受影响）"
  fi
  step "重建并启动容器…"
  "${DOCKER_CMD[@]}" compose up -d --remove-orphans || die "启动容器失败"
  if ! wait_health "$PORT" 60; then
    "${DOCKER_CMD[@]}" compose logs --tail 40 >&2 || true
    die "新版本未在预期时间内就绪，请查看上方日志（数据目录 $DATA_DIR 未受影响）。"
  fi
  local ver="docker-latest"
  [ -n "${FORGEAI_RELEASE_TAG:-}" ] && ver="docker-${FORGEAI_RELEASE_TAG}"
  set_env_value FORGEAI_VERSION "$ver"
  VERSION="$ver"
  ok "容器已更新，数据目录与工作区完整保留"
  print_result "$VERSION"
}

# ------------------------------ 原生更新 ------------------------------------
update_native() {
  local start_sh="$FORGEAI_HOME/start.sh"
  [ -x "$start_sh" ] || die "缺少 $start_sh，请重新运行 install.sh。"

  if [ "$RUNTIME" = "source" ]; then
    step "停止当前服务…"
    "$start_sh" stop >/dev/null 2>&1 || true
    step "源码模式更新：拉取最新源码并更新依赖…"
    ensure_git
    local src="${SRC_DIR:-$FORGEAI_HOME/src}"
    [ -d "$src/.git" ] || die "源码目录不存在：$src，请重新运行 install.sh"
    git -C "$src" fetch --depth 1 origin main >/dev/null 2>&1 || true
    git -C "$src" reset --hard origin/main >/dev/null 2>&1 || git -C "$src" pull --ff-only || die "拉取源码失败"
    local dart="$FORGEAI_HOME/tools/dart-sdk/bin/dart"
    [ -x "$dart" ] || die "缺少 Dart SDK：$dart，请重新运行 install.sh"
    (cd "$src/core" && "$dart" pub get) || die "core 依赖更新失败"
    (cd "$src/headless" && "$dart" pub get) || die "headless 依赖更新失败"
    local ver="source-$(git -C "$src" rev-parse --short HEAD 2>/dev/null || echo unknown)"
    set_env_value FORGEAI_VERSION "$ver"; VERSION="$ver"
    "$start_sh" start || die "服务启动失败（数据与源码已保留，可查看 $FORGEAI_HOME/logs/server.log）"
    wait_health "$PORT" 30 || die "新版本未就绪，请查看日志"
    ok "源码已更新到 $ver，数据保留"
    print_result "$VERSION"
    return
  fi

  local tag asset="$FORGEAI_HOME/forgeai-headless-update.tar.gz"
  tag="$(latest_tag)"
  if [ -z "$tag" ]; then die "无法获取最新版本号（网络不可用或 API 受限），请稍后重试。"; fi
  if [ "$tag" = "$VERSION" ] && [ "$FORCE" != "1" ]; then
    ok "当前已是最新版本：$VERSION（使用 --force 可强制重装）"
    if ! wait_health "$PORT" 1; then
      "$start_sh" start >/dev/null 2>&1 || true
      wait_health "$PORT" 30 || warn "服务未运行，可执行 $start_sh start 查看原因"
    fi
    print_result "$VERSION"
    return
  fi
  if [ "$ARCH_TAG" != "x64" ]; then
    die "当前架构 $ARCH 暂无预编译更新包，请重新运行 install.sh 切换到源码模式。"
  fi
  step "下载新版本 ${tag} …"
  rm -f "$asset"
  curl -fsSL --retry 2 --connect-timeout 15 --max-time 600 -o "$asset" "$(asset_url "forgeai-headless-linux-x64.tar.gz")" || {
    rm -f "$asset"
    wait_health "$PORT" 1 || "$start_sh" start >/dev/null 2>&1 || true
    die "下载新版本失败，已保持旧版本运行。"
  }
  local dest="$FORGEAI_HOME/versions/${tag}"
  local tmp="${dest}.new"
  rm -rf "$tmp"; mkdir -p "$tmp"
  tar xzf "$asset" -C "$tmp" || { rm -rf "$tmp" "$asset"; die "解压更新包失败，旧版本未改动。"; }
  rm -f "$asset"
  [ -f "$tmp/forgeai-headless" ] || { rm -rf "$tmp"; die "更新包中缺少 forgeai-headless，旧版本未改动。"; }
  chmod +x "$tmp/forgeai-headless"
  rm -rf "$dest"; mv "$tmp" "$dest"

  step "停止当前服务…"
  "$start_sh" stop >/dev/null 2>&1 || true

  local prev_link="" prev_ver="$VERSION"
  if [ -L "$FORGEAI_HOME/current" ]; then prev_link="$(readlink "$FORGEAI_HOME/current" || true)"; fi
  ln -sfn "versions/${tag}" "$FORGEAI_HOME/current.tmp"
  mv -Tf "$FORGEAI_HOME/current.tmp" "$FORGEAI_HOME/current" || {
    rm -f "$FORGEAI_HOME/current.tmp"
    if [ -n "$prev_link" ]; then ln -sfn "$prev_link" "$FORGEAI_HOME/current"; fi
    "$start_sh" start >/dev/null 2>&1 || true
    die "切换版本失败，已恢复旧版本。"
  }

  set_env_value FORGEAI_VERSION "$tag"
  step "启动新版本 ${tag} …"
  if "$start_sh" start && wait_health "$PORT" 30; then
    VERSION="$tag"
    ok "已更新到 ${tag}，data/ 与 workspace/ 完整保留"
    print_result "$VERSION"
  else
    warn "新版本启动失败，正在回滚到旧版本 ${prev_ver} …"
    if [ -n "$prev_link" ]; then
      ln -sfn "$prev_link" "$FORGEAI_HOME/current.tmp" && mv -Tf "$FORGEAI_HOME/current.tmp" "$FORGEAI_HOME/current" || true
    fi
    set_env_value FORGEAI_VERSION "$prev_ver"
    "$start_sh" start >/dev/null 2>&1 || true
    tail -n 30 "$FORGEAI_HOME/logs/server.log" 2>/dev/null >&2 || true
    die "更新失败，已回滚到 ${prev_ver}。"
  fi
}

if [ "$MODE" = "docker" ]; then
  update_docker
elif [ "$MODE" = "native" ]; then
  update_native
else
  die "未知安装模式：$MODE"
fi
exit 0

: <<'__FORGEAI_PS_UPDATE_PAYLOAD__'
#__FORGEAI_PS_UPDATE_START__
# ============================================================================
# ForgeAI 更新脚本（Windows 实现；内嵌于 update.sh，由 update.ps1 调用）
# ============================================================================
$ErrorActionPreference = 'Stop'
try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch {}
try { [System.Net.ServicePointManager]::SecurityProtocol = [System.Net.SecurityProtocolType]::Tls12 } catch {}

$script:Repo = 'kiartap/ForgeAI'
if ($env:FORGEAI_REPO) { $script:Repo = $env:FORGEAI_REPO }
if ($env:FORGEAI_HOME) { $script:HomeDir = $env:FORGEAI_HOME } else { $script:HomeDir = Join-Path $env:USERPROFILE 'ForgeAI' }

$Force = $false
$CheckOnly = $false
$idx = 0
while ($idx -lt $args.Count) {
  $a = [string]$args[$idx]
  switch ($a) {
    '--force' { $Force = $true }
    '--check' { $CheckOnly = $true }
    '--home' { if ($idx + 1 -lt $args.Count) { $script:HomeDir = [string]$args[$idx + 1]; $idx++ } }
    '--help' {
      Write-Host 'ForgeAI 更新脚本（Windows）：--force  --check  --home <dir>'
      exit 0
    }
    '-h' {
      Write-Host 'ForgeAI 更新脚本（Windows）：--force  --check  --home <dir>'
      exit 0
    }
    default { Write-Host ("[错误] 未知参数：" + $a); exit 1 }
  }
}

function Write-Step([string]$m) { Write-Host ("==> " + $m) -ForegroundColor Cyan }
function Write-Ok([string]$m) { Write-Host ("[OK] " + $m) -ForegroundColor Green }
function Write-WarnMsg([string]$m) { Write-Host ("[!] " + $m) -ForegroundColor Yellow }
function Write-Hr { Write-Host '------------------------------------------------------------' -ForegroundColor DarkGray }
function Die([string]$m) { Write-Host ("[错误] " + $m) -ForegroundColor Red; exit 1 }

function Protect-File([string]$path) {
  try { & icacls $path /inheritance:r /grant:r ($env:USERNAME + ":(R,W)") *> $null } catch {}
}

function Write-TextFile([string]$path, [string]$text, [bool]$bom) {
  $enc = New-Object System.Text.UTF8Encoding($bom)
  [System.IO.File]::WriteAllText($path, $text, $enc)
}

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

function Update-SessionPath {
  $machine = [Environment]::GetEnvironmentVariable('Path', 'Machine')
  $user = [Environment]::GetEnvironmentVariable('Path', 'User')
  $env:Path = [string]$machine + ';' + [string]$user
}

function Download-File([string]$url, [string]$out) {
  $wc = New-Object System.Net.WebClient
  $wc.Headers.Add('User-Agent', 'ForgeAI-Installer')
  try { $wc.DownloadFile($url, $out) } finally { $wc.Dispose() }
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

function Test-DockerInfo {
  if (-not (Get-Command docker -ErrorAction SilentlyContinue)) { return $false }
  try { & docker info *> $null; return ($LASTEXITCODE -eq 0) } catch { return $false }
}

function Run-StartScript([string]$action) {
  $sp = Join-Path $script:HomeDir 'start.ps1'
  if (-not (Test-Path $sp)) { return $false }
  & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $sp $action | Out-Host
  return ($LASTEXITCODE -eq 0)
}

$EnvFile = Join-Path $script:HomeDir '.env'
if (-not (Test-Path $EnvFile)) { Die ("未找到安装配置 " + $EnvFile + "，请先运行 scripts\install.ps1 安装。") }
$EnvMap = Read-EnvFile $EnvFile
function Get-EnvOr([string]$k, [string]$def) {
  if ($EnvMap.ContainsKey($k) -and $EnvMap[$k]) { return [string]$EnvMap[$k] }
  return $def
}
$Mode = Get-EnvOr 'FORGEAI_MODE' ''
$Port = [int](Get-EnvOr 'FORGEAI_PORT' '8787')
$Token = Get-EnvOr 'FORGEAI_TOKEN' ''
$Version = Get-EnvOr 'FORGEAI_VERSION' 'unknown'
$Runtime = Get-EnvOr 'FORGEAI_RUNTIME' 'binary'
$SrcDir = Get-EnvOr 'FORGEAI_SRC' ''
$AccessUrl = Get-EnvOr 'FORGEAI_ACCESS_URL' ''
$DataDir = Get-EnvOr 'FORGEAI_DATA_DIR' (Join-Path $script:HomeDir 'data')
$WorkspaceDir = Get-EnvOr 'FORGEAI_WORKSPACE' (Join-Path $script:HomeDir 'workspace')
if (-not $Mode) { Die '安装配置缺少 FORGEAI_MODE，请重新运行 install.ps1。' }

function Show-Result([string]$ver) {
  $url = $AccessUrl
  if (-not $url) { $url = 'http://127.0.0.1:' + $Port }
  Write-Host ''
  Write-Host '============================================================' -ForegroundColor Green
  Write-Host ' ForgeAI 更新完成' -ForegroundColor Green
  Write-Hr
  Write-Host ('  安装模式  : ' + $Mode)
  Write-Host ('  当前版本  : ' + $ver)
  Write-Host ('  访问地址  : ' + $url) -ForegroundColor Cyan
  Write-Host ('  访问 Token: ' + $Token) -ForegroundColor Cyan
  Write-Host ('  数据目录  : ' + $DataDir + '（已保留）')
  Write-Host ('  工作区    : ' + $WorkspaceDir + '（已保留）')
  Write-Host '============================================================' -ForegroundColor Green
  Write-Host ''
}

if ($CheckOnly) {
  Write-Host ('当前版本: ' + $Version + '（模式 ' + $Mode + '）')
  if ($Mode -eq 'native' -and $Runtime -ne 'source') {
    $t = Get-LatestTag
    if (-not $t) { $t = '(无法获取，可稍后重试)' }
    Write-Host ('最新版本: ' + $t)
  } elseif ($Mode -eq 'docker') {
    Write-Host 'Docker 模式：镜像 tag 为 ghcr.io/kiartap/forgeai:latest（运行 update.ps1 即可拉取最新）'
  } else {
    Write-Host '源码模式：运行 update.ps1 将拉取 main 分支最新提交'
  }
  exit 0
}

function Update-DockerWin {
  Write-Step 'Docker 模式更新（数据目录与工作区保持不变）...'
  if (-not (Get-Command docker -ErrorAction SilentlyContinue)) { Die 'Docker 未安装，请重新运行 install.ps1 安装。' }
  if (-not (Test-DockerInfo)) {
    $exe = ''
    if ($env:ProgramFiles) { $c = Join-Path $env:ProgramFiles 'Docker\Docker\Docker Desktop.exe'; if (Test-Path $c) { $exe = $c } }
    if ($exe) { try { Start-Process -FilePath $exe | Out-Null } catch {} }
    Write-Step '等待 Docker 服务就绪（最多 150 秒）...'
    $ready = $false
    for ($n = 0; $n -lt 50; $n++) {
      if (Test-DockerInfo) { $ready = $true; break }
      Start-Sleep -Seconds 3
    }
    if (-not $ready) { Die 'Docker 服务未运行，请先启动 Docker Desktop 后重试。' }
  }
  if (-not (Test-Path (Join-Path $script:HomeDir 'docker-compose.yml'))) { Die '缺少 docker-compose.yml，请重新运行 install.ps1。' }
  Push-Location $script:HomeDir
  $pulled = $false
  try { & docker compose pull *> $null; if ($LASTEXITCODE -eq 0) { $pulled = $true } } catch { $pulled = $false }
  if ($pulled) { Write-Ok '镜像已更新到最新' }
  else {
    Write-WarnMsg '镜像拉取失败，改用源码构建最新版本...'
    if (-not (Get-Command git -ErrorAction SilentlyContinue)) {
      if (Get-Command winget -ErrorAction SilentlyContinue) {
        Write-Step '通过 winget 安装 Git（包 ID：Git.Git）...'
        & winget install --id Git.Git -e --accept-source-agreements --accept-package-agreements
        Update-SessionPath
      }
    }
    if (-not (Get-Command git -ErrorAction SilentlyContinue)) { Pop-Location; Die '缺少 git，无法本地构建镜像。' }
    $src = Join-Path $script:HomeDir 'src'
    $repoUrl = 'https://github.com/' + $script:Repo + '.git'
    if (Test-Path (Join-Path $src '.git')) {
      & git -C $src fetch --depth 1 origin main *> $null
      & git -C $src reset --hard origin/main *> $null
      if ($LASTEXITCODE -ne 0) { & git -C $src pull --ff-only | Out-Null }
    } else {
      if (Test-Path $src) { Remove-Item -Recurse -Force $src }
      & git clone --depth 1 $repoUrl $src
      if ($LASTEXITCODE -ne 0) { Pop-Location; Die '克隆仓库失败。' }
    }
    & docker compose build
    if ($LASTEXITCODE -ne 0) { Pop-Location; Die '本地构建镜像失败（旧容器仍在运行，数据未受影响）。' }
  }
  & docker compose up -d --remove-orphans
  if ($LASTEXITCODE -ne 0) { Pop-Location; Die '启动容器失败。' }
  if (-not (Wait-Health $Port 60)) {
    try { & docker compose logs --tail 40 } catch {}
    Pop-Location
    Die '新版本未在预期时间内就绪，请查看上方日志（数据目录未受影响）。'
  }
  Pop-Location
  $ver = 'docker-latest'
  if ($env:FORGEAI_RELEASE_TAG) { $ver = 'docker-' + $env:FORGEAI_RELEASE_TAG }
  $EnvMap['FORGEAI_VERSION'] = $ver
  Write-EnvFile $EnvFile $EnvMap
  Write-Ok '容器已更新，数据目录与工作区完整保留'
  Show-Result $ver
}

function Copy-DirContent([string]$fromDir, [string]$toDir) {
  if (Test-Path $toDir) { Remove-Item -Recurse -Force $toDir }
  New-Item -ItemType Directory -Force -Path $toDir | Out-Null
  Copy-Item -Path (Join-Path $fromDir '*') -Destination $toDir -Recurse -Force
}

function Update-NativeWin {
  $startPs1 = Join-Path $script:HomeDir 'start.ps1'
  if (-not (Test-Path $startPs1)) { Die '缺少 start.ps1，请重新运行 install.ps1。' }

  if ($Runtime -eq 'source') {
    Write-Step '停止当前服务...'
    try { & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $startPs1 stop *> $null } catch {}
    Write-Step '源码模式更新：拉取最新源码并更新依赖...'
    if (-not (Get-Command git -ErrorAction SilentlyContinue)) {
      if (Get-Command winget -ErrorAction SilentlyContinue) {
        Write-Step '通过 winget 安装 Git（包 ID：Git.Git）...'
        & winget install --id Git.Git -e --accept-source-agreements --accept-package-agreements
        Update-SessionPath
      }
    }
    if (-not (Get-Command git -ErrorAction SilentlyContinue)) { Die '缺少 git，无法更新源码。' }
    $src = $SrcDir; if (-not $src) { $src = Join-Path $script:HomeDir 'src' }
    if (-not (Test-Path (Join-Path $src '.git'))) { Die ('源码目录不存在：' + $src + '，请重新运行 install.ps1') }
    & git -C $src fetch --depth 1 origin main *> $null
    & git -C $src reset --hard origin/main *> $null
    if ($LASTEXITCODE -ne 0) { & git -C $src pull --ff-only | Out-Null }
    $dart = Join-Path $script:HomeDir 'tools\dart-sdk\bin\dart.exe'
    if (-not (Test-Path $dart)) { Die '缺少 Dart SDK，请重新运行 install.ps1。' }
    Push-Location (Join-Path $src 'core'); & $dart pub get; $c1 = $LASTEXITCODE; Pop-Location
    Push-Location (Join-Path $src 'headless'); & $dart pub get; $c2 = $LASTEXITCODE; Pop-Location
    if ($c1 -ne 0 -or $c2 -ne 0) { Die 'dart pub get 失败。' }
    $short = ''
    try { $short = [string](& git -C $src rev-parse --short HEAD) } catch {}
    if (-not $short) { $short = 'unknown' }
    $ver = 'source-' + $short
    $EnvMap['FORGEAI_VERSION'] = $ver; $EnvMap['FORGEAI_SRC'] = $src
    Write-EnvFile $EnvFile $EnvMap
    if (-not (Run-StartScript 'start')) { Die '服务启动失败（数据与源码已保留，请查看日志）。' }
    if (-not (Wait-Health $Port 30)) { Die '新版本未就绪，请查看日志。' }
    Write-Ok ('源码已更新到 ' + $ver + '，数据保留')
    Show-Result $ver
    return
  }

  $tag = Get-LatestTag
  if (-not $tag) { Die '无法获取最新版本号（网络不可用或 API 受限），请稍后重试。' }
  if ($tag -eq $Version -and -not $Force) {
    Write-Ok ('当前已是最新版本：' + $Version + '（使用 --force 可强制重装）')
    if (-not (Test-HttpReady $Port)) { Run-StartScript 'start' | Out-Null }
    Show-Result $Version
    return
  }
  Write-Step ('下载新版本 ' + $tag + ' ...')
  $zip = Join-Path $script:HomeDir 'forgeai-headless-update.zip'
  Remove-Item -Force $zip -ErrorAction SilentlyContinue
  $downloaded = $false
  try {
    Download-File (Get-AssetUrl 'forgeai-headless-windows-x64.zip') $zip
    if ((Test-Path $zip) -and ((Get-Item $zip).Length -gt 10000)) { $downloaded = $true }
  } catch { $downloaded = $false }
  if (-not $downloaded) {
    Remove-Item -Force $zip -ErrorAction SilentlyContinue
    Run-StartScript 'start' | Out-Null
    Die '下载新版本失败，已保持旧版本运行。'
  }
  $verDir = Join-Path $script:HomeDir ('versions\' + $tag)
  $tmpDir = $verDir + '.new'
  if (Test-Path $tmpDir) { Remove-Item -Recurse -Force $tmpDir }
  New-Item -ItemType Directory -Force -Path $tmpDir | Out-Null
  try {
    Expand-Archive -Path $zip -DestinationPath $tmpDir -Force
  } catch {
    Remove-Item -Recurse -Force $tmpDir -ErrorAction SilentlyContinue
    Remove-Item -Force $zip -ErrorAction SilentlyContinue
    Run-StartScript 'start' | Out-Null
    Die '解压更新包失败，旧版本未改动。'
  }
  Remove-Item -Force $zip -ErrorAction SilentlyContinue
  if (-not (Test-Path (Join-Path $tmpDir 'forgeai-headless.exe'))) {
    Remove-Item -Recurse -Force $tmpDir -ErrorAction SilentlyContinue
    Run-StartScript 'start' | Out-Null
    Die '更新包中缺少 forgeai-headless.exe，旧版本未改动。'
  }
  if (Test-Path $verDir) { Remove-Item -Recurse -Force $verDir }
  Move-Item -Path $tmpDir -Destination $verDir

  Write-Step '停止当前服务...'
  try { & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $startPs1 stop *> $null } catch {}

  $cur = Join-Path $script:HomeDir 'current'
  $prev = Join-Path $script:HomeDir 'previous'
  if (Test-Path $prev) { Remove-Item -Recurse -Force $prev }
  if (Test-Path $cur) { Copy-Item -Path $cur -Destination $prev -Recurse -Force }
  $prevVer = $Version
  Copy-DirContent $verDir $cur

  $EnvMap['FORGEAI_VERSION'] = $tag
  Write-EnvFile $EnvFile $EnvMap
  Write-Step ('启动新版本 ' + $tag + ' ...')
  $okStart = Run-StartScript 'start'
  if ($okStart -and (Wait-Health $Port 30)) {
    Write-Ok ('已更新到 ' + $tag + '，data\ 与 workspace\ 完整保留')
    Show-Result $tag
  } else {
    Write-WarnMsg ('新版本启动失败，正在回滚到旧版本 ' + $prevVer + ' ...')
    if (Test-Path $prev) { Copy-DirContent $prev $cur }
    $EnvMap['FORGEAI_VERSION'] = $prevVer
    Write-EnvFile $EnvFile $EnvMap
    Run-StartScript 'start' | Out-Null
    $errLog = Join-Path $script:HomeDir 'logs\server.err.log'
    if (Test-Path $errLog) { try { Get-Content -Tail 30 $errLog | Write-Host } catch {} }
    Die ('更新失败，已回滚到 ' + $prevVer + '。')
  }
}

if ($Mode -eq 'docker') { Update-DockerWin }
elseif ($Mode -eq 'native') { Update-NativeWin }
else { Die ('未知安装模式：' + $Mode) }
exit 0
#__FORGEAI_PS_UPDATE_END__
__FORGEAI_PS_UPDATE_PAYLOAD__
