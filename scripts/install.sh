#!/usr/bin/env bash
# ForgeAI 原生环境一键安装脚本（Linux / macOS）
# 强制要求：显示将安装的内容、执行的命令和需要的权限，绝不静默安装。
set -euo pipefail

echo "=========================================="
echo " ForgeAI 原生编译环境安装脚本"
echo "=========================================="
echo
echo "即将安装/检查以下工具："
echo "  - git        版本控制"
echo "  - Dart SDK   ForgeAI 核心库与无头服务（若未安装）"
echo "  - Flutter    Windows/Linux 桌面 UI（若未安装）"
echo "  - build-essential / curl / unzip  基础依赖"
echo
echo "需要的权限："
echo "  - 使用 sudo 安装系统包（apt / dnf / brew）"
echo
echo "将执行的命令（按系统选择其一）："
echo "  sudo apt-get update && sudo apt-get install -y git curl unzip build-essential"
echo "  # 或 dnf install -y git curl unzip gcc gcc-c++"
echo "  # 或 brew install git curl unzip"
echo

if [ "${FORGEAI_ASSUME_YES:-}" != "1" ]; then
  read -r -p "是否继续？输入 yes 确认: " answer
  if [ "$answer" != "yes" ]; then
    echo "已取消，未做任何更改。"
    exit 0
  fi
fi

install_pkg() {
  local pkg="$1"
  if command -v "$pkg" >/dev/null 2>&1; then
    echo "[OK] $pkg 已安装: $(command -v "$pkg")"
    return
  fi
  echo "[INSTALL] 安装 $pkg（需要 sudo 权限）"
  if command -v apt-get >/dev/null 2>&1; then
    sudo apt-get install -y "$pkg"
  elif command -v dnf >/dev/null 2>&1; then
    sudo dnf install -y "$pkg"
  elif command -v brew >/dev/null 2>&1; then
    brew install "$pkg"
  else
    echo "[WARN] 未识别的包管理器，请手动安装 $pkg"
  fi
}

for tool in git curl unzip; do
  install_pkg "$tool"
done

echo
echo "Dart / Flutter 安装请按官方指引（脚本不静默下载执行）："
echo "  https://dart.dev/get-dart"
echo "  https://docs.flutter.dev/get-started/install"
echo
echo "完成后运行："
echo "  cd core && dart pub get && dart test"
echo "  cd app && flutter pub get && flutter run -d linux"
echo "  cd headless && dart bin/serve.dart --project-root /your/project"
