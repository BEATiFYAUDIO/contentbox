Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Invoke-SignTool {
  param([Parameter(Mandatory)][string[]]$Arguments)
  if (-not $env:CERTIFYD_SIGNTOOL -or -not (Test-Path -LiteralPath $env:CERTIFYD_SIGNTOOL)) {
    throw 'Missing verified Windows SDK SignTool.'
  }
  & $env:CERTIFYD_SIGNTOOL @Arguments | Out-Host
  if ($LASTEXITCODE -ne 0) { throw "SignTool failed (exit $LASTEXITCODE)." }
}

function Assert-WindowsSignature {
  param([Parameter(Mandatory)][string]$Path, [switch]$RequirePublisher)
  $signature = Get-AuthenticodeSignature -LiteralPath $Path
  if ($signature.Status -ne 'Valid' -or -not $signature.SignerCertificate) {
    throw "Invalid Authenticode signature: $Path ($($signature.Status))."
  }
  $arguments = @('verify', '/pa', '/all', '/v')
  if ($RequirePublisher) {
    if (-not $env:CERTIFYD_SIGNING_SUBJECT) { throw 'Expected validated publisher subject is required.' }
    if ($signature.SignerCertificate.Subject -cne $env:CERTIFYD_SIGNING_SUBJECT) {
      throw "Unexpected publisher: $Path."
    }
    if (-not $signature.TimeStamperCertificate) { throw "Missing trusted timestamp: $Path." }
    $eku = @($signature.SignerCertificate.EnhancedKeyUsageList | ForEach-Object { [string]$_.ObjectId })
    if ('1.3.6.1.5.5.7.3.3' -notin $eku) { throw "Missing code-signing EKU: $Path." }
    $arguments += '/tw'
  }
  Invoke-SignTool -Arguments ($arguments + $Path)
}

function Add-WindowsSignature {
  param([Parameter(Mandatory)][string]$Path)
  . (Join-Path $PSScriptRoot 'windows-signing-provider.ps1')
  # Verify immediately. Never return a successful signing hook after a failed
  # service request, invalid signature, wrong publisher, or missing timestamp.
  Invoke-SignTool -Arguments (Get-WindowsSigningArguments -Path $Path)
  Assert-WindowsSignature -Path $Path -RequirePublisher
}

function Test-WindowsNativeAddon {
  param([Parameter(Mandatory)][string]$Path)
  $stream = [IO.File]::OpenRead($Path)
  $reader = [IO.BinaryReader]::new($stream)
  try {
    if ($stream.Length -lt 4) { throw "Invalid native addon: $Path." }
    $magic = $reader.ReadUInt32()
    # npm packages can contain Linux ELF and macOS Mach-O builds alongside PE.
    # Preserve them, but do not submit non-Windows binaries to Authenticode.
    if ($magic -in @(0x464c457fL, 0xfeedfaceL, 0xfeedfacfL, 0xcefaedfeL, 0xcffaedfeL)) { return $false }
    if (($magic -band 0xffff) -ne 0x5a4d -or $stream.Length -lt 64) { throw "Unknown native addon format: $Path." }
    $stream.Position = 60
    $offset = $reader.ReadUInt32()
    if ($offset -lt 64 -or $offset -gt ($stream.Length - 4)) { throw "Invalid PE header: $Path." }
    $stream.Position = $offset
    if ($reader.ReadUInt32() -ne 0x00004550) { throw "Invalid PE signature: $Path." }
    return $true
  } finally { $reader.Dispose(); $stream.Dispose() }
}

function Get-WindowsCodeFiles {
  param([Parameter(Mandatory)][string]$Root)
  # Windows native addons use .node, not .dll. Sign first-party PowerShell too.
  Get-ChildItem -LiteralPath $Root -Recurse -File | Where-Object {
    $extension = $_.Extension.ToLowerInvariant()
    if ($extension -eq '.node') { Test-WindowsNativeAddon -Path $_.FullName }
    else { $extension -in @('.exe', '.dll', '.ps1', '.psm1', '.psd1') }
  }
}
