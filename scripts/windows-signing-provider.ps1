# Provider-specific arguments only. Packaging, timestamp verification, publisher
# checks, checksum generation and installation tests are shared by all providers.
function Get-WindowsSigningArguments {
  param([Parameter(Mandatory)][string]$Path)
  if (-not $env:CERTIFYD_SIGNING_SUBJECT) { throw 'Missing CERTIFYD_SIGNING_SUBJECT.' }
  $timestamp = $null
  if (-not [Uri]::TryCreate($env:CERTIFYD_TIMESTAMP_URL, [UriKind]::Absolute, [ref]$timestamp) -or
      $timestamp.Scheme -notin @('http', 'https') -or $timestamp.UserInfo -or $timestamp.Fragment) {
    throw 'A configured RFC3161 timestamp URL is required.'
  }
  $arguments = @('sign', '/v', '/fd', 'SHA256', '/tr', $timestamp.AbsoluteUri, '/td', 'SHA256')
  switch ($env:CERTIFYD_SIGNING_PROVIDER) {
    'artifact-signing' {
      foreach ($name in @('CERTIFYD_SIGNING_DLIB', 'CERTIFYD_SIGNING_METADATA')) {
        if (-not [Environment]::GetEnvironmentVariable($name)) { throw "Missing $name." }
      }
      $arguments += @('/dlib', $env:CERTIFYD_SIGNING_DLIB, '/dmdf', $env:CERTIFYD_SIGNING_METADATA)
    }
    'certificate-store' {
      # A CA/token/cloud KSP provisions this certificate. No private key is
      # exported, imported from PFX, or passed to this adapter.
      if ($env:CERTIFYD_SIGNING_THUMBPRINT -notmatch '^[0-9a-fA-F]{40}$') {
        throw 'An exact signing certificate thumbprint is required.'
      }
      if ($env:CERTIFYD_SIGNING_STORE_LOCATION -notin @('CurrentUser', 'LocalMachine')) {
        throw 'Certificate store location must be CurrentUser or LocalMachine.'
      }
      $arguments += @('/s', 'My', '/sha1', $env:CERTIFYD_SIGNING_THUMBPRINT)
      if ($env:CERTIFYD_SIGNING_STORE_LOCATION -eq 'LocalMachine') { $arguments += '/sm' }
    }
    default { throw 'No approved signing provider configured; signing remains disabled.' }
  }
  return $arguments + $Path
}
