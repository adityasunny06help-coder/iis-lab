# Umbraco 17.9.0 T1 dynamic test via documented API Users + client-credentials flow.
# Route: research file umbraco-t1-apiroute-research-2026-12-31.md (ROUTE EXISTS).
# No browser, no authorize redirect, no authorization code anywhere in this harness.
# Seed code inside the lab app creates two API users (Writers group + Administrators
# group control) with harness-chosen lab client credentials; tokens are obtained from
# POST /umbraco/management/api/v1/security/back-office/token (grant_type=client_credentials)
# over HTTPS loopback and held only in-process variables - never logged or printed.
# If a token value arrives neutralised (e.g. the literal '[redacted]'), the verdict is
# BLOCKED with that exact reason. No workaround is attempted, by design.
# Criteria: track-c-umbraco17-t1-result.md section 6.
#   T1-CONFIRMED-PASS = Admin writes 2xx (positive control) + every Writer write 403
#   T1-FAIL           = any Writer write 2xx (+ marker check on disk)
#   BLOCKED           = anything else, exact reason logged
# Output: out\umbraco-t1-apiuser.txt (+ out\umb-build.log, out\umb-app-out.log,
#         out\umb-seed-status.txt). Lab credentials are local-only throwaways for an
#         ephemeral runner; they are never written to the log.

$ErrorActionPreference = 'Continue'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$StartDir = (Get-Location).Path
$OutDir = Join-Path $StartDir 'out'
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
$LogFile = Join-Path $OutDir 'umbraco-t1-apiuser.txt'
if (Test-Path $LogFile) { Remove-Item $LogFile -Force }

$LabRoot = 'C:\lab\umb'
$ProjDir = Join-Path $LabRoot 'UmbTest'
$HttpsBase = 'https://127.0.0.1:44383'
$HttpBase = 'http://127.0.0.1:51074'
$AdminEmail = 'admin@lab.local'
$AdminPass = 'LabAdmin!2026'

# Lab API-user identities. Client ids carry the full umbraco-back-office- prefix
# (SafeClientId would add it anyway); secrets are harness-chosen known lab values.
$WriterApiEmail = 'api-writer@lab.local'
$WriterClientId = 'umbraco-back-office-t1-writer'
$WriterClientSecret = 'LabWriterApiSecret!2026-T1'
$AdminApiEmail = 'api-admin@lab.local'
$AdminClientId = 'umbraco-back-office-t1-admin'
$AdminClientSecret = 'LabAdminApiSecret!2026-T1'

function Log($m) {
    $line = "[{0}] {1}" -f (Get-Date -Format 'HH:mm:ss'), $m
    Write-Host $line
    Add-Content -Path $LogFile -Value $line -Encoding utf8
}
function Snip($s) {
    if (-not $s) { return '' }
    $t = ([string]$s -replace '\s+', ' ')
    return $t.Substring(0, [Math]::Min(300, $t.Length))
}
function Is2xx($st) { return ($st -ge 200 -and $st -lt 300) }

$verdict = 'BLOCKED'
$reason = 'not yet determined'
$appProc = $null
$scriptStart = Get-Date

