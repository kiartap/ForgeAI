# ForgeAI 原生环境一键安装脚本（Windows）
# 强制要求：显示将安装的内容、执行的命令和需要的权限，绝不静默安装。

Write-Host "=========================================="
Write-Host " ForgeAI 原生编译环境安装脚本 (Windows)"
Write-Host "=========================================="
Write-Host
Write-Host "即将安装/检查以下工具："
Write-Host "  - git          版本控制"
Write-Host "  - Dart SDK     ForgeAI 核心库与无头服务"
Write-Host "  - Flutter      Windows 桌面 UI"
Write-Host
Write-Host "需要的权限："
Write-Host "  - winget 可能需要管理员权限"
Write-Host
Write-Host "将执行的命令："
Write-Host "  winget install --id Git.Git"
Write-Host "  winget install --id Google.DartSDK"
Write-Host "  winget install --id Google.Flutter"
Write-Host

$answer = Read-Host "是否继续？输入 yes 确认"
if ($answer -ne "yes") {
  Write-Host "已取消，未做任何更改。"
  exit 0
}

function Install-Tool($id) {
  if (Get-Command $id -ErrorAction SilentlyContinue) {
    Write-Host "[OK] $id 已安装"
    return
  }
  Write-Host "[INSTALL] 安装 $id（可能需要管理员权限）"
  winget install --id $id
}

# git 的可执行名与 winget id 不同，单独处理
if (Get-Command git -ErrorAction SilentlyContinue) {
  Write-Host "[OK] git 已安装"
} else {
  Write-Host "[INSTALL] 安装 Git.Git（可能需要管理员权限）"
  winget install --id Git.Git
}

Write-Host
Write-Host "完成后运行："
Write-Host "  cd core; dart pub get; dart test"
Write-Host "  cd app; flutter pub get; flutter run -d windows"
