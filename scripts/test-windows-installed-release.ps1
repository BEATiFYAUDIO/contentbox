# Existing Windows installer/runtime/data-preservation checks, extracted without changing application behavior.
$ErrorActionPreference = "Stop"

function Wait-ForHealth {
  param([int]$Seconds = 60)
  $deadline = (Get-Date).AddSeconds($Seconds)
  do {
    try {
      $response = Invoke-WebRequest -UseBasicParsing -Uri "http://127.0.0.1:4000/health" -TimeoutSec 2
      if ($response.StatusCode -eq 200) { return $true }
    } catch {
      Start-Sleep -Milliseconds 750
    }
  } while ((Get-Date) -lt $deadline)
  return $false
}

function Assert-Path {
  param([string]$Path)
  if (-not (Test-Path $Path)) {
    throw "Missing expected path: $Path"
  }
}

function Invoke-ExeChecked {
  param(
    [Parameter(Mandatory = $true)][string]$FilePath,
    [Parameter(Mandatory = $true)][string[]]$Arguments,
    [Parameter(Mandatory = $true)][string]$Label
  )
  $process = Start-Process -FilePath $FilePath -ArgumentList $Arguments -Wait -PassThru
  "$Label exit code=$($process.ExitCode)" | Tee-Object -Append windows-validation-summary.md
  if ($process.ExitCode -ne 0) {
    throw "$Label failed with exit code $($process.ExitCode)"
  }
}

$originalLocalAppData = $env:LOCALAPPDATA
$ciLocalAppData = Join-Path $env:RUNNER_TEMP "CertifydCoreLocalAppData"
$installDir = Join-Path $env:RUNNER_TEMP "Certifyd Core App"
$installer = $env:INSTALLER_PATH
New-Item -ItemType Directory -Force -Path $ciLocalAppData | Out-Null

$env:LOCALAPPDATA = $ciLocalAppData
$dataRoot = Join-Path $ciLocalAppData "ContentBox"
$dbPath = Join-Path $dataRoot "contentbox.db"
$desktopShortcut = Join-Path ([Environment]::GetFolderPath("Desktop")) "Certifyd Core.lnk"

