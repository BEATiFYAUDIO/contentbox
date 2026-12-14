param([switch]$VerificationOnly)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
if ($env:OS -ne 'Windows_NT') { throw 'Windows is required.' }
$toolRoot = Join-Path $env:RUNNER_TEMP 'certifyd-signing-tools'
New-Item -ItemType Directory -Force $toolRoot | Out-Null

function Install-PinnedPackage {
  param([string]$Name, [string]$Version)
  & nuget install $Name -Version $Version -Source https://api.nuget.org/v3/index.json `
    -OutputDirectory $toolRoot -NonInteractive -DirectDownload -PackageSaveMode nupkg | Out-Host
  if ($LASTEXITCODE -ne 0) { throw "Unable to obtain $Name $Version." }
  $package = Join-Path $toolRoot "$Name.$Version"
  & nuget verify -Signatures (Join-Path $package "$Name.$Version.nupkg") | Out-Host
  if ($LASTEXITCODE -ne 0) { throw "NuGet package signature verification failed: $Name." }
  return $package
}

$sdk = Install-PinnedPackage 'Microsoft.Windows.SDK.BuildTools' '10.0.26100.4188'
$signTool = @(Get-ChildItem $sdk -Recurse -Filter signtool.exe | Where-Object { $_.Directory.Name -eq 'x64' })
if ($signTool.Count -ne 1) { throw 'Expected one x64 SignTool.' }
$toolSignature = Get-AuthenticodeSignature $signTool[0].FullName
if ($toolSignature.Status -ne 'Valid' -or $toolSignature.SignerCertificate.Subject -notmatch 'O=Microsoft Corporation(?:,|$)') {
  throw 'SignTool is not validly signed by Microsoft.'
}
$env:CERTIFYD_SIGNTOOL = $signTool[0].FullName
"CERTIFYD_SIGNTOOL=$env:CERTIFYD_SIGNTOOL" | Out-File $env:GITHUB_ENV -Append -Encoding utf8
if ($VerificationOnly) { return }

if ($env:CERTIFYD_SIGNING_PROVIDER -eq 'certificate-store') {
  # Provider middleware/key access must be set up separately after approval.
  . (Join-Path $PSScriptRoot 'windows-signing-provider.ps1')
  $null = Get-WindowsSigningArguments -Path 'configuration-check.exe'
  return
}
if ($env:CERTIFYD_SIGNING_PROVIDER -ne 'artifact-signing') {
  throw 'No approved signing provider configured; signing remains disabled.'
}

foreach ($name in @('ARTIFACT_SIGNING_ENDPOINT', 'ARTIFACT_SIGNING_ACCOUNT', 'ARTIFACT_SIGNING_PROFILE', 'CERTIFYD_SIGNING_SUBJECT')) {
  if (-not [Environment]::GetEnvironmentVariable($name)) { throw "Missing environment configuration: $name." }
}
if ($env:ARTIFACT_SIGNING_ENDPOINT -notmatch '^https://[a-z0-9]+\.codesigning\.azure\.net/?$') {
  throw 'Expected an official regional Artifact Signing HTTPS endpoint.'
}
$client = Install-PinnedPackage 'Microsoft.ArtifactSigning.Client' '1.0.128'
$dlib = @(Get-ChildItem $client -Recurse -Filter Azure.CodeSigning.Dlib.dll | Where-Object { $_.Directory.Name -eq 'x64' })
if ($dlib.Count -ne 1) { throw 'Expected one x64 Artifact Signing Dlib.' }
$dlibSignature = Get-AuthenticodeSignature $dlib[0].FullName
if ($dlibSignature.Status -ne 'Valid' -or $dlibSignature.SignerCertificate.Subject -notmatch 'O=Microsoft Corporation(?:,|$)') {
  throw 'Artifact Signing Dlib is not validly signed by Microsoft.'
}
$env:CERTIFYD_SIGNING_DLIB = $dlib[0].FullName
$env:CERTIFYD_SIGNING_METADATA = Join-Path $toolRoot 'metadata.json'
@{
  Endpoint = $env:ARTIFACT_SIGNING_ENDPOINT
  CodeSigningAccountName = $env:ARTIFACT_SIGNING_ACCOUNT
  CertificateProfileName = $env:ARTIFACT_SIGNING_PROFILE
  CorrelationId = "$env:GITHUB_RUN_ID-$env:GITHUB_RUN_ATTEMPT"
  # azure/login exchanges the short-lived GitHub OIDC token; no client secret.
  ExcludeCredentials = @('EnvironmentCredential', 'WorkloadIdentityCredential',
    'ManagedIdentityCredential', 'SharedTokenCacheCredential', 'VisualStudioCredential',
    'VisualStudioCodeCredential', 'AzurePowerShellCredential', 'AzureDeveloperCliCredential',
    'InteractiveBrowserCredential')
} | ConvertTo-Json | Set-Content $env:CERTIFYD_SIGNING_METADATA -Encoding utf8
foreach ($name in @('CERTIFYD_SIGNING_DLIB', 'CERTIFYD_SIGNING_METADATA')) {
  "$name=$([Environment]::GetEnvironmentVariable($name))" | Out-File $env:GITHUB_ENV -Append -Encoding utf8
}
