param(
  [Parameter(Mandatory)][string]$StageRoot,
  [Parameter(Mandatory)][string]$OutputDirectory,
  [Parameter(Mandatory)][ValidatePattern('^\d+\.\d+\.\d+(?:-[A-Za-z0-9.]+)?$')][string]$Version,
  [Parameter(Mandatory)][ValidatePattern('^[0-9a-f]{40}$')][string]$SourceCommit
)
. (Join-Path $PSScriptRoot 'windows-signing-common.ps1')
$StageRoot = (Resolve-Path $StageRoot).Path
New-Item -ItemType Directory -Force $OutputDirectory | Out-Null
$OutputDirectory = (Resolve-Path $OutputDirectory).Path
if (@(Get-ChildItem $OutputDirectory -Filter '*.exe').Count) { throw 'Output directory must not contain an existing installer.' }
if (@(Get-ChildItem $StageRoot -Recurse -Force -File -Include '.env', '.env.*').Count) {
  throw 'Refusing a stage containing environment files.'
}
$inventory = @()
$files = @(Get-WindowsCodeFiles $StageRoot)
if (-not $files.Count) { throw 'Empty Windows code inventory.' }
foreach ($file in $files) {
  $signature = Get-AuthenticodeSignature -LiteralPath $file.FullName
  $ours = $false
  if ($signature.Status -eq 'NotSigned') {
    Add-WindowsSignature -Path $file.FullName
    $ours = $true
  } elseif ($signature.Status -eq 'Valid') {
    # Preserve original vendor signatures; never overwrite a broken signature.
    Assert-WindowsSignature -Path $file.FullName
  } else {
    throw "Invalid existing signature ($($signature.Status)): $($file.FullName)."
  }
  $inventory += [ordered]@{
    path = [IO.Path]::GetRelativePath($StageRoot, $file.FullName).Replace('\', '/')
    sha256 = (Get-FileHash $file.FullName -Algorithm SHA256).Hash.ToLowerInvariant()
    certifydSigned = $ours
  }
}
$iscc = "${env:ProgramFiles(x86)}\Inno Setup 6\ISCC.exe"
if (-not (Test-Path $iscc)) { throw 'Inno Setup 6 compiler is required.' }
$hook = Join-Path $PSScriptRoot 'sign-windows-file.ps1'
$iss = Join-Path (Split-Path $PSScriptRoot) 'packaging/windows/CertifydCore.iss'
# Inno $q and $f are its documented quote and quoted filename placeholders.
$command = 'pwsh.exe -NoProfile -NonInteractive -File $q' + $hook + '$q -Path $f'
& $iscc "/SCertifydCodeSigning=$command" '/DSignedRelease=1' "/DSourceDir=$StageRoot" `
  "/DOutputDir=$OutputDirectory" "/DAppVersion=$Version" $iss
if ($LASTEXITCODE -ne 0) { throw "Inno compilation/signing failed (exit $LASTEXITCODE)." }
$installer = Join-Path $OutputDirectory "Certifyd-Core-Setup-$Version-win-x64-signed.exe"
Assert-WindowsSignature -Path $installer -RequirePublisher
$hash = (Get-FileHash $installer -Algorithm SHA256).Hash.ToLowerInvariant()
"$hash  $([IO.Path]::GetFileName($installer))" | Set-Content (Join-Path $OutputDirectory 'SHA256SUMS.txt') -Encoding ascii
@{
  sourceCommit = $SourceCommit
  version = $Version
  publisher = $env:CERTIFYD_SIGNING_SUBJECT
  installerSha256 = $hash
  files = $inventory
} | ConvertTo-Json -Depth 5 | Set-Content (Join-Path $OutputDirectory 'signature-inventory.json') -Encoding utf8