"## Silent install and runtime validation" | Tee-Object -Append windows-validation-summary.md
$beta18Installer = Join-Path $env:RUNNER_TEMP "Certifyd-Core-Setup-0.1.0-beta.18-win-x64.exe"
Invoke-WebRequest -UseBasicParsing -Uri "https://github.com/BEATiFYAUDIO/contentbox/releases/download/v0.1.0-beta.18/Certifyd-Core-Setup-0.1.0-beta.18-win-x64.exe" -OutFile $beta18Installer
$beta18Hash = (Get-FileHash $beta18Installer -Algorithm SHA256).Hash.ToLowerInvariant()
if ($beta18Hash -ne "17de26ddd9c1bd59549b5539d5312736ea3ad4af13f8bafbfe2a001cd30fb717") {
  throw "Downloaded Beta 18 installer checksum did not match the published release."
}
Invoke-ExeChecked $beta18Installer @("/VERYSILENT", "/SUPPRESSMSGBOXES", "/NORESTART", "/CURRENTUSER", "/DIR=`"$installDir`"", "/TASKS=desktopicon") "Beta 18 install"
New-Item -ItemType Directory -Force -Path (Join-Path $dataRoot "config"), (Join-Path $dataRoot "state") | Out-Null
Set-Content -Path (Join-Path $dataRoot "upgrade-preservation-marker.txt") -Value "preserve Beta 18 user data" -Encoding UTF8
@(
  "DB_MODE=basic",
  "CONTENTBOX_ROOT=$dataRoot",
  "DATABASE_URL=file:$($dbPath.Replace('\', '/'))",
  "CONTENTBOX_PRIVATE_BIND=public",
  "CONTENTBOX_PRIVATE_ALLOWED_HOSTS=127.0.0.1,localhost,192.168.10.25",
  "PUBLIC_MODE=off",
  "PORT=4000",
  "APP_BASE_URL=http://192.168.10.25:4000",
  "JWT_SECRET=ci-only-ephemeral-launcher-validation-secret"
) | Set-Content -Path (Join-Path $dataRoot "config\api.env") -Encoding UTF8
Set-Content -Path (Join-Path $dataRoot "state\lan-enabled") -Value "enabled" -Encoding ASCII
Set-Content -Path (Join-Path $dataRoot "state\launcher-lan-hosts.txt") -Value "192.168.10.25" -Encoding ASCII

Invoke-ExeChecked $installer @("/VERYSILENT", "/SUPPRESSMSGBOXES", "/NORESTART", "/CURRENTUSER", "/DIR=`"$installDir`"", "/TASKS=desktopicon") "Signed release upgrade over Beta 18"
Assert-Path (Join-Path $dataRoot "upgrade-preservation-marker.txt")
& (Join-Path $PSScriptRoot "verify-windows-installed-signatures.ps1") -InstallRoot $installDir -InventoryPath $env:CERTIFYD_SIGNATURE_INVENTORY


Assert-Path (Join-Path $installDir "runtime\node\node.exe")
Assert-Path (Join-Path $installDir "apps\api\src\server.ts")
Assert-Path (Join-Path $installDir "apps\dashboard\dist\index.html")
Assert-Path (Join-Path $installDir "launcher\CertifydCore.Launcher.ps1")
Assert-Path (Join-Path $installDir "launcher\CertifydCore.Control.ps1")
Assert-Path (Join-Path $installDir "launcher\CertifydCore.Firewall.ps1")
Assert-Path (Join-Path $installDir "launcher\CertifydCore.Stop.ps1")
Assert-Path (Join-Path $installDir "launcher\CertifydCore.Status.ps1")
Assert-Path (Join-Path $env:APPDATA "Microsoft\Windows\Start Menu\Programs\Certifyd Core\Certifyd Core.lnk")
if (Test-Path (Join-Path $env:APPDATA "Microsoft\Windows\Start Menu\Programs\Certifyd Core\Stop Certifyd Core.lnk")) { throw "Legacy Stop shortcut was not removed" }
if (Test-Path (Join-Path $env:APPDATA "Microsoft\Windows\Start Menu\Programs\Certifyd Core\Certifyd Core Status.lnk")) { throw "Legacy Status shortcut was not removed" }
Assert-Path $desktopShortcut

"Silent install=PASS" | Tee-Object -Append windows-validation-summary.md
"Desktop and Start Menu shortcuts=PASS" | Tee-Object -Append windows-validation-summary.md
"Install dir=$installDir" | Tee-Object -Append windows-validation-summary.md
"CI LOCALAPPDATA=$ciLocalAppData" | Tee-Object -Append windows-validation-summary.md

# Exercise the normal installed shortcut and its LAN path under Windows
# PowerShell 5.1. This path previously collided with the read-only,
# case-insensitive $Host automatic variable.
$env:CERTIFYD_LAUNCHER_NO_UI = "1"
$env:CERTIFYD_NO_BROWSER = "1"
$shortcut = (New-Object -ComObject WScript.Shell).CreateShortcut($desktopShortcut)
if ($shortcut.TargetPath -notmatch '(?i)powershell\.exe$' -or $shortcut.Arguments -notlike '*CertifydCore.Control.ps1*') {
  throw "Desktop shortcut does not target the installed Certifyd Core tray controller."
}
$windowsPowerShellVersion = (& powershell.exe -NoProfile -Command '$PSVersionTable.PSVersion.ToString()').Trim()
if (-not $windowsPowerShellVersion.StartsWith('5.1')) {
  throw "Expected Windows PowerShell 5.1, found $windowsPowerShellVersion."
}
& powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $env:GITHUB_WORKSPACE "scripts\tests\windows_launcher_powershell51.ps1") -LauncherPath (Join-Path $installDir "launcher\CertifydCore.Launcher.ps1")
if ($LASTEXITCODE -ne 0) {
  throw "Windows PowerShell 5.1 LAN host case regression failed with exit code $LASTEXITCODE."
}
"Windows PowerShell 5.1 zero/one/multiple LAN address cases=PASS" | Tee-Object -Append windows-validation-summary.md
& powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $installDir "launcher\CertifydCore.Launcher.ps1") -Lan
if ($LASTEXITCODE -ne 0) {
  throw "Installed LAN launcher failed under Windows PowerShell 5.1 with exit code $LASTEXITCODE."
}
if (-not (Wait-ForHealth -Seconds 75)) {
  Get-Content (Join-Path $dataRoot "logs\certifyd-core.err.log") -ErrorAction SilentlyContinue
  throw "Core did not pass /health after launch."
}

