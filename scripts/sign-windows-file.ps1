param([Parameter(Mandatory)][string]$Path)
try {
  . (Join-Path $PSScriptRoot 'windows-signing-common.ps1')
  Add-WindowsSignature -Path $Path
} catch {
  Write-Error $_
  exit 1
}
