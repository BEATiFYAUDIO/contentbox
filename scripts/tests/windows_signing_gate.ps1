# Runs on Windows or PowerShell on Linux; mocks certificate inspection only.
# Real trust-chain, SIP, Inno and installation checks run in Windows CI.
$ErrorActionPreference = 'Stop'
. (Join-Path (Split-Path $PSScriptRoot) 'windows-signing-common.ps1')
$env:CERTIFYD_SIGNING_SUBJECT = 'CN=Test Publisher, O=Test Publisher, C=CA'
$env:CERTIFYD_SIGNING_PROVIDER = 'artifact-signing'
$env:CERTIFYD_TIMESTAMP_URL = 'http://timestamp.acs.microsoft.com'
$script:passed = 0
function Expect-Failure([scriptblock]$Operation, [string]$Pattern) {
  try { & $Operation } catch {
    if ($_.Exception.Message -notmatch $Pattern) { throw }
    $script:passed++
    return
  }
  throw "Expected failure: $Pattern"
}

# Exercise the real native-process exit-code gate before replacing that function.
$env:CERTIFYD_SIGNTOOL = (Get-Process -Id $PID).Path
Expect-Failure { Invoke-SignTool -Arguments @('-NoProfile', '-Command', 'exit 7') } 'exit 7'
$env:CERTIFYD_SIGNTOOL = ''
Expect-Failure { Invoke-SignTool -Arguments @('verify') } 'Missing verified'

# The actual Beta 27 bcrypt package includes PE, ELF and Mach-O .node binaries.
$fixtureRoot = Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString())
New-Item -ItemType Directory $fixtureRoot | Out-Null
try {
  $pe = [byte[]]::new(128)
  $pe[0] = 0x4d; $pe[1] = 0x5a; $pe[60] = 64; $pe[64] = 0x50; $pe[65] = 0x45
  $windowsAddon = Join-Path $fixtureRoot 'windows.node'
  [IO.File]::WriteAllBytes($windowsAddon, $pe)
  [IO.File]::WriteAllBytes((Join-Path $fixtureRoot 'linux.node'), [byte[]]@(0x7f, 0x45, 0x4c, 0x46))
  [IO.File]::WriteAllBytes((Join-Path $fixtureRoot 'macos.node'), [byte[]]@(0xcf, 0xfa, 0xed, 0xfe))
  $selected = @(Get-WindowsCodeFiles $fixtureRoot)
  if ($selected.Count -ne 1 -or $selected[0].FullName -cne $windowsAddon) { throw 'Native format selection failed.' }
  $passed++
  $invalidAddon = Join-Path $fixtureRoot 'invalid.node'
  [IO.File]::WriteAllBytes($invalidAddon, [byte[]]@(1, 2, 3, 4))
  Expect-Failure { Get-WindowsCodeFiles $fixtureRoot } 'Unknown native addon format'
  $pe[64] = 0
  [IO.File]::WriteAllBytes($invalidAddon, $pe)
  Expect-Failure { Test-WindowsNativeAddon $invalidAddon } 'Invalid PE signature'
} finally { Remove-Item $fixtureRoot -Recurse -Force }

