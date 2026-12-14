param(
  [Parameter(Mandatory)][string]$InstallRoot,
  [Parameter(Mandatory)][string]$InventoryPath
)
. (Join-Path $PSScriptRoot 'windows-signing-common.ps1')
$inventory = Get-Content $InventoryPath -Raw | ConvertFrom-Json
if (-not $inventory.files.Count -or $inventory.publisher -cne $env:CERTIFYD_SIGNING_SUBJECT) {
  throw 'Missing inventory or unexpected publisher.'
}
$expected = @{}
foreach ($entry in $inventory.files) {
  $relative = $entry.path -replace '^app/', ''
  if ($relative -match '(^|[\\/])\.\.([\\/]|$)' -or [IO.Path]::IsPathRooted($relative)) {
    throw 'Unsafe inventory path.'
  }
  $path = Join-Path $InstallRoot $relative
  if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { throw "Missing installed code: $relative." }
  if ((Get-FileHash $path -Algorithm SHA256).Hash -ne $entry.sha256) { throw "Installed hash mismatch: $relative." }
  Assert-WindowsSignature -Path $path -RequirePublisher:([bool]$entry.certifydSigned)
  $expected[[IO.Path]::GetFullPath($path)] = $true
}
$uninstaller = Join-Path $InstallRoot 'unins000.exe'
Assert-WindowsSignature -Path $uninstaller -RequirePublisher
$expected[[IO.Path]::GetFullPath($uninstaller)] = $true
foreach ($file in Get-WindowsCodeFiles $InstallRoot) {
  if (-not $expected.ContainsKey($file.FullName)) { throw "Uninventoried installed code: $($file.FullName)." }
}
Write-Host 'Installed signatures, publisher, timestamps, code inventory and SHA-256 hashes: PASS'