Assert-Path $dbPath
$health = Invoke-WebRequest -UseBasicParsing -Uri "http://127.0.0.1:4000/health" -TimeoutSec 5
if ($health.StatusCode -ne 200) {
  throw "/health returned $($health.StatusCode)"
}
$dashboard = Invoke-WebRequest -UseBasicParsing -Uri "http://127.0.0.1:4000/" -TimeoutSec 5
if ($dashboard.StatusCode -ne 200) {
  throw "Dashboard returned $($dashboard.StatusCode)"
}

"Core start=PASS" | Tee-Object -Append windows-validation-summary.md
"Beta 18 in-place upgrade=PASS" | Tee-Object -Append windows-validation-summary.md
"Installed LAN launcher under Windows PowerShell $windowsPowerShellVersion=PASS" | Tee-Object -Append windows-validation-summary.md
"/health=PASS" | Tee-Object -Append windows-validation-summary.md
"Dashboard=PASS" | Tee-Object -Append windows-validation-summary.md
"Database exists=PASS" | Tee-Object -Append windows-validation-summary.md

$pidFile = Join-Path $dataRoot "state\certifyd-core.pid"
Assert-Path $pidFile
$pidBeforeRepeatLaunch = (Get-Content $pidFile -Raw).Trim()
$env:CERTIFYD_NO_BROWSER = "1"
powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $installDir "launcher\CertifydCore.Launcher.ps1")
Remove-Item Env:CERTIFYD_NO_BROWSER -ErrorAction SilentlyContinue
$pidAfterRepeatLaunch = (Get-Content $pidFile -Raw).Trim()
if ($pidAfterRepeatLaunch -ne $pidBeforeRepeatLaunch) {
  throw "Repeated launcher invocation replaced the healthy Core process ($pidBeforeRepeatLaunch -> $pidAfterRepeatLaunch)."
}
$matchingCoreProcesses = @(Get-CimInstance Win32_Process | Where-Object {
  $_.ExecutablePath -eq (Join-Path $installDir "runtime\node\node.exe") -and
  $_.CommandLine -match 'src[\\/]server\.ts'
})
if ($matchingCoreProcesses.Count -ne 1) {
  throw "Repeated launcher invocation left $($matchingCoreProcesses.Count) installed Core API processes; expected exactly one."
}
$coreProcess = Get-Process -Id $matchingCoreProcesses[0].ProcessId -ErrorAction Stop
if ($coreProcess.MainWindowHandle -ne 0) {
  throw "Installed Core API process owns a visible console window."
}
"Core API console hidden=PASS" | Tee-Object -Append windows-validation-summary.md
Start-Process -FilePath $shortcut.TargetPath -ArgumentList $shortcut.Arguments -WorkingDirectory $shortcut.WorkingDirectory
Start-Sleep -Seconds 3
$controllerProcesses = @(Get-CimInstance Win32_Process | Where-Object {
  $_.Name -ieq "powershell.exe" -and
  $_.CommandLine -like "*CertifydCore.Control.ps1*" -and
  $_.CommandLine -like "*$installDir*"
})
if ($controllerProcesses.Count -ne 1) {
  throw "Desktop shortcut left $($controllerProcesses.Count) tray controller processes; expected exactly one."
}
"Installed desktop shortcut tray-controller command=PASS" | Tee-Object -Append windows-validation-summary.md
$controllerProcess = Get-Process -Id $controllerProcesses[0].ProcessId -ErrorAction Stop
if ($controllerProcess.MainWindowHandle -ne 0) {
  throw "Installed tray controller owns a visible console window."
}
"Tray controller running without visible console=PASS" | Tee-Object -Append windows-validation-summary.md
"Repeated launch single-process behavior=PASS" | Tee-Object -Append windows-validation-summary.md

