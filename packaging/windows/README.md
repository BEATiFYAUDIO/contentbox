# Certifyd Core Windows x64 Packaging

This packaging layer wraps the existing Certifyd Core local web runtime. It does not replace Core with a desktop framework.

Installer choice: Inno Setup. It is lightweight, supports per-user installs, Start Menu/Desktop shortcuts, uninstall entries, icons, version metadata, post-install launch, and leaves user data outside the replaceable application directory.

## Layout

- Application/runtime files: `%LOCALAPPDATA%\Certifyd Core`
- Persistent Core user data: `%LOCALAPPDATA%\ContentBox`
- User runtime config: `%LOCALAPPDATA%\ContentBox\config\api.env`
- SQLite database: `%LOCALAPPDATA%\ContentBox\contentbox.db`
- Logs: `%LOCALAPPDATA%\ContentBox\logs`

Uninstall removes installed application/runtime files. It does not remove `%LOCALAPPDATA%\ContentBox`.

## Build Host

Build this artifact on Windows 10/11 x64 so native dependencies and Prisma engines are Windows-compatible.

Required on the build machine:

- PowerShell
- Internet access for the Node runtime download
- Inno Setup 6 with `ISCC.exe` available in PATH or installed under `Program Files`

The end user does not need Git, Node.js, npm, or Prisma.

## Signed release build

Run **Windows Installer Validation** manually from the trusted release branch.
The version must match its existing `v<version>` tag and exact 40-character source
commit. The default is production Beta 27, commit
`e657c4f062e64551fd65a203d04bed8dc0ddb9ef`. Packaging controls come from the workflow
revision; application and launcher source come from that immutable production
commit. Existing published release assets are never replaced by this workflow.

The jobs separate dependency installation, Azure signing, and application execution:

1. Build the Windows staging tree without Azure credentials.
2. Use GitHub OIDC and the protected `windows-release` environment to sign and
   timestamp unsigned packaged executables, native addons, libraries and scripts.
   Preserve valid vendor signatures; reject invalid existing signatures. Inno's
   signing hook signs its generated uninstaller and setup as well.
3. In a new runner without Azure access, verify the installer and every installed
   code file with SignTool and Get-AuthenticodeSignature. Check the expected
   publisher, timestamps, inventory and SHA-256 hashes. Run the existing launch,
   upgrade, reinstall, stop and user-data-preserving uninstall tests.

Only a successful validation job uploads the final review artifact:

```text
Certifyd-Core-Setup-<version>-win-x64-signed.exe
SHA256SUMS.txt
signature-inventory.json
windows-validation-summary.md
```

Intermediate stage and unvalidated candidate artifacts expire after one day.
They are not release outputs. Checksums are calculated after signing. No job has
release-write permission or deploys/publishes assets. Publication requires founder
approval and the successful validation result for those exact artifact hashes.

For local staging only (not a distributable installer):

```powershell
pwsh -NoProfile -File .\scripts\build-windows-installer.ps1 -Version 0.1.0-beta.27 -StageOnly
```

Unsigned installer compilation is disabled in both the build script and Inno
recipe. No macOS or Linux workflow is changed.

### Provider selection

Azure Artifact Signing Basic was activated on December 14, 2026 using the existing
subscription and verified individual publisher Darryl A Hillock. Public Trust
profile `certifyd-core-public` is active. `WINDOWS_SIGNING_ENABLED=true` and
`CERTIFYD_SIGNING_PROVIDER=artifact-signing` enable the protected signing job.
Signing defaults to enabled for release dispatches; unsigned staging remains
available for build tests but cannot produce a distributable installer.
Alternative providers have not been purchased or activated.

`windows-signing-provider.ps1` is the provider-specific boundary:

- `artifact-signing`: official SignTool Dlib and Azure metadata; active through OIDC.
- `certificate-store`: standard SignTool with an exact certificate thumbprint in
  `CurrentUser\My` or `LocalMachine\My`. This supports compatible hardware token
  middleware and cloud KSPs (for example SSL.com eSigner CKA) once provisioned.
  It never imports or exports a PFX/private key or passes token PINs on the command
  line. Provider authentication, middleware and runner provisioning are not yet
  implemented or validated for any alternative provider.

Both adapters require `CERTIFYD_SIGNING_SUBJECT` and a provider-supported RFC3161
`CERTIFYD_TIMESTAMP_URL`. Certificate-store signing additionally requires
`CERTIFYD_SIGNING_THUMBPRINT` and `CERTIFYD_SIGNING_STORE_LOCATION`. No provider or
timestamp is silently selected. Packaging, Inno hooks, verification, checksums and
installation tests remain shared. Use a controlled Windows signing machine for a
physical token; GitHub-hosted runners cannot access a USB token on the founder's PC.
Do not expose that machine or its signing key to pull-request code.