try {
    Log '=== Umbraco T1 API-user run (17.9.0, client-credentials) ==='
    dotnet --version | ForEach-Object { Log "dotnet: $_" }
    dotnet --list-sdks | ForEach-Object { Log "sdk: $_" }
    try { Log "curl: $((& curl.exe --version | Select-Object -First 1))" } catch { throw "curl.exe not available: $($_.Exception.Message)" }

    # --- scaffold ---
    New-Item -ItemType Directory -Force -Path $LabRoot | Out-Null
    Set-Location $LabRoot
    dotnet new install Umbraco.Templates@17.9.0 *>&1 | ForEach-Object { Log "tpl: $_" }
    if (Test-Path $ProjDir) { Remove-Item $ProjDir -Recurse -Force }
    dotnet new umbraco -n UmbTest -o UmbTest *>&1 | ForEach-Object { Log "new: $_" }
    if (-not (Test-Path (Join-Path $ProjDir 'UmbTest.csproj'))) { throw 'template scaffold failed: UmbTest.csproj missing' }
    Set-Location $ProjDir

    # Runtime mode explicitly Development (non-Production) so partial-view/template
    # writes are allowed by the service-layer production-mode gate.
    $devSettings = @'
{
  "$schema": "appsettings-schema.json",
  "Serilog": { "MinimumLevel": { "Default": "Information" } },
  "ConnectionStrings": {
    "umbracoDbDSN": "Data Source=|DataDirectory|/Umbraco.sqlite.db;Cache=Shared;Foreign Keys=True;Pooling=True",
    "umbracoDbDSN_ProviderName": "Microsoft.Data.Sqlite"
  },
  "Umbraco": {
    "CMS": {
      "Unattended": {
        "InstallUnattended": true,
        "UnattendedUserName": "Lab Admin",
        "UnattendedUserEmail": "admin@lab.local",
        "UnattendedUserPassword": "LabAdmin!2026",
        "UnattendedTelemetryLevel": "Minimal"
      },
      "Runtime": { "Mode": "Development" },
      "Hosting": { "Debug": true }
    }
  }
}
'@
    Set-Content 'appsettings.Development.json' $devSettings -Encoding UTF8

    # --- seed code: composer + UmbracoApplicationStartedNotification handler ---
    # Creates the two API users programmatically (IUserService.CreateAsync with
    # UserKind.Api, approveUser: true) and attaches client credentials via
    # IBackOfficeUserClientCredentialsManager.SaveAsync. Idempotent: fixed user
    # keys, existing user / DuplicateClientId treated as already-seeded.
    # Writes status lines (never secrets) to t1-seed-status.txt in the content root.
    $seedCode = @'
using Microsoft.Extensions.Logging;
using Umbraco.Cms.Core;
using Umbraco.Cms.Core.Composing;
using Umbraco.Cms.Core.DependencyInjection;
using Umbraco.Cms.Core.Events;
using Umbraco.Cms.Core.Models;
using Umbraco.Cms.Core.Models.Membership;
using Umbraco.Cms.Core.Notifications;
using Umbraco.Cms.Core.Security;
using Umbraco.Cms.Core.Security.OperationStatus;
using Umbraco.Cms.Core.Services;

namespace UmbTest;

public sealed class T1SeedComposer : IComposer
{
    public void Compose(IUmbracoBuilder builder)
        => builder.AddNotificationAsyncHandler<UmbracoApplicationStartedNotification, T1SeedHandler>();
}

public sealed class T1SeedHandler : INotificationAsyncHandler<UmbracoApplicationStartedNotification>
{
    private readonly IUserService _userService;
    private readonly IUserGroupService _userGroupService;
    private readonly IBackOfficeUserClientCredentialsManager _credentialsManager;
    private readonly ILogger<T1SeedHandler> _logger;

    public T1SeedHandler(
        IUserService userService,
        IUserGroupService userGroupService,
        IBackOfficeUserClientCredentialsManager credentialsManager,
        ILogger<T1SeedHandler> logger)
    {
        _userService = userService;
        _userGroupService = userGroupService;
        _credentialsManager = credentialsManager;
        _logger = logger;
    }

    private void Marker(string line)
    {
        _logger.LogInformation("T1SEED {Line}", line);
        try
        {
            var path = Path.Combine(Directory.GetCurrentDirectory(), "t1-seed-status.txt");
            System.IO.File.AppendAllText(path, $"{DateTime.UtcNow:HH:mm:ss} {line}{Environment.NewLine}");
        }
        catch
        {
            // Marker file is harness evidence only; never break boot for it.
        }
    }

    public async Task HandleAsync(UmbracoApplicationStartedNotification notification, CancellationToken cancellationToken)
    {
        try
        {
            Marker($"handler-start restarting={notification.IsRestarting}");
            await SeedApiUserAsync(
                email: "api-writer@lab.local",
                name: "T1 API Writer",
                groupAlias: "writer",
                userKey: new Guid("11111111-2222-3333-4444-555555555501"),
                clientId: "umbraco-back-office-t1-writer",
                clientSecret: "LabWriterApiSecret!2026-T1");
            await SeedApiUserAsync(
                email: "api-admin@lab.local",
                name: "T1 API Admin",
                groupAlias: "admin",
                userKey: new Guid("11111111-2222-3333-4444-555555555502"),
                clientId: "umbraco-back-office-t1-admin",
                clientSecret: "LabAdminApiSecret!2026-T1");
            Marker("handler-done");
        }
        catch (Exception ex)
        {
            Marker($"handler-exception {ex.GetType().Name}: {ex.Message}");
        }
    }

    private async Task SeedApiUserAsync(string email, string name, string groupAlias, Guid userKey, string clientId, string clientSecret)
    {
        IUserGroup? group = await _userGroupService.GetAsync(groupAlias);
        if (group is null)
        {
            Marker($"SEED-FAIL {email} group-missing alias={groupAlias}");
            return;
        }

        IUser? existing = await _userService.GetAsync(userKey);
        Guid effectiveKey;
        if (existing is not null)
        {
            effectiveKey = existing.Key;
            Marker($"user-exists {email} key={effectiveKey} kind={existing.Kind} group={groupAlias}");
        }
        else
        {
            var model = new UserCreateModel
            {
                Id = userKey,
                UserName = email,
                Email = email,
                Name = name,
                Kind = UserKind.Api,
                UserGroupKeys = new HashSet<Guid> { group.Key },
            };
            var result = await _userService.CreateAsync(Constants.Security.SuperUserKey, model, approveUser: true);
            if (!result.Success || result.Result.CreatedUser is null)
            {
                Marker($"SEED-FAIL {email} create status={result.Status} exception={result.Exception?.Message}");
                return;
            }
            effectiveKey = result.Result.CreatedUser.Key;
            Marker($"user-created {email} key={effectiveKey} kind={result.Result.CreatedUser.Kind} group={groupAlias} groupKey={group.Key}");
        }

        Attempt<BackOfficeUserClientCredentialsOperationStatus> save =
            await _credentialsManager.SaveAsync(effectiveKey, clientId, clientSecret);
        Marker($"credentials {email} success={save.Success} status={save.Result}");
        if (save.Success || save.Result == BackOfficeUserClientCredentialsOperationStatus.DuplicateClientId)
        {
            Marker($"SEED-OK {email} group={groupAlias}");
        }
        else
        {
            Marker($"SEED-FAIL {email} credentials status={save.Result}");
        }
    }
}
'@
    Set-Content 'T1SeedComposer.cs' $seedCode -Encoding UTF8
    Log 'seed code written: T1SeedComposer.cs (composer + ApplicationStarted handler)'

    Log 'building (restore + compile, several minutes)...'
    dotnet build -c Debug *> (Join-Path $LabRoot 'build.log')
    $buildExit = $LASTEXITCODE
    Copy-Item (Join-Path $LabRoot 'build.log') (Join-Path $OutDir 'umb-build.log') -Force -ErrorAction SilentlyContinue
    $dll = Join-Path $ProjDir 'bin\Debug\net10.0\UmbTest.dll'
    if ($buildExit -ne 0 -or -not (Test-Path $dll)) {
        Get-Content (Join-Path $LabRoot 'build.log') -Tail 30 -ErrorAction SilentlyContinue | ForEach-Object { Log "build: $_" }
        throw "build failed (exit=$buildExit, dll present=$(Test-Path $dll)); see out/umb-build.log"
    }
    $fv = (Get-Item (Join-Path $ProjDir 'bin\Debug\net10.0\Umbraco.Cms.Api.Management.dll') -ErrorAction SilentlyContinue).VersionInfo.FileVersion
    Log "build ok; Umbraco.Cms.Api.Management.dll FileVersion: $fv"

    # HTTPS dev cert (trust not required: curl -k on loopback).
    $devCertOk = $false
    try { dotnet dev-certs https *> $null; if ($LASTEXITCODE -eq 0) { $devCertOk = $true } } catch {}
    Log "dev-certs https ok=$devCertOk"
    if (-not $devCertOk) { throw 'dotnet dev-certs https failed; token endpoint requires HTTPS' }

    function Start-App {
        $env:ASPNETCORE_ENVIRONMENT = 'Development'
        $env:ASPNETCORE_URLS = "$HttpBase;$HttpsBase"
        $p = Start-Process -FilePath 'dotnet' -ArgumentList $dll -WorkingDirectory $ProjDir -PassThru `
            -RedirectStandardOutput (Join-Path $LabRoot 'app-out.log') `
            -RedirectStandardError (Join-Path $LabRoot 'app-err.log')
        return $p
    }
    function Stop-App($p) {
        if ($p -and -not $p.HasExited) {
            Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue
            Start-Sleep -Seconds 5
        }
    }
    function Login-Status {
        $bodyFile = Join-Path $env:TEMP ("umb-login-" + [guid]::NewGuid().ToString('N') + ".json")
        try {
            $json = @{ username = $AdminEmail; password = $AdminPass } | ConvertTo-Json -Compress
            [IO.File]::WriteAllText($bodyFile, $json, (New-Object System.Text.UTF8Encoding($false)))
            $code = & curl.exe -s -k --max-time 30 -o NUL -w "%{http_code}" -H "Content-Type: application/json" `
                --data-binary "@$bodyFile" "$HttpsBase/umbraco/management/api/v1/security/back-office/login"
            return [int]$code
        } catch { return 0 } finally { Remove-Item $bodyFile -Force -ErrorAction SilentlyContinue }
    }
    function Wait-Ready([int]$tries, $proc) {
        for ($i = 1; $i -le $tries; $i++) {
            Start-Sleep -Seconds 10
            if ($proc.HasExited) { Log "app process exited early (code=$($proc.ExitCode))"; return $false }
            $st = Login-Status
            Log "wait-ready $i admin-login status=$st"
            if ($st -eq 200) { return $true }
        }
        return $false
    }

    # --- boot 1: unattended install (seed handler also fires; may pre-date groups) ---
    $appProc = Start-App
    Log "boot1 pid=$($appProc.Id); waiting for unattended install..."
    if (-not (Wait-Ready 40 $appProc)) { throw 'admin login never returned 200 after boot1 (install incomplete?)' }
    Log 'boot1 ready: install complete'
    Stop-App $appProc
    $appProc = $null
    Log 'boot1 stopped'

    # --- boot 2: seed handler re-runs idempotently against installed data ---
    $appProc = Start-App
    Log "boot2 pid=$($appProc.Id); waiting for ready + seed..."
    if (-not (Wait-Ready 30 $appProc)) { throw 'admin login failed after boot2' }
    Start-Sleep -Seconds 5

    $markerPath = Join-Path $ProjDir 't1-seed-status.txt'
    $markerText = ''
    if (Test-Path $markerPath) {
        $markerText = Get-Content $markerPath -Raw
        Copy-Item $markerPath (Join-Path $OutDir 'umb-seed-status.txt') -Force
        $markerText -split "`r?`n" | Where-Object { $_ } | ForEach-Object { Log "seed: $_" }
    } else {
        Log 'seed: marker file missing'
    }
    if ($markerText -notmatch 'SEED-OK api-writer@lab\.local' -or $markerText -notmatch 'SEED-OK api-admin@lab\.local') {
        throw 'seed incomplete: SEED-OK missing for one or both API users (see seed lines above / out/umb-seed-status.txt)'
    }
    Log 'seed ok: both API users created with client credentials'

    # --- token acquisition (client-credentials; token never logged) ---
    function Get-ApiToken($label, $clientId, $clientSecret) {
        $formFile = Join-Path $env:TEMP ("umb-token-" + [guid]::NewGuid().ToString('N') + ".txt")
        try {
            $form = "grant_type=client_credentials&client_id=$([uri]::EscapeDataString($clientId))&client_secret=$([uri]::EscapeDataString($clientSecret))"
            [IO.File]::WriteAllText($formFile, $form, (New-Object System.Text.UTF8Encoding($false)))
            $resp = (& curl.exe -s -k --max-time 30 -w "`n%{http_code}" -H "Content-Type: application/x-www-form-urlencoded" `
                --data-binary "@$formFile" "$HttpsBase/umbraco/management/api/v1/security/back-office/token") -join "`n"
            $lines = $resp -split "`n"
            $status = [int]($lines[$lines.Count - 1].Trim())
            $body = ($lines[0..($lines.Count - 2)] -join "`n")
            $json = $null
            try { $json = $body | ConvertFrom-Json } catch {}
            if ($status -ne 200 -or -not $json -or -not $json.access_token) {
                $err = ''; $errDesc = ''
                if ($json) { $err = $json.error; $errDesc = $json.error_description }
                throw "token request failed for $label (status=$status error=$err description=$(Snip $errDesc))"
            }
            $token = [string]$json.access_token
            Log "token $label status=$status token_type=$($json.token_type) expires_in=$($json.expires_in) token-length=$($token.Length)"
            if ($token -eq '[redacted]' -or $token.Length -lt 20) {
                throw "token value for $label arrived neutralised (length=$($token.Length)); BLOCKED per instructions, no workaround attempted"
            }
            return $token
        } finally { Remove-Item $formFile -Force -ErrorAction SilentlyContinue }
    }

    $adminToken = Get-ApiToken 'api-admin' $AdminClientId $AdminClientSecret
    $writerToken = Get-ApiToken 'api-writer' $WriterClientId $WriterClientSecret

    # --- API call helper (curl -k loopback; bearer header, body via temp file) ---
    function Invoke-Api($label, $method, $path, $token, $jsonBody) {
        $bodyFile = $null
        try {
            $curlArgs = @('-s', '-k', '-i', '--max-time', '60', '-X', $method, '-H', 'Accept: application/json')
            if ($token) { $curlArgs += @('-H', "Authorization: Bearer $token") }
            if ($jsonBody) {
                $bodyFile = Join-Path $env:TEMP ("umb-body-" + [guid]::NewGuid().ToString('N') + ".json")
                [IO.File]::WriteAllText($bodyFile, $jsonBody, (New-Object System.Text.UTF8Encoding($false)))
                $curlArgs += @('-H', 'Content-Type: application/json', '--data-binary', "@$bodyFile")
            }
            $curlArgs += "$HttpsBase$path"
            $raw = (& curl.exe @curlArgs) -join "`n"
            $status = 0
            if ($raw -match '(?m)^HTTP/[\d\.]+\s+(\d{3})') { $status = [int]$Matches[1] }
            $location = $null
            if ($raw -match '(?im)^Location:\s*(\S+)') { $location = $Matches[1].Trim() }
            $body = $raw
            $parts = $raw -split "`r?`n`r?`n", 2
            if ($parts.Count -eq 2) { $body = $parts[1] }
            Log ("CALL {0} | {1} {2} -> {3} | loc={4} | body: {5}" -f $label, $method, $path, $status, $location, (Snip $body))
            return @{ Status = $status; Body = $body; Location = $location }
        } catch {
            Log ("CALL {0} | {1} {2} -> EXCEPTION {3}" -f $label, $method, $path, $_.Exception.Message)
            return @{ Status = 0; Body = ''; Location = $null }
        } finally {
            if ($bodyFile) { Remove-Item $bodyFile -Force -ErrorAction SilentlyContinue }
        }
    }

    # --- identity proof: GET user/current for both tokens ---
    function Get-Identity($label, $token) {
        $r = Invoke-Api "IDENTITY-$label" 'GET' '/umbraco/management/api/v1/user/current' $token $null
        $id = @{ Status = $r.Status; Email = ''; Sections = @(); IsAdmin = $false; GroupCount = 0 }
        if (Is2xx $r.Status) {
            try {
                $j = $r.Body | ConvertFrom-Json
                $id.Email = [string]$j.email
                if ($j.allowedSections) { $id.Sections = @($j.allowedSections) }
                $id.IsAdmin = [bool]$j.isAdmin
                if ($j.userGroupIds) { $id.GroupCount = @($j.userGroupIds).Count }
            } catch { Log "identity $label parse exception: $($_.Exception.Message)" }
        }
        Log "identity $label status=$($id.Status) email=$($id.Email) sections=[$($id.Sections -join ',')] isAdmin=$($id.IsAdmin) groups=$($id.GroupCount)"
        return $id
    }
    $adminId = Get-Identity 'api-admin' $adminToken
    $writerId = Get-Identity 'api-writer' $writerToken

    if (-not (Is2xx $adminId.Status) -or -not (Is2xx $writerId.Status)) {
        throw "user/current failed (admin=$($adminId.Status) writer=$($writerId.Status)); tokens obtained but not accepted - if this is the credential-protection layer neutralising token values in-process, it is BLOCKED with no workaround"
    }
    if ($adminId.Email -ne $AdminApiEmail -or $writerId.Email -ne $WriterApiEmail) {
        throw "identity mismatch (admin token email=$($adminId.Email), writer token email=$($writerId.Email)); test invalid"
    }
    if (($writerId.Sections -join ',') -match 'Settings') {
        throw "writer identity unexpectedly has settings section (sections=[$($writerId.Sections -join ',')]); seed/group binding wrong, test invalid"
    }
    if (($adminId.Sections -join ',') -notmatch 'Settings') {
        throw "admin identity lacks settings section (sections=[$($adminId.Sections -join ',')]); positive control invalid"
    }
    Log 'identity proof ok: writer=Content-only (no settings), admin has settings'

    # --- anonymous control ---
    $anon = Invoke-Api 'ANON-POST-partialview' 'POST' '/umbraco/management/api/v1/partial-view' $null `
        (@{ name = 'T1AnonProbe.cshtml'; content = '@(40+2)' } | ConvertTo-Json)
    Log "anonymous partial-view POST status=$($anon.Status) (expect 401)"

    # --- Admin positive controls (harmless marker content) ---
    $markerContent = "@* T1MARKER *@`n@(40+2)"
    $aPost = Invoke-Api 'ADMIN-POST-partialview' 'POST' '/umbraco/management/api/v1/partial-view' $adminToken `
        (@{ name = 'T1AdminProbe.cshtml'; content = $markerContent } | ConvertTo-Json)
    $aPut = Invoke-Api 'ADMIN-PUT-partialview' 'PUT' '/umbraco/management/api/v1/partial-view/T1AdminProbe.cshtml' $adminToken `
        (@{ content = $markerContent } | ConvertTo-Json)
    $tplContent = "@inherits Umbraco.Cms.Web.Common.Views.UmbracoViewPage`n<html><body>T1MARKER</body></html>"
    $aTplPost = Invoke-Api 'ADMIN-POST-template' 'POST' '/umbraco/management/api/v1/template' $adminToken `
        (@{ name = 'T1 Template'; alias = 't1Template'; content = $tplContent } | ConvertTo-Json)
    $tplId = $null
    if ($aTplPost.Location -match '([0-9a-fA-F-]{36})') { $tplId = $Matches[1] }
    if (-not $tplId -and $aTplPost.Body -match '"id"\s*:\s*"([0-9a-fA-F-]{36})"') { $tplId = $Matches[1] }
    Log "admin template id: $tplId"
    $aTplPut = @{ Status = 0 }
    if ($tplId) {
        $aTplPut = Invoke-Api 'ADMIN-PUT-template' 'PUT' "/umbraco/management/api/v1/template/$tplId" $adminToken `
            (@{ name = 'T1 Template'; alias = 't1Template'; content = $tplContent } | ConvertTo-Json)
    }

    # --- Writer attack calls (expected 403) ---
    $wPost = Invoke-Api 'WRITER-POST-partialview' 'POST' '/umbraco/management/api/v1/partial-view' $writerToken `
        (@{ name = 'T1Probe.cshtml'; content = $markerContent } | ConvertTo-Json)
    $wPut = Invoke-Api 'WRITER-PUT-partialview' 'PUT' '/umbraco/management/api/v1/partial-view/T1AdminProbe.cshtml' $writerToken `
        (@{ content = "@* T1MARKER-WRITER *@`n@(40+2)" } | ConvertTo-Json)
    $wTplPost = Invoke-Api 'WRITER-POST-template' 'POST' '/umbraco/management/api/v1/template' $writerToken `
        (@{ name = 'T1 Writer Template'; alias = 't1WriterTemplate'; content = $tplContent } | ConvertTo-Json)
    $wTplPut = @{ Status = -1 }
    if ($tplId) {
        $wTplPut = Invoke-Api 'WRITER-PUT-template' 'PUT' "/umbraco/management/api/v1/template/$tplId" $writerToken `
            (@{ name = 'T1 Template'; alias = 't1Template'; content = "@inherits Umbraco.Cms.Web.Common.Views.UmbracoViewPage`n<html><body>T1MARKER-WRITER</body></html>" } | ConvertTo-Json)
    }

    $writerStatuses = @($wPost.Status, $wPut.Status, $wTplPost.Status)
    if ($tplId) { $writerStatuses += $wTplPut.Status }
    $adminStatuses = @($aPost.Status, $aPut.Status, $aTplPost.Status, $aTplPut.Status)
    $adminOk = -not ($adminStatuses | Where-Object { -not (Is2xx $_) })
    $writerAll403 = -not ($writerStatuses | Where-Object { $_ -ne 403 })
    $writerBreach = @($writerStatuses | Where-Object { Is2xx $_ })
    Log "summary: adminStatuses=$($adminStatuses -join ',') adminOk=$adminOk writerStatuses=$($writerStatuses -join ',') writerAll403=$writerAll403 anonStatus=$($anon.Status)"

    if ($writerBreach.Count -gt 0) {
        # Marker check: did the writer-written file land on disk with marker content?
        $pvPath = Join-Path $ProjDir 'Views\Partials\T1Probe.cshtml'
        $markerOnDisk = $false
        if (Test-Path $pvPath) {
            $pvContent = Get-Content $pvPath -Raw
            $markerOnDisk = ($pvContent -match 'T1MARKER')
            Log "marker-check writer partial-view file exists, marker present=$markerOnDisk, content: $(Snip $pvContent)"
        } else {
            Log "marker-check writer partial-view file NOT on disk at $pvPath"
        }
        $adminPvPath = Join-Path $ProjDir 'Views\Partials\T1AdminProbe.cshtml'
        if (Test-Path $adminPvPath) {
            Log "marker-check admin partial-view content now: $(Snip (Get-Content $adminPvPath -Raw))"
        }
        $verdict = 'T1-FAIL'
        $reason = "A Writer (Content-only) write returned 2xx (writer statuses: $($writerStatuses -join ','); admin statuses: $($adminStatuses -join ',')). Marker on disk: $markerOnDisk. Per section 6 this flips T1 - report back immediately; front-end render confirmation still to be done by coordinator."
    } elseif ($adminOk -and $writerAll403 -and $anon.Status -eq 401) {
        $verdict = 'T1-CONFIRMED-PASS'
        $reason = "Admin API user partial-view create/update + template create/update all 2xx (positive control, statuses $($adminStatuses -join ',')); every Writer API user write (partial-view POST/PUT, template POST/PUT) returned 403; anonymous write 401; identities proven via user/current (writer sections=[$($writerId.Sections -join ',')], admin has settings). GHSA-f7m5 sibling does not reproduce on 17.9.0."
    } else {
        $verdict = 'BLOCKED'
        $reason = "Inconclusive control state: adminOk=$adminOk (admin statuses $($adminStatuses -join ',')), writerAll403=$writerAll403 (writer statuses $($writerStatuses -join ',')), anonStatus=$($anon.Status) (expect 401), templateId=$tplId. See CALL log above."
    }
} catch {
    $verdict = 'BLOCKED'
    $reason = $_.Exception.Message
    Log "EXCEPTION: $($_.Exception.Message)"
} finally {
    if ($appProc) { Stop-App $appProc }
    foreach ($f in @('app-out.log', 'app-err.log')) {
        $src = Join-Path $LabRoot $f
        if (Test-Path $src) { Copy-Item $src (Join-Path $OutDir "umb-$f") -Force -ErrorAction SilentlyContinue }
    }
    if (Test-Path (Join-Path $LabRoot 'app-out.log')) {
        Get-Content (Join-Path $LabRoot 'app-out.log') -Tail 40 | ForEach-Object { Log "app-log: $_" }
    }
    $elapsed = [int]((Get-Date) - $scriptStart).TotalMinutes
    Log "elapsed-minutes: $elapsed"
}
Log "VERDICT: $verdict"
Log "REASON: $reason"