function New-TestSignature {
  [pscustomobject]@{
    Status = 'Valid'
    SignerCertificate = [pscustomobject]@{
      Subject = $env:CERTIFYD_SIGNING_SUBJECT
      EnhancedKeyUsageList = @([pscustomobject]@{ ObjectId = '1.3.6.1.5.5.7.3.3' })
    }
    TimeStamperCertificate = [pscustomobject]@{ Subject = 'Timestamp Authority' }
  }
}
function Get-AuthenticodeSignature { param($LiteralPath) $script:testSignature }
function Invoke-SignTool { param([string[]]$Arguments) $script:calls += ,$Arguments }
$script:calls = @()
$script:testSignature = New-TestSignature
Assert-WindowsSignature -Path 'test.exe' -RequirePublisher
if ($script:calls.Count -ne 1 -or '/pa' -notin $script:calls[0] -or '/all' -notin $script:calls[0] -or '/tw' -notin $script:calls[0]) {
  throw 'Trust and timestamp verification switches missing.'
}
$passed++
$script:testSignature.Status = 'HashMismatch'
Expect-Failure { Assert-WindowsSignature 'test.exe' -RequirePublisher } 'Invalid Authenticode'
$script:testSignature = New-TestSignature
$script:testSignature.SignerCertificate.Subject = 'CN=Somebody Else'
Expect-Failure { Assert-WindowsSignature 'test.exe' -RequirePublisher } 'Unexpected publisher'
# Existing valid third-party signatures are preserved rather than reissued.
Assert-WindowsSignature 'vendor.exe'
$passed++
$script:testSignature = New-TestSignature
$script:testSignature.TimeStamperCertificate = $null
Expect-Failure { Assert-WindowsSignature 'test.exe' -RequirePublisher } 'Missing trusted timestamp'
$script:testSignature = New-TestSignature
$script:testSignature.SignerCertificate.EnhancedKeyUsageList = @()
Expect-Failure { Assert-WindowsSignature 'test.exe' -RequirePublisher } 'Missing code-signing EKU'
$script:testSignature = New-TestSignature
$env:CERTIFYD_SIGNING_DLIB = ''
Expect-Failure { Add-WindowsSignature 'test.exe' } 'Missing CERTIFYD_SIGNING_DLIB'
$env:CERTIFYD_SIGNING_DLIB = 'test-dlib'
$env:CERTIFYD_SIGNING_METADATA = 'test-metadata'
$script:calls = @()
Add-WindowsSignature 'test.exe'
if ($script:calls.Count -ne 2 -or '/fd' -notin $script:calls[0] -or 'SHA256' -notin $script:calls[0] -or
    '/tr' -notin $script:calls[0] -or 'http://timestamp.acs.microsoft.com/' -notin $script:calls[0] -or
    $script:calls[1][0] -ne 'verify') { throw 'Signing must timestamp then verify.' }
$passed++
$script:testSignature.Status = 'NotTrusted'
Expect-Failure { Add-WindowsSignature 'test.exe' } 'Invalid Authenticode'
$script:testSignature = New-TestSignature
$env:CERTIFYD_SIGNING_PROVIDER = ''
Expect-Failure { Add-WindowsSignature 'test.exe' } 'No approved signing provider'
$env:CERTIFYD_SIGNING_PROVIDER = 'certificate-store'
$env:CERTIFYD_SIGNING_DLIB = ''
$env:CERTIFYD_SIGNING_METADATA = ''
$env:CERTIFYD_SIGNING_THUMBPRINT = 'not-a-thumbprint'
Expect-Failure { Add-WindowsSignature 'test.exe' } 'exact signing certificate thumbprint'
$env:CERTIFYD_SIGNING_THUMBPRINT = '0123456789abcdef0123456789abcdef01234567'
$env:CERTIFYD_SIGNING_STORE_LOCATION = 'CurrentUser'
$env:CERTIFYD_TIMESTAMP_URL = 'https://timestamp.example.test'
$script:calls = @()
Add-WindowsSignature 'a path with spaces.exe'
if ('/sha1' -notin $script:calls[0] -or '/dlib' -in $script:calls[0] -or '/sm' -in $script:calls[0] -or
    $script:calls[0][-1] -cne 'a path with spaces.exe') { throw 'Certificate-store adapter is not provider-independent.' }
$passed++
$env:CERTIFYD_SIGNING_STORE_LOCATION = 'LocalMachine'
$script:calls = @()
Add-WindowsSignature 'test.exe'
if ('/sm' -notin $script:calls[0]) { throw 'Machine store must be explicit.' }
$passed++
$env:CERTIFYD_TIMESTAMP_URL = 'file:///untrusted'
Expect-Failure { Add-WindowsSignature 'test.exe' } 'timestamp URL'
Write-Host "Signing gate regression cases: $passed PASS"
# Expected native failures above must not leak into the Actions PowerShell wrapper.
# Reaching this point means every assertion passed; real failures throw before here.
$global:LASTEXITCODE = 0