$statusOutput = "`n" | powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $installDir "launcher\CertifydCore.Status.ps1") 2>&1 | Out-String
if ($statusOutput -notmatch "Alive:\s+True" -or $statusOutput -notmatch "Health:\s+True") {
  $statusOutput
  throw "Status helper did not report the running Core state."
}
"Status=PASS" | Tee-Object -Append windows-validation-summary.md

Set-Content -Path (Join-Path $dataRoot "ci-preservation-marker.txt") -Value "preserve user data" -Encoding UTF8
$dbSizeBefore = (Get-Item $dbPath).Length

powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $installDir "launcher\CertifydCore.Stop.ps1")
Start-Sleep -Seconds 2
try {
  Invoke-WebRequest -UseBasicParsing -Uri "http://127.0.0.1:4000/health" -TimeoutSec 2 | Out-Null
  throw "Core still responded after stop."
} catch {
  if ($_.Exception.Message -eq "Core still responded after stop.") { throw }
}
"Stop=PASS" | Tee-Object -Append windows-validation-summary.md

# Stop only the tray controller started from this isolated install.
foreach ($controller in $controllerProcesses) {
  Stop-Process -Id $controller.ProcessId -Force -ErrorAction SilentlyContinue
}
Remove-Item Env:CERTIFYD_LAUNCHER_NO_UI -ErrorAction SilentlyContinue
Remove-Item Env:CERTIFYD_NO_BROWSER -ErrorAction SilentlyContinue

Invoke-ExeChecked $installer @("/VERYSILENT", "/SUPPRESSMSGBOXES", "/NORESTART", "/CURRENTUSER", "/DIR=`"$installDir`"", "/TASKS=desktopicon") "Silent reinstall"
Assert-Path (Join-Path $dataRoot "ci-preservation-marker.txt")
Assert-Path $dbPath
"Reinstall=PASS" | Tee-Object -Append windows-validation-summary.md

powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $installDir "launcher\CertifydCore.Launcher.ps1")
if (-not (Wait-ForHealth -Seconds 75)) {
  throw "Core did not pass /health after reinstall launch."
}
powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $installDir "launcher\CertifydCore.Stop.ps1")
"Restart persistence=PASS" | Tee-Object -Append windows-validation-summary.md

$uninstaller = Join-Path $installDir "unins000.exe"
Assert-Path $uninstaller
. (Join-Path $PSScriptRoot "windows-signing-common.ps1")
Assert-WindowsSignature -Path $uninstaller -RequirePublisher
"Signed uninstaller=PASS" | Tee-Object -Append windows-validation-summary.md
Invoke-ExeChecked $uninstaller @("/VERYSILENT", "/SUPPRESSMSGBOXES", "/NORESTART") "Silent uninstall"
Start-Sleep -Seconds 2

if (Test-Path (Join-Path $installDir "launcher\CertifydCore.Launcher.ps1")) {
  throw "Application files were not removed by uninstall."
}
if (Test-Path (Join-Path $env:APPDATA "Microsoft\Windows\Start Menu\Programs\Certifyd Core")) {
  throw "Start Menu shortcuts were not removed by uninstall."
}
if (Test-Path (Join-Path ([Environment]::GetFolderPath("Desktop")) "Certifyd Core.lnk")) {
  throw "Desktop shortcut was not removed by uninstall."
}
Assert-Path $dataRoot
Assert-Path $dbPath
Assert-Path (Join-Path $dataRoot "ci-preservation-marker.txt")
$dbSizeAfter = (Get-Item $dbPath).Length
if ($dbSizeAfter -le 0 -or $dbSizeBefore -le 0) {
  throw "Database size was unexpectedly empty."
}

"Uninstall=PASS" | Tee-Object -Append windows-validation-summary.md
"User data preserved=PASS" | Tee-Object -Append windows-validation-summary.md
"DB size before reinstall=$dbSizeBefore" | Tee-Object -Append windows-validation-summary.md
"DB size after uninstall=$dbSizeAfter" | Tee-Object -Append windows-validation-summary.md

$env:LOCALAPPDATA = $originalLocalAppData
