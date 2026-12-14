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

function Get-WindowsCodeFiles {
  param([Parameter(Mandatory)][string]$Root)
  # Windows native addons use .node, not .dll. Sign first-party PowerShell too.
  Get-ChildItem -LiteralPath $Root -Recurse -File | Where-Object {
    $_.Extension.ToLowerInvariant() -in @('.exe', '.dll', '.node', '.ps1', '.psm1', '.psd1')
  }
}
