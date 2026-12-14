# Only strengthens protections on a disposable GitHub-hosted Windows runner.
$ErrorActionPreference = 'Stop'
if ($env:GITHUB_ACTIONS -ne 'true' -or $env:RUNNER_ENVIRONMENT -ne 'github-hosted' -or $env:OS -ne 'Windows_NT') {
  throw 'This security setup is restricted to disposable GitHub-hosted Windows runners.'
}
$started = Get-Date
Get-MpComputerStatus | Select-Object AMRunningMode,AMServiceEnabled,AntivirusEnabled,RealTimeProtectionEnabled,BehaviorMonitorEnabled,IoavProtectionEnabled,AntivirusSignatureVersion | ConvertTo-Json | Set-Content defender-before.json
# The hosted image can also force passive mode; restore active antivirus here.
$passivePolicy = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows Advanced Threat Protection'
if (Test-Path $passivePolicy) { Set-ItemProperty -Path $passivePolicy -Name ForceDefenderPassiveMode -Value 0 -Type DWord }
# Undo the runner image's performance exclusions; never add a release exclusion.
$pref = Get-MpPreference
foreach ($property in @('ExclusionPath','ExclusionProcess','ExclusionExtension')) {
  foreach ($value in @($pref.$property)) {
    if ($value) { $args = @{}; $args[$property] = $value; Remove-MpPreference @args }
  }
}
Set-MpPreference -DisableRealtimeMonitoring $false -DisableBehaviorMonitoring $false -DisableIOAVProtection $false -DisableScriptScanning $false -DisableArchiveScanning $false -DisableBlockAtFirstSeen $false -MAPSReporting Advanced -SubmitSamplesConsent SendSafeSamples -PUAProtection Enabled
Update-MpSignature
$required = @('AMServiceEnabled','AntivirusEnabled','RealTimeProtectionEnabled','BehaviorMonitorEnabled','IoavProtectionEnabled')
$deadline = (Get-Date).AddSeconds(90)
do {
  $status = Get-MpComputerStatus
  $missing = @($required | Where-Object { -not $status.$_ })
  if (-not $missing.Count) { break }
  Start-Sleep -Seconds 3
} while ((Get-Date) -lt $deadline)
$status | Select-Object AMRunningMode,AMServiceEnabled,AntivirusEnabled,RealTimeProtectionEnabled,BehaviorMonitorEnabled,IoavProtectionEnabled,AntivirusSignatureVersion | ConvertTo-Json | Set-Content defender-after-activation.json
foreach ($property in $required) {
  if (-not $status.$property) { throw "Required Windows protection is not enabled: $property" }
}
$pref = Get-MpPreference
if (@($pref.ExclusionPath | Where-Object { $_ }).Count -or @($pref.ExclusionProcess | Where-Object { $_ }).Count -or @($pref.ExclusionExtension | Where-Object { $_ }).Count) { throw 'Defender scan exclusions remain.' }
if ($pref.DisableScriptScanning -or $pref.DisableArchiveScanning -or $pref.DisableBlockAtFirstSeen) { throw 'Required scanning protection remains disabled.' }
$status | Select-Object AMServiceEnabled,AntivirusEnabled,RealTimeProtectionEnabled,BehaviorMonitorEnabled,IoavProtectionEnabled,AntivirusSignatureVersion,AntivirusSignatureLastUpdated | ConvertTo-Json | Set-Content defender-enabled.json
$installer = (Resolve-Path $env:INSTALLER_PATH).Path
if ((Get-FileHash $installer -Algorithm SHA256).Hash.ToLowerInvariant() -cne $env:EXPECTED_INSTALLER_SHA256) { throw 'Signed candidate checksum mismatch.' }
. (Join-Path $PSScriptRoot 'windows-signing-common.ps1')
Assert-WindowsSignature -Path $installer -RequirePublisher
Start-MpScan -ScanType CustomScan -ScanPath $installer
$threats = @(Get-MpThreatDetection | Where-Object { $_.InitialDetectionTime -ge $started })
if ($threats.Count) { $threats | ConvertTo-Json -Depth 5 | Set-Content defender-detections.json; throw 'Defender reported a detection during release scanning.' }
'Defender real-time, behavior, download, script, archive and cloud protection enabled; exclusions empty; signed installer custom scan passed.' | Tee-Object -Append windows-validation-summary.md
& (Join-Path $PSScriptRoot 'test-windows-installed-release.ps1')
$after = Get-MpComputerStatus
if (-not $after.RealTimeProtectionEnabled -or -not $after.AntivirusEnabled) { throw 'Defender protection changed during installation validation.' }
$threats = @(Get-MpThreatDetection | Where-Object { $_.InitialDetectionTime -ge $started })
if ($threats.Count) { $threats | ConvertTo-Json -Depth 5 | Set-Content defender-detections.json; throw 'Defender reported a detection during install/runtime validation.' }
'Windows protected installation, launch, signature verification and data preservation=PASS' | Tee-Object -Append windows-validation-summary.md
'Windows Server CI is not an observation of consumer SmartScreen browser prompts.' | Tee-Object -Append windows-validation-summary.md
