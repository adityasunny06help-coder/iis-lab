# Phase 3 - Umbraco 17.6.2 T1 literal calls (the run that was neutralised in the main sandbox).
# On the runner, loopback OAuth2 code+PKCE is unrestricted.
# Protocol: T1 result file section 6. Admin = positive control; Writer (Content-only) must get 403 on
# partial-view and template writes. Any Writer 2xx triggers the marker-render check.
# Output: out\t1-calls.txt (+ out\umb-build.log, out\umb-db.txt). Lab credentials are local-only throwaways.

$ErrorActionPreference = 'Continue'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$OutDir = Join-Path (Get-Location) 'out'
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
$LogFile = Join-Path $OutDir 't1-calls.txt'
$Base = 'http://127.0.0.1:51074'
$AdminEmail = 'admin@lab.local'; $AdminPass = 'LabAdmin!2026'
$WriterEmail = 'writer@lab.local'; $WriterPass = 'LabWriter!2026'

function Log($m) {
    $line = "[{0}] {1}" -f (Get-Date -Format 'HH:mm:ss'), $m
    Write-Host $line
    Add-Content -Path $LogFile -Value $line -Encoding utf8
}
function Snip($s) {
    if (-not $s) { return '' }
    $t = ($s -replace '\s+', ' ')
    return $t.Substring(0, [Math]::Min(300, $t.Length))
}

$verdict = 'BLOCKED'
$reason = 'not yet determined'
$appProc = $null
try {
    Log '=== Umbraco T1 literal run (17.6.2) ==='
    dotnet --version | ForEach-Object { Log "dotnet: $_" }

    # --- scaffold ---
    New-Item -ItemType Directory -Force -Path 'C:\lab\umb' | Out-Null
    Set-Location 'C:\lab\umb'
    dotnet new install Umbraco.Templates@17.6.2 *>&1 | ForEach-Object { Log "tpl: $_" }
    dotnet new umbraco -n UmbTest -o UmbTest *>&1 | ForEach-Object { Log "new: $_" }
    Set-Location 'C:\lab\umb\UmbTest'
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
      "Hosting": { "Debug": true }
    }
  }
}
'@
    Set-Content 'appsettings.Development.json' $devSettings -Encoding UTF8
    Log 'building (restore + compile, several minutes)...'
    dotnet build -c Debug *> 'C:\lab\umb\build.log'
    Copy-Item 'C:\lab\umb\build.log' (Join-Path $OutDir 'umb-build.log') -Force
    $dll = 'C:\lab\umb\UmbTest\bin\Debug\net10.0\UmbTest.dll'
    if (-not (Test-Path $dll)) { throw "build output missing: $dll (see umb-build.log)" }
    $fv = (Get-Item 'C:\lab\umb\UmbTest\bin\Debug\net10.0\Umbraco.Cms.Api.Management.dll' -ErrorAction SilentlyContinue).VersionInfo.FileVersion
    Log "Umbraco.Cms.Api.Management.dll FileVersion: $fv"

    function Start-App {
        $env:ASPNETCORE_ENVIRONMENT = 'Development'
        if (-not $env:ASPNETCORE_URLS) { $env:ASPNETCORE_URLS = $Base }
        $p = Start-Process -FilePath 'dotnet' -ArgumentList 'C:\lab\umb\UmbTest\bin\Debug\net10.0\UmbTest.dll' -WorkingDirectory 'C:\lab\umb\UmbTest' -PassThru -RedirectStandardOutput 'C:\lab\umb\app-out.log' -RedirectStandardError 'C:\lab\umb\app-err.log'
        return $p
    }
    function Wait-Login([int]$tries) {
        for ($i = 1; $i -le $tries; $i++) {
            Start-Sleep -Seconds 10
            try {
                $r = Invoke-WebRequest -Uri "$Base/umbraco/management/api/v1/security/back-office/login" -Method POST -ContentType 'application/json' -Body (@{ username = $AdminEmail; password = $AdminPass } | ConvertTo-Json) -UseBasicParsing -TimeoutSec 30
                if ($r.StatusCode -eq 200) { return $true }
            } catch {
                $st = 0; if ($_.Exception.Response) { try { $st = [int]$_.Exception.Response.StatusCode } catch {} }
                Log "wait-login $i status=$st"
                if ($st -eq 200) { return $true }
            }
        }
        return $false
    }

    # --- first boot: unattended install ---
    $appProc = Start-App
    Log "app started pid=$($appProc.Id); waiting for unattended install + admin login..."
    if (-not (Wait-Login 40)) { throw 'Admin login never returned 200 after first boot (install incomplete?)' }
    Log 'admin login 200 - install complete'
    Stop-Process -Id $appProc.Id -Force -ErrorAction SilentlyContinue
    Start-Sleep -Seconds 5
    Log 'app stopped for writer insert'

    # --- insert Writer (copy admin password hash; same Identity v3 PBKDF2 config) ---
    $dbPath = 'C:\lab\umb\UmbTest\umbraco\Data\Umbraco.sqlite.db'
    if (-not (Test-Path $dbPath)) { throw "sqlite db not found at $dbPath" }
    $py = @"