### Azure configuration

Inspect and reuse the existing paid subscription, signing account and validated
identity first. The approved service tier is Basic; use a **Public Trust** profile.
Do not create a duplicate account, invent an identity or submit identity documents
on behalf of the founder. Microsoft may require billing activation and identity
verification before signing can succeed.

Use a dedicated Entra application/service principal with a federated credential:

- Issuer: `https://token.actions.githubusercontent.com`
- Subject: `repo:BEATiFYAUDIO/contentbox:environment:windows-release`
- Audience: `api://AzureADTokenExchange`
- Role: **Artifact Signing Certificate Profile Signer**, scoped only to the
  selected certificate profile (not subscription Contributor).

Protect `windows-release` with selected-branch restrictions (main and the reviewed
signing branch) and founder review. Limit who can edit workflows and environment
configuration. Other branches must not be permitted to request this identity.
No stored Azure client secret is needed. Remove the temporary signing branch from
this policy after its changes are merged.

Set these non-secret environment variables from the actual Azure resources:

- `AZURE_CLIENT_ID`, `AZURE_TENANT_ID`, `AZURE_SUBSCRIPTION_ID`
- `ARTIFACT_SIGNING_ENDPOINT` (official regional HTTPS endpoint)
- `ARTIFACT_SIGNING_ACCOUNT`, `ARTIFACT_SIGNING_PROFILE`
- `CERTIFYD_SIGNING_SUBJECT` (exact validated X.509 subject; do not guess it)
- `CERTIFYD_SIGNING_PROVIDER`, `CERTIFYD_TIMESTAMP_URL` (explicit approved configuration)

The client uses the Azure CLI session established by azure/login; other credential
providers are excluded. Pin official Microsoft SDK/client versions and verify the
NuGet package signatures and Microsoft tool signatures before use. Never bypass
verification to make a release pass.

### Windows acceptance and rollback

The founder authorized GitHub Actions as the Beta 27 Windows release acceptance
path on December 14, 2026. Validate the exact signed artifact with Defender active,
current signatures, no scan exclusions, and real installation/runtime checks.
`verify_signed_run` runs those checks without rebuilding or signing; the optional
`public_installer_url` also verifies the released HTTPS download. Save protection
state and scan/install results. Physical Windows testing is not a release blocker
for this approved distribution; real-world SmartScreen behavior will be observed
at the next creator installation. CI does not prove browser download reputation,
and a valid signature does not guarantee the absence of SmartScreen warnings.

If signing or verification fails, no final release artifact is produced. Leave the
currently published beta unchanged, diagnose the failed gate and rerun. If rolling
back this integration, revert only the signing change on the release branch and
keep Windows publication paused; never fall back to an unsigned public release.
Disable the signing workflow or remove its profile-scoped role assignment to stop
signing access. Do not delete existing identities, subscription resources or
creator data as a rollback step.

References:
- https://learn.microsoft.com/en-us/azure/artifact-signing/quickstart
- https://learn.microsoft.com/en-us/azure/artifact-signing/how-to-signing-integrations
- https://learn.microsoft.com/en-us/azure/artifact-signing/concept-resources-roles
- https://github.com/Azure/artifact-signing-action/blob/main/docs/OIDC.md
- https://jrsoftware.org/inno-setup/documentation/topic_setup_signtool.htm

## First Run

The Start Menu/Desktop launcher:

1. Uses the bundled Node binary.
2. Creates `%LOCALAPPDATA%\ContentBox` if missing.
3. Creates `%LOCALAPPDATA%\ContentBox\config\api.env` if missing.
4. Generates a JWT secret if missing.
5. Sets SQLite `DATABASE_URL` to `%LOCALAPPDATA%\ContentBox\contentbox.db`.
6. Creates the SQLite file only if missing.
7. Runs bundled Prisma validation/client generation and preservation-safe database preparation: initialize an empty database, or validate an existing database without schema synchronization.
8. Starts the existing API/runtime.
9. Opens `http://127.0.0.1:4000`.

Existing databases and user data are never truncated, overwritten, replaced, or deleted by the launcher.

Use the Certifyd Core tray menu to enable or refresh LAN access. LAN mode binds
the private dashboard/API to the local network, records detected LAN addresses
in the private host allowlist, and opens the LAN
dashboard URL. The launcher also accepts `-Lan` for scripted use.

## Optional External Tools

Cloudflared remains optional and managed by existing Core behavior when public sharing is enabled. FFmpeg is not bundled in this first Windows packaging pass; media flows that shell out to `ffmpeg` still require it when those optional transformations are used.
