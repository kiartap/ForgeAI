# ForgeAI 更新脚本（Windows 入口薄壳）
# 真正的 Windows 实现内嵌在 scripts/update.sh 中（跨平台单文件）：
#   powershell -ExecutionPolicy Bypass -File scripts\update.ps1
# 若同目录缺少 update.sh，会自动从 GitHub 仓库下载一份到临时目录再执行。
$ErrorActionPreference = 'Stop'
try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch {}
try { [System.Net.ServicePointManager]::SecurityProtocol = [System.Net.SecurityProtocolType]::Tls12 } catch {}

$markerStart = '#__FORGEAI_PS_UPDATE_START__'
$markerEnd = '#__FORGEAI_PS_UPDATE_END__'
$repo = 'kiartap/ForgeAI'
if ($env:FORGEAI_REPO) { $repo = $env:FORGEAI_REPO }
$selfDir = $PSScriptRoot
if (-not $selfDir) { $selfDir = Split-Path -Parent $MyInvocation.MyCommand.Path }
$shPath = Join-Path $selfDir 'update.sh'
if (-not (Test-Path $shPath)) {
  $shPath = Join-Path $env:TEMP 'forgeai-update.sh'
  Write-Host '[信息] 同目录未找到 update.sh，正在从 GitHub 下载...'
  $wc = New-Object System.Net.WebClient
  try { $wc.DownloadFile('https://raw.githubusercontent.com/' + $repo + '/main/scripts/update.sh', $shPath) } finally { $wc.Dispose() }
}
$text = [System.IO.File]::ReadAllText($shPath, [System.Text.Encoding]::UTF8)
$mStart = [regex]::Match($text, ('(?m)^' + [regex]::Escape($markerStart) + '\s*$'))
$mEnd = [regex]::Match($text, ('(?m)^' + [regex]::Escape($markerEnd) + '\s*$'))
if (-not $mStart.Success -or -not $mEnd.Success -or $mEnd.Index -le $mStart.Index) { Write-Host '[错误] update.sh 中缺少 Windows 实现段，请重新下载最新脚本。' -ForegroundColor Red; exit 1 }
$payload = $text.Substring($mStart.Index + $mStart.Length, $mEnd.Index - $mStart.Index - $mStart.Length)
$tmp = Join-Path $env:TEMP ('forgeai-update-' + [guid]::NewGuid().ToString('N') + '.ps1')
[System.IO.File]::WriteAllText($tmp, $payload, (New-Object System.Text.UTF8Encoding($true)))
$argList = @()
foreach ($a in $args) { $argList += [string]$a }
& powershell.exe -NoProfile -ExecutionPolicy Bypass -File $tmp @argList
$code = $LASTEXITCODE
Remove-Item -Force $tmp -ErrorAction SilentlyContinue
exit $code