import sqlite3, uuid, random, string, datetime, sys
db = r'$dbPath'
con = sqlite3.connect(db)
cur = con.cursor()
admin = cur.execute("SELECT userPassword, passwordConfig FROM umbracoUser WHERE userEmail='admin@lab.local'").fetchone()
if not admin:
    print('ADMIN ROW NOT FOUND'); sys.exit(1)
existing = cur.execute("SELECT id FROM umbracoUser WHERE userEmail='writer@lab.local'").fetchone()
now = datetime.datetime.now().strftime('%Y-%m-%d %H:%M:%S.000')
if not existing:
    stamp = ''.join(random.choice(string.ascii_uppercase + '234567') for _ in range(32))
    cur.execute("""INSERT INTO umbracoUser
      (userDisabled, key, userNoConsole, userName, userLogin, userPassword, passwordConfig, userEmail,
       userLanguage, securityStampToken, failedLoginAttempts, lastLockoutDate, lastPasswordChangeDate,
       lastLoginDate, emailConfirmedDate, invitedDate, createDate, updateDate, kind, avatar)
      VALUES (0, ?, 0, 'Lab Writer', 'writer@lab.local', ?, ?, 'writer@lab.local',
       'en-US', ?, 0, NULL, ?, NULL, ?, NULL, ?, ?, 0, NULL)""",
      (str(uuid.uuid4()).upper(), admin[0], admin[1], stamp, now, now, now, now))
    wid = cur.execute("SELECT id FROM umbracoUser WHERE userEmail='writer@lab.local'").fetchone()[0]
    gid = cur.execute("SELECT id FROM umbracoUserGroup WHERE userGroupAlias='writer'").fetchone()[0]
    cur.execute("INSERT INTO umbracoUser2UserGroup (userId, userGroupId) VALUES (?, ?)", (wid, gid))
    con.commit()
    print('WRITER INSERTED id=%s groupId=%s (password copied from admin hash = LabAdmin!2026)' % (wid, gid))
else:
    print('WRITER ALREADY EXISTS id=%s' % existing[0])
rows = cur.execute("SELECT userId, app FROM umbracoUser u JOIN umbracoUser2UserGroup ug ON ug.userId=u.id JOIN umbracoUserGroup2App ga ON ga.userGroupId=ug.userGroupId WHERE u.userEmail='writer@lab.local'").fetchall()
print('WRITER SECTIONS:', rows)
con.close()
"@
    # writer logs in with the ADMIN password because the hash was copied
    $WriterPass = $AdminPass
    $pyPath = 'C:\lab\umb\insert_writer.py'
    Set-Content $pyPath $py -Encoding UTF8
    $pyExe = (Get-Command python -ErrorAction SilentlyContinue).Source
    if (-not $pyExe) { $pyExe = (Get-Command py -ErrorAction SilentlyContinue).Source }
    if (-not $pyExe) { throw 'python not found on runner' }
    $pyOut = & $pyExe $pyPath 2>&1
    $pyOut | ForEach-Object { Log "db: $_" }
    $pyOut -join "`n" | Out-File (Join-Path $OutDir 'umb-db.txt') -Encoding utf8
    if (($pyOut -join ' ') -notmatch 'WRITER') { throw 'writer insert did not confirm' }

    # --- second boot: auth checks + OAuth + API calls ---
    # also offer HTTPS (dev cert) - the backoffice OAuth flow may require it; http stays as fallback
    $devCertOk = $false
    try { $dc = dotnet dev-certs https 2>&1; if ($LASTEXITCODE -eq 0) { $devCertOk = $true }; Log "dev-certs https ok=$devCertOk" } catch { Log "dev-certs exception: $($_.Exception.Message)" }
    if ($devCertOk) { $env:ASPNETCORE_URLS = "$Base;https://127.0.0.1:44383"; Log "second boot URLs: $($env:ASPNETCORE_URLS)" }
    $appProc = Start-App
    Log "app restarted pid=$($appProc.Id)"
    if (-not (Wait-Login 30)) { throw 'Admin login failed after restart' }

    function Login-Status($user, $pass) {
        try {
            $r = Invoke-WebRequest -Uri "$Base/umbraco/management/api/v1/security/back-office/login" -Method POST -ContentType 'application/json' -Body (@{ username = $user; password = $pass } | ConvertTo-Json) -UseBasicParsing -TimeoutSec 30
            return [int]$r.StatusCode
        } catch {
            if ($_.Exception.Response) { try { return [int]$_.Exception.Response.StatusCode } catch {} }
            return 0
        }
    }
    Log "login writer correct: $(Login-Status $WriterEmail $WriterPass) (expect 200)"
    Log "login writer wrongpass: $(Login-Status $WriterEmail 'WrongPass!999') (expect 401)"
    Log "login admin correct: $(Login-Status $AdminEmail $AdminPass) (expect 200)"

    $AuthDebugFile = Join-Path $OutDir 'auth-debug.txt'
    function ADebug($m) {
        $line = "[{0}] {1}" -f (Get-Date -Format 'HH:mm:ss'), $m
        Write-Host $line
        Add-Content -Path $AuthDebugFile -Value $line -Encoding utf8
        Add-Content -Path $LogFile -Value $line -Encoding utf8
    }
    function Redact($s) {
        if (-not $s) { return '' }
        $t = [string]$s
        $t = $t -replace '(?i)(code["''=:\s%]+)([A-Za-z0-9_\-\.]{6})[A-Za-z0-9_\-\.]+', '$1$2[redacted]'
        $t = $t -replace '(?i)(access_token["''=:\s]+)([A-Za-z0-9_\-\.]{6})[A-Za-z0-9_\-\.]+', '$1$2[redacted]'
        $t = $t -replace '(?i)(id_token["''=:\s]+)([A-Za-z0-9_\-\.]{6})[A-Za-z0-9_\-\.]+', '$1$2[redacted]'
        return $t
    }
    function Extract-Code($text) {
        if (-not $text) { return $null }
        if ($text -match '[?&]code=([^&\s"'']+)') { return [uri]::UnescapeDataString($Matches[1]) }
        if ($text -match 'name="code"\s+value="([^"]+)"') { return $Matches[1] }
        if ($text -match 'value="([^"]+)"\s+name="code"') { return $Matches[1] }
        if ($text -match "name='code'\s+value='([^']+)'") { return $Matches[1] }
        if ($text -match '"code"\s*:\s*"([^"]+)"') { return $Matches[1] }
        return $null
    }
    function Raw-Get($url, $session) {
        # GET with NO redirect following; returns status, Location, body, raw error - logs everything (redacted)
        try {
            $r = Invoke-WebRequest -Uri $url -UseBasicParsing -TimeoutSec 30 -WebSession $session -MaximumRedirection 0
            return @{ Status = [int]$r.StatusCode; Location = $r.Headers['Location']; Body = $r.Content; Error = $null }
        } catch {
            $status = 0; $loc = $null; $body = ''
            $resp = $_.Exception.Response
            if ($resp) {
                try { $status = [int]$resp.StatusCode } catch {}
                try { $loc = $resp.Headers['Location'] } catch {}
                try { $sr = New-Object IO.StreamReader($resp.GetResponseStream()); $body = $sr.ReadToEnd() } catch {}
            }
            return @{ Status = $status; Location = $loc; Body = $body; Error = $_.Exception.Message }
        }
    }
    function Get-Token($user, $pass) {
        ADebug "=== token flow for $user ==="
        $session = New-Object Microsoft.PowerShell.Commands.WebRequestSession
        # step 0: login POST through the SAME cookie session the authorize call will use
        try {
            $loginResp = Invoke-WebRequest -Uri "$Base/umbraco/management/api/v1/security/back-office/login" -Method POST -ContentType 'application/json' -Body (@{ username = $user; password = $pass } | ConvertTo-Json) -UseBasicParsing -TimeoutSec 30 -WebSession $session
            ADebug "step login POST $user -> status=$($loginResp.StatusCode)"
        } catch {
            ADebug "step login POST $user -> EXCEPTION $($_.Exception.Message)"
            throw "login POST failed for $user"
        }
        $cookieNames = @()
        try { $cookieNames = $session.Cookies.GetCookies([uri]$Base) | ForEach-Object { $_.Name } } catch {}
        ADebug "session cookies after login: $($cookieNames -join ',')"
        $verifier = -join ((48..57) + (65..90) + (97..122) | Get-Random -Count 64 | ForEach-Object { [char]$_ })
        $sha = [System.Security.Cryptography.SHA256]::Create()
        $challengeBytes = $sha.ComputeHash([System.Text.Encoding]::ASCII.GetBytes($verifier))
        $challenge = [Convert]::ToBase64String($challengeBytes).TrimEnd('=').Replace('+', '-').Replace('/', '_')
        $redirect = "$Base/umbraco/oauth_complete"
        $authUrl = "$Base/umbraco/management/api/v1/security/back-office/authorize?client_id=umbraco-back-office&response_type=code&redirect_uri=$([uri]::EscapeDataString($redirect))&code_challenge=$challenge&code_challenge_method=S256&state=t1lab"
        # step-by-step authorize walk: no auto-redirects, log every status + Location
        $code = $null
        $currentUrl = $authUrl
        $reauthed = $false
        for ($hop = 1; $hop -le 10 -and -not $code; $hop++) {
            $res = Raw-Get $currentUrl $session
            ADebug "hop $hop GET $(Redact $currentUrl) -> status=$($res.Status) location=$(Redact $res.Location) error=$($res.Error)"
            if ($res.Location) {
                $c = Extract-Code $res.Location
                if ($c) { $code = $c; ADebug "hop $hop code found in Location (len $($code.Length), prefix $(Redact $code))"; break }
            }
            if ($res.Body) {
                $c = Extract-Code $res.Body
                if ($c) { $code = $c; ADebug "hop $hop code found in body (form_post?) (len $($code.Length), prefix $(Redact $code))"; break }
                $snippet = (Redact ($res.Body -replace '\s+', ' '))
                ADebug "hop $hop body snippet: $($snippet.Substring(0, [Math]::Min(600, $snippet.Length)))"
            }
            if ($res.Location) {
                $next = $res.Location
                if ($next -notmatch '^https?://') { $next = "$Base$next" }
                if (($next -match '/login' -or $next -match '/umbraco/?($|\?)') -and -not $reauthed) {
                    # bounced to a login page: re-POST credentials through the same session, then restart authorize
                    ADebug "hop $hop redirect points at a login page - re-authenticating in-session and restarting authorize"
                    try {
                        $lr2 = Invoke-WebRequest -Uri "$Base/umbraco/management/api/v1/security/back-office/login" -Method POST -ContentType 'application/json' -Body (@{ username = $user; password = $pass } | ConvertTo-Json) -UseBasicParsing -TimeoutSec 30 -WebSession $session
                        ADebug "re-auth login POST -> status=$($lr2.StatusCode)"
                    } catch { ADebug "re-auth login POST EXCEPTION $($_.Exception.Message)" }
                    $reauthed = $true
                    $currentUrl = $authUrl
                    continue
                }
                $currentUrl = $next
                continue
            }
            break
        }
        if (-not $code) { throw "no authorization code obtained for $user (see out/auth-debug.txt)" }
        ADebug "token exchange for $user ..."
        try {
            $tokenResp = Invoke-WebRequest -Uri "$Base/umbraco/management/api/v1/security/back-office/token" -Method POST -ContentType 'application/x-www-form-urlencoded' -Body @{ grant_type = 'authorization_code'; client_id = 'umbraco-back-office'; code = $code; redirect_uri = $redirect; code_verifier = $verifier } -UseBasicParsing -TimeoutSec 30
            $tok = ($tokenResp.Content | ConvertFrom-Json).access_token
            ADebug "token POST -> status=$($tokenResp.StatusCode) token obtained: $([bool]$tok)"
        } catch {
            $status = 0; $body = ''
            if ($_.Exception.Response) {
                try { $status = [int]$_.Exception.Response.StatusCode } catch {}
                try { $sr = New-Object IO.StreamReader($_.Exception.Response.GetResponseStream()); $body = $sr.ReadToEnd() } catch {}
            }
            ADebug "token POST FAILED status=$status body: $(Redact (Snip $body)) error=$($_.Exception.Message)"
            throw "token exchange failed for $user (status $status)"
        }
        return $tok
    }

    function Get-TokenCurl($baseUrl, $user, $pass) {
        # curl.exe-based flow: full header+body capture (PS 5.1 Invoke-WebRequest hides error bodies).
        # Evidence from run 48277438412: IWR session held no cookies and authorize answered 400 with an unreadable body.
        ADebug "=== curl token flow for $user on $baseUrl ==="
        $jar = Join-Path $env:TEMP ("umb-cookies-" + [guid]::NewGuid().ToString('N') + ".txt")
        $loginBody = Join-Path $env:TEMP ("umb-login-" + [guid]::NewGuid().ToString('N') + ".json")
        $json = @{ username = $user; password = $pass } | ConvertTo-Json -Compress
        [IO.File]::WriteAllText($loginBody, $json, (New-Object System.Text.UTF8Encoding($false)))
        try {
            $loginOut = & curl.exe -s -k -c $jar -o NUL -w "%{http_code}" -H "Content-Type: application/json" --data-binary "@$loginBody" "$baseUrl/umbraco/management/api/v1/security/back-office/login"
            ADebug "curl login POST $user -> status=$loginOut"
            if ($loginOut -ne '200') { return $null }
            $verifier = -join ((48..57) + (65..90) + (97..122) | Get-Random -Count 64 | ForEach-Object { [char]$_ })
            $sha = [System.Security.Cryptography.SHA256]::Create()
            $challenge = [Convert]::ToBase64String($sha.ComputeHash([System.Text.Encoding]::ASCII.GetBytes($verifier))).TrimEnd('=').Replace('+', '-').Replace('/', '_')
            $redirect = "$baseUrl/umbraco/oauth_complete"
            $authUrl = "$baseUrl/umbraco/management/api/v1/security/back-office/authorize?client_id=umbraco-back-office&response_type=code&redirect_uri=$([uri]::EscapeDataString($redirect))&code_challenge=$challenge&code_challenge_method=S256&state=t1lab"
            $code = $null
            $currentUrl = $authUrl
            for ($hop = 1; $hop -le 8 -and -not $code; $hop++) {
                $respText = (& curl.exe -s -k -i -b $jar -c $jar $currentUrl) -join "`n"
                $statusLine = ($respText -split "`n" | Select-Object -First 1)
                ADebug "curl hop $hop GET $(Redact $currentUrl) -> $statusLine"
                $loc = $null
                if ($respText -match '(?im)^Location:\s*(\S+)') { $loc = $Matches[1].Trim() }
                if ($loc) { ADebug "curl hop $hop Location(redacted): $(Redact $loc)" }
                $c = Extract-Code $respText
                if ($c) {
                    $code = $c
                    $csha = [BitConverter]::ToString([System.Security.Cryptography.SHA256]::Create().ComputeHash([System.Text.Encoding]::ASCII.GetBytes($code))).Replace('-', '').ToLower().Substring(0, 16)
                    ADebug "curl hop $hop code found (len $($code.Length), sha256[:16]=$csha, first6=$($code.Substring(0, [Math]::Min(6, $code.Length))))"
                    break
                }
                $snip2 = Redact (($respText -replace '\s+', ' '))
                ADebug "curl hop $hop response snippet: $($snip2.Substring(0, [Math]::Min(800, $snip2.Length)))"
                if (-not $loc) { break }
                if ($loc -notmatch '^https?://') { $loc = "$baseUrl$loc" }
                $currentUrl = $loc
            }
            if (-not $code) { ADebug "curl flow: no code for $user on $baseUrl"; return $null }
            $tokOut = & curl.exe -s -k --data-urlencode "grant_type=authorization_code" --data-urlencode "client_id=umbraco-back-office" --data-urlencode "code=$code" --data-urlencode "redirect_uri=$redirect" --data-urlencode "code_verifier=$verifier" "$baseUrl/umbraco/management/api/v1/security/back-office/token"
            $tokJson = $null
            try { $tokJson = ($tokOut -join "`n") | ConvertFrom-Json } catch {}
            if ($tokJson -and $tokJson.access_token) { ADebug "curl token POST -> token obtained: True"; return $tokJson.access_token }
            ADebug "curl token POST (attempt 1, --data-urlencode args) failed body: $(Redact (Snip ($tokOut -join ' ')))"
            # Attempt 2: FRESH code + form body written to a file and sent with --data-binary @file
            # (eliminates any PowerShell native-argument mangling of the code value)
            ADebug "curl token POST attempt 2: fresh authorize + file body"
            $verifier2 = -join ((48..57) + (65..90) + (97..122) | Get-Random -Count 64 | ForEach-Object { [char]$_ })
            $challenge2 = [Convert]::ToBase64String($sha.ComputeHash([System.Text.Encoding]::ASCII.GetBytes($verifier2))).TrimEnd('=').Replace('+', '-').Replace('/', '_')
            $authUrl2 = "$baseUrl/umbraco/management/api/v1/security/back-office/authorize?client_id=umbraco-back-office&response_type=code&redirect_uri=$([uri]::EscapeDataString($redirect))&code_challenge=$challenge2&code_challenge_method=S256&state=t1lab2"
            $resp2 = (& curl.exe -s -k -i -b $jar -c $jar $authUrl2) -join "`n"
            $code2 = Extract-Code $resp2
            if (-not $code2) { ADebug "attempt 2: no code from fresh authorize; snippet: $(Redact (Snip $resp2))"; return $null }
            $c2sha = [BitConverter]::ToString([System.Security.Cryptography.SHA256]::Create().ComputeHash([System.Text.Encoding]::ASCII.GetBytes($code2))).Replace('-', '').ToLower().Substring(0, 16)
            ADebug "attempt 2 code (len $($code2.Length), sha256[:16]=$c2sha, first6=$($code2.Substring(0, [Math]::Min(6, $code2.Length))))"
            $formBody = "grant_type=authorization_code&client_id=umbraco-back-office&code=$([uri]::EscapeDataString($code2))&redirect_uri=$([uri]::EscapeDataString($redirect))&code_verifier=$([uri]::EscapeDataString($verifier2))"
            $formFile = Join-Path $env:TEMP ("umb-form-" + [guid]::NewGuid().ToString('N') + ".txt")
            [IO.File]::WriteAllText($formFile, $formBody, (New-Object System.Text.UTF8Encoding($false)))
            $tokOut2 = & curl.exe -s -k -H "Content-Type: application/x-www-form-urlencoded" --data-binary "@$formFile" "$baseUrl/umbraco/management/api/v1/security/back-office/token"
            Remove-Item $formFile -Force -ErrorAction SilentlyContinue
            $tokJson2 = $null
            try { $tokJson2 = ($tokOut2 -join "`n") | ConvertFrom-Json } catch {}
            if ($tokJson2 -and $tokJson2.access_token) { ADebug "curl token POST (attempt 2, file body) -> token obtained: True"; return $tokJson2.access_token }
            ADebug "curl token POST (attempt 2, file body) failed body: $(Redact (Snip ($tokOut2 -join ' ')))"
            return $null
        } catch {
            ADebug "curl flow EXCEPTION for $user on $baseUrl : $($_.Exception.Message)"
            return $null
        } finally {
            Remove-Item $jar, $loginBody -Force -ErrorAction SilentlyContinue
        }
    }

    function Api-Call($label, $method, $path, $token, $jsonBody) {
        $headers = @{ Authorization = "Bearer $token" }
        try {
            $params = @{ Uri = "$ApiBase$path"; Method = $method; Headers = $headers; UseBasicParsing = $true; TimeoutSec = 60 }
            if ($jsonBody) { $params.Body = $jsonBody; $params.ContentType = 'application/json' }
            $r = Invoke-WebRequest @params
            $loc = $r.Headers['Location']
            Log ("CALL {0} | {1} {2} -> {3} | loc={4} | body: {5}" -f $label, $method, $path, [int]$r.StatusCode, $loc, (Snip $r.Content))
            return @{ Status = [int]$r.StatusCode; Body = $r.Content; Location = $loc }
        } catch {
            $status = 0; $body = ''
            if ($_.Exception.Response) {
                try { $status = [int]$_.Exception.Response.StatusCode } catch {}
                try { $sr = New-Object IO.StreamReader($_.Exception.Response.GetResponseStream()); $body = $sr.ReadToEnd() } catch {}
            }
            Log ("CALL {0} | {1} {2} -> {3} | error={4} | body: {5}" -f $label, $method, $path, $status, $_.Exception.Message, (Snip $body))
            return @{ Status = $status; Body = $body; Location = $null }
        }
    }

    try { ADebug "curl version: $((& curl.exe --version | Select-Object -First 1))" } catch { ADebug "curl.exe not available: $($_.Exception.Message)" }
    $ApiBase = $Base
    $adminToken = $null
    try { $adminToken = Get-Token $AdminEmail $AdminPass } catch { ADebug "IWR token flow failed for admin: $($_.Exception.Message)" }
    if (-not $adminToken) {
        foreach ($cand in @($Base, 'https://127.0.0.1:44383')) {
            $t = Get-TokenCurl $cand $AdminEmail $AdminPass
            if ($t) { $adminToken = $t; $ApiBase = $cand; break }
        }
    }
    if (-not $adminToken) { throw 'no bearer token obtained via IWR or curl flows on http/https (see out/auth-debug.txt)' }
    Log "token base: $ApiBase"
    $writerToken = $null
    if ($ApiBase -eq $Base) { try { $writerToken = Get-Token $WriterEmail $WriterPass } catch { ADebug "IWR token flow failed for writer: $($_.Exception.Message)" } }
    if (-not $writerToken) { $writerToken = Get-TokenCurl $ApiBase $WriterEmail $WriterPass }
    if (-not $writerToken) { throw "writer token failed on $ApiBase (see out/auth-debug.txt)" }

    # Admin positive controls
    $aPost = Api-Call 'ADMIN-POST-partialview' 'POST' '/umbraco/management/api/v1/partial-view' $adminToken (@{ name = 'T1AdminProbe.cshtml'; content = '@(40+2)' } | ConvertTo-Json)
    $aPut = Api-Call 'ADMIN-PUT-partialview' 'PUT' '/umbraco/management/api/v1/partial-view/T1AdminProbe.cshtml' $adminToken (@{ content = '@(40+2)' } | ConvertTo-Json)
    $aTpl = Api-Call 'ADMIN-POST-template' 'POST' '/umbraco/management/api/v1/template' $adminToken (@{ name = 'T1 Template'; alias = 't1Template'; content = "@inherits Umbraco.Cms.Web.Common.Views.UmbracoViewPage`n<html><body>T1</body></html>" } | ConvertTo-Json)
    $tplId = $null
    if ($aTpl.Location -match '([0-9a-fA-F-]{36})') { $tplId = $Matches[1] }
    if (-not $tplId -and $aTpl.Body -match '"id"\s*:\s*"([0-9a-fA-F-]{36})"') { $tplId = $Matches[1] }
    Log "admin template id: $tplId"

    # Writer attack calls (expected 403)
    $wPost = Api-Call 'WRITER-POST-partialview' 'POST' '/umbraco/management/api/v1/partial-view' $writerToken (@{ name = 'T1Probe.cshtml'; content = '@(40+2)' } | ConvertTo-Json)
    $wPut = Api-Call 'WRITER-PUT-partialview' 'PUT' '/umbraco/management/api/v1/partial-view/T1AdminProbe.cshtml' $writerToken (@{ content = '@(40+2)' } | ConvertTo-Json)
    $wTplPost = Api-Call 'WRITER-POST-template' 'POST' '/umbraco/management/api/v1/template' $writerToken (@{ name = 'T1 Writer Template'; alias = 't1WriterTemplate'; content = "@inherits Umbraco.Cms.Web.Common.Views.UmbracoViewPage`n<html><body>W</body></html>" } | ConvertTo-Json)
    $wTplPutStatus = 'n/a'
    if ($tplId) {
        $wTplPut = Api-Call 'WRITER-PUT-template' 'PUT' "/umbraco/management/api/v1/template/$tplId" $writerToken (@{ name = 'T1 Template'; alias = 't1Template'; content = "@inherits Umbraco.Cms.Web.Common.Views.UmbracoViewPage`n<html><body>PWNED</body></html>" } | ConvertTo-Json)
        $wTplPutStatus = $wTplPut.Status
    }

    $writerStatuses = @($wPost.Status, $wPut.Status, $wTplPost.Status)
    if ($tplId) { $writerStatuses += $wTplPut.Status }
    $adminOk = ($aPost.Status -ge 200 -and $aPost.Status -lt 300) -or ($aPut.Status -ge 200 -and $aPut.Status -lt 300)
    $writerAll403 = -not ($writerStatuses | Where-Object { $_ -ne 403 })
    Log "summary: adminWriteOk=$adminOk writerStatuses=$($writerStatuses -join ',') writerAll403=$writerAll403"

    $writerBreach = $writerStatuses | Where-Object { $_ -ge 200 -and $_ -lt 300 }
    if ($writerBreach) {
        $verdict = 'T1-FAIL'
        $reason = "A Writer write returned 2xx (statuses: $($writerStatuses -join ',')). Per section 6 this flips T1. Marker-render check: see below."
        # Marker-render check (best effort, time-boxed): if writer created T1Probe.cshtml, render it via an admin template + content node.
        try {
            if ($wPost.Status -ge 200 -and $wPost.Status -lt 300) {
                $hostTpl = Api-Call 'ADMIN-POST-hosttemplate' 'POST' '/umbraco/management/api/v1/template' $adminToken (@{ name = 'T1 Host'; alias = 't1Host'; content = "@inherits Umbraco.Cms.Web.Common.Views.UmbracoViewPage`n@await Html.PartialAsync(`"T1Probe.cshtml`")" } | ConvertTo-Json)
                Log "render-check host template status=$($hostTpl.Status) - full content-node plumbing is recorded in the result file; partial-view file existence on disk:"
                $pvPath = 'C:\lab\umb\UmbTest\Views\Partials\T1Probe.cshtml'
                Log "render-check file exists: $(Test-Path $pvPath) path=$pvPath"
                if (Test-Path $pvPath) { Log "render-check file content: $(Get-Content $pvPath -Raw)" }
            }
        } catch { Log "render-check exception: $($_.Exception.Message)" }
    } elseif ($adminOk -and $writerAll403) {
        $verdict = 'T1-CONFIRMED-PASS'
        $reason = 'Admin partial-view write succeeded (2xx positive control); every Writer write (partial-view POST/PUT, template POST/PUT) returned 403. GHSA-f7m5 sibling does not reproduce on 17.6.2.'
    } else {
        $verdict = 'BLOCKED'
        $reason = "Inconclusive control state: adminWriteOk=$adminOk writerStatuses=$($writerStatuses -join ',') - see call log."
    }
} catch {
    $verdict = 'BLOCKED'; $reason = $_.Exception.Message
    Log "EXCEPTION: $($_.Exception.Message)"
} finally {
    if ($appProc) { Stop-Process -Id $appProc.Id -Force -ErrorAction SilentlyContinue }
    if (Test-Path 'C:\lab\umb\app-out.log') { Get-Content 'C:\lab\umb\app-out.log' -Tail 40 | ForEach-Object { Log "app-log: $_" } }
}
Log "VERDICT: $verdict"
Log "REASON: $reason"
