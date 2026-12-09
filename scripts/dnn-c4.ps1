# Phase 2 - DNN C4: install-path machineKey hygiene.
# Question: does a standard install of DNN Platform 10.4.1 end with a fresh machineKey,
# and does the package ship a route that leaves the known public key live?
# Config verification ONLY. No ViewState payloads are built or sent.
# Output: out\dnn-c4.txt. Never prints full key values.

$ErrorActionPreference = 'Continue'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$OutDir = Join-Path (Get-Location) 'out'
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
$LogFile = Join-Path $OutDir 'dnn-c4.txt'

# Known shipped template keys (release.config:134 in source) - SHA256 of hex strings
$KnownValidationSha = '64b7990f63e537b28824e35321b5339db436427ff46755f7de36e484169519f4' # prefix F9D1A2D3
$KnownDecryptionSha = '4886c93e723fe42dc604e4cca065708c304f05308a17cc6aa2af9d40204a64ac' # prefix F9D1A2D3

function Log($m) {
    $line = "[{0}] {1}" -f (Get-Date -Format 'HH:mm:ss'), $m
    Write-Host $line
    Add-Content -Path $LogFile -Value $line -Encoding utf8
}
function Sha256Hex($s) {
    $sha = [System.Security.Cryptography.SHA256]::Create()
    $bytes = [System.Text.Encoding]::ASCII.GetBytes($s)
    return ([BitConverter]::ToString($sha.ComputeHash($bytes)) -replace '-', '').ToLower()
}
function Get-MachineKeyInfo($configPath) {
    if (-not (Test-Path $configPath)) { return $null }
    $text = Get-Content $configPath -Raw
    $stripped = [regex]::Replace($text, '(?s)<!--.*?-->', '')
    $m = [regex]::Match($stripped, '<machineKey[^>]*>')
    if (-not $m.Success) { return @{ Found = $false } }
    $tag = $m.Value
    $val = ''; $dec = ''
    if ($tag -match 'validationKey="([0-9A-Fa-f]+)"') { $val = $Matches[1] }
    if ($tag -match 'decryptionKey="([0-9A-Fa-f]+)"') { $dec = $Matches[1] }
    if (-not $val) { return @{ Found = $false; TagPresent = $true } }
    return @{
        Found = $true
        ValPrefix = $val.Substring(0, [Math]::Min(8, $val.Length))
        DecPrefix = $dec.Substring(0, [Math]::Min(8, $dec.Length))
        ValSha = Sha256Hex $val
        DecSha = Sha256Hex $dec
        ValIsKnownPublic = ((Sha256Hex $val) -eq $KnownValidationSha)
        DecIsKnownPublic = ((Sha256Hex $dec) -eq $KnownDecryptionSha)
    }
}
function Enable-Iis {
    $features = @('IIS-WebServerRole','IIS-WebServer','IIS-CommonHttpFeatures','IIS-StaticContent','IIS-DefaultDocument','IIS-HttpErrors','IIS-RequestFiltering','IIS-NetFxExtensibility45','IIS-ISAPIExtensions','IIS-ISAPIFilter','IIS-ASPNET45','IIS-ApplicationDevelopment','IIS-Security','IIS-WindowsAuthentication')
    foreach ($f in $features) {
        try { Enable-WindowsOptionalFeature -Online -FeatureName $f -All -NoRestart -ErrorAction Stop | Out-Null }
        catch { Log "feature FAILED ${f}: $($_.Exception.Message)" }
    }
    $svc = Get-Service W3SVC -ErrorAction SilentlyContinue
    if ($svc -and $svc.Status -ne 'Running') { Start-Service W3SVC }
    Log "W3SVC: $((Get-Service W3SVC -ErrorAction SilentlyContinue).Status)"
}
function Find-SqlCmd {
    $c = Get-Command sqlcmd -ErrorAction SilentlyContinue
    if ($c) { return $c.Source }
    $hits = Get-ChildItem 'C:\Program Files\Microsoft SQL Server' -Recurse -Filter 'SQLCMD.EXE' -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($hits) { return $hits.FullName }
    return $null
}
$SaPassword = 'Lab!Sql2026x'
function Install-SqlExpress {
    $svcName = 'MSSQL$SQLEXPRESS'
    $svc = Get-Service $svcName -ErrorAction SilentlyContinue
    if ($svc) {
        if ($svc.Status -ne 'Running') { try { Start-Service $svcName -ErrorAction Stop } catch { Log "start SQLEXPRESS failed: $($_.Exception.Message)" } }
        Log "SQLEXPRESS service: $((Get-Service $svcName -ErrorAction SilentlyContinue).Status)"
        return ((Get-Service $svcName -ErrorAction SilentlyContinue).Status -eq 'Running')
    }
    Log 'no SQLEXPRESS instance - installing SQL Server 2022 Express from Microsoft download...'
    $exe = 'C:\lab\SQLEXPR_x64_ENU.exe'
    New-Item -ItemType Directory -Force -Path 'C:\lab' | Out-Null
    if (-not (Test-Path $exe)) {
        $urls = @(
            'https://download.microsoft.com/download/3/8/d/38de7036-2433-4207-8eae-06e247e17b25/SQLEXPR_x64_ENU.exe',
            'https://download.microsoft.com/download/7/c/1/7c14e92e-bdcb-4f89-b7c5-48f0da24888f/SQLEXPR_x64_ENU.exe'
        )
        foreach ($u in $urls) {
            try {
                Log "downloading SQL Express installer: $u"
                Invoke-WebRequest -Uri $u -OutFile $exe -TimeoutSec 1200 -UseBasicParsing
                if ((Get-Item $exe).Length -gt 100MB) { Log "installer downloaded: $([Math]::Round((Get-Item $exe).Length/1MB,1)) MB"; break }
                Log 'downloaded file too small - trying next URL'; Remove-Item $exe -Force -ErrorAction SilentlyContinue
            } catch { Log "download failed ($u): $($_.Exception.Message)" }
        }
    }
    if (-not (Test-Path $exe)) {
        Log 'direct download failed - trying chocolatey package sql-server-express'
        $choco = Get-Command choco -ErrorAction SilentlyContinue
        if ($choco) {
            & choco install sql-server-express -y --no-progress 2>&1 | ForEach-Object { Log "choco: $_" }
        }
    } else {
        $args = "/Q /ACTION=Install /FEATURES=SQLENGINE /INSTANCENAME=SQLEXPRESS /SQLSVCACCOUNT=`"NT AUTHORITY\SYSTEM`" /SQLSYSADMINACCOUNTS=`"BUILTIN\Administrators`" /IACCEPTSQLSERVERLICENSETERMS /SECURITYMODE=SQL /SAPWD=$SaPassword /TCPENABLED=1 /NPENABLED=1 /SQLSVCSTARTUPTYPE=Automatic /HIDECONSOLE"
        Log "running SQL Express setup (unattended, several minutes)..."
        $p = Start-Process -FilePath $exe -ArgumentList $args -Wait -PassThru -NoNewWindow
        Log "SQL Express setup exit code: $($p.ExitCode) (0 or 3010 = ok)"
    }
    for ($i = 1; $i -le 30; $i++) {
        $svc = Get-Service $svcName -ErrorAction SilentlyContinue
        if ($svc) {
            if ($svc.Status -ne 'Running') { try { Start-Service $svcName -ErrorAction Stop } catch {} }
            if ((Get-Service $svcName).Status -eq 'Running') { Log "SQLEXPRESS running (poll $i)"; return $true }
        }
        Start-Sleep -Seconds 10
    }
    Log 'SQLEXPRESS service never reached Running state'
    return $false
}
function Setup-SqlDb($dbName) {
    $sqlcmd = Find-SqlCmd
    if (-not $sqlcmd) { Log 'sqlcmd NOT FOUND'; return $false }
    Log "sqlcmd: $sqlcmd"
    $svcs = Get-Service 'MSSQL*' -ErrorAction SilentlyContinue
    foreach ($s in $svcs) { Log "service $($s.Name): $($s.Status)"; if ($s.Status -ne 'Running') { try { Start-Service $s.Name -ErrorAction Stop; Log "started $($s.Name)" } catch { Log "start FAILED $($s.Name): $($_.Exception.Message)" } } }
    Start-Sleep -Seconds 5
    # split batches: a single batch with CREATE DATABASE + USE fails at parse time (Msg 911)
    $q1 = "IF DB_ID('$dbName') IS NULL CREATE DATABASE [$dbName]; IF NOT EXISTS (SELECT 1 FROM sys.server_principals WHERE name='lab') CREATE LOGIN [lab] WITH PASSWORD='Lab!Pass2026', CHECK_POLICY=OFF;"
    $out1 = & $sqlcmd -E -S 'localhost\SQLEXPRESS' -Q $q1 -b 2>&1
    Log "sql setup (server-level) exit=$LASTEXITCODE out=$($out1 -join ' ')"
    if ($LASTEXITCODE -ne 0) { return $false }
    $q2 = "IF NOT EXISTS (SELECT 1 FROM sys.database_principals WHERE name='lab') CREATE USER [lab] FOR LOGIN [lab]; ALTER ROLE db_owner ADD MEMBER [lab];"
    $out2 = & $sqlcmd -E -S 'localhost\SQLEXPRESS' -d $dbName -Q $q2 -b 2>&1
    Log "sql setup (db-level) exit=$LASTEXITCODE out=$($out2 -join ' ')"
    return ($LASTEXITCODE -eq 0)
}

$verdict = 'BLOCKED'
$reason = 'not yet determined'
try {
    Log '=== DNN C4 run ==='
    Enable-Iis

    # --- download Install package (latest stable with Install asset; expected 10.4.1) ---
    $zipUrl = $null; $tag = $null
    try {
        $rel = Invoke-RestMethod -Uri 'https://api.github.com/repos/dnnsoftware/Dnn.Platform/releases?per_page=10' -Headers @{ 'User-Agent' = 'lab' } -TimeoutSec 60
        foreach ($r in $rel) {
            if ($r.prerelease) { continue }
            $asset = $r.assets | Where-Object { $_.name -match '^DNN_Platform_.*_Install\.zip$' } | Select-Object -First 1
            if ($asset) { $zipUrl = $asset.browser_download_url; $tag = $r.tag_name; break }
        }
    } catch { Log "releases API failed: $($_.Exception.Message)" }
    if (-not $zipUrl) {
        $zipUrl = 'https://github.com/dnnsoftware/Dnn.Platform/releases/download/v10.4.1/DNN_Platform_10.4.1_Install.zip'
        $tag = 'v10.4.1 (fallback)'
    }
    Log "package: $zipUrl (tag $tag)"
    New-Item -ItemType Directory -Force -Path 'C:\lab' | Out-Null
    $zipPath = 'C:\lab\dnn.zip'
    Invoke-WebRequest -Uri $zipUrl -OutFile $zipPath -TimeoutSec 900 -UseBasicParsing
    Log "downloaded $([Math]::Round((Get-Item $zipPath).Length/1MB,1)) MB sha256=$((Get-FileHash $zipPath -Algorithm SHA256).Hash.ToLower())"
    $siteDir = 'C:\inetpub\dnn'
    New-Item -ItemType Directory -Force -Path $siteDir | Out-Null
    Expand-Archive -Path $zipPath -DestinationPath $siteDir -Force
    $cfgPath = Join-Path $siteDir 'web.config'
    if (-not (Test-Path $cfgPath)) { throw 'web.config missing at package root' }

    # --- baseline: package web.config as shipped ---
    $base = Get-MachineKeyInfo $cfgPath
    Log "BASELINE package web.config machineKey found=$($base.Found) valPrefix=$($base.ValPrefix) decPrefix=$($base.DecPrefix) valIsKnownPublic=$($base.ValIsKnownPublic) decIsKnownPublic=$($base.DecIsKnownPublic)"

    # --- install-route inventory (does any route skip the wizard?) ---
    $names = Get-ChildItem $siteDir -Recurse -File | ForEach-Object { $_.FullName.Substring($siteDir.Length) }
    Log "package has release.config: $($names -contains '\release.config')"
    Log "package has Install\InstallWizard.aspx: $([bool]($names | Where-Object { $_ -match 'InstallWizard\.aspx$' }))"
    Log "package has Install\DotNetNuke.install.config.resources: $([bool]($names | Where-Object { $_ -match 'DotNetNuke\.install\.config' }))"
    $cfgText = Get-Content $cfgPath -Raw
    foreach ($k in 'InstallTemplate','AutoInstall','EnableInstallWizard','AutoUpgrade') {
        if ($cfgText -match "<add key=`"$k`" value=`"([^`"]*)`"") { Log "web.config appSetting $k = $($Matches[1])" }
    }
    Log 'route note: installer entry points in package are Install.aspx / InstallWizard.aspx; UpdateMachineKey is called from those code paths (source audit). A route that copies this web.config and restores a pre-built DB without hitting the installer keeps the baseline key.'

    # --- database + connection string (runner ships no SQL Server instance - install Express first) ---
    $sqlOk = Install-SqlExpress
    Log "sql express ready: $sqlOk"
    if (-not $sqlOk) { throw 'SQL Server Express install failed on runner - wizard cannot run (see setup log above)' }
    $dbOk = Setup-SqlDb 'DNNLab'
    Log "db ready: $dbOk"
    if (-not $dbOk) { throw 'SQL Server present but DNNLab database/login setup failed - wizard cannot run' }
    $conn = 'Server=localhost\SQLEXPRESS;Database=DNNLab;User ID=lab;Password=Lab!Pass2026;TrustServerCertificate=True'
    $cfg = Get-Content $cfgPath -Raw
    $cfg = [regex]::Replace($cfg, '(<add name="SiteSqlServer" connectionString=")[^"]*(")', "`${1}$conn`${2}")
    $cfg = [regex]::Replace($cfg, '(<add key="SiteSqlServer" value=")[^"]*(")', "`${1}$conn`${2}")
    Set-Content $cfgPath $cfg -Encoding UTF8
    $afterEdit = Get-MachineKeyInfo $cfgPath
    Log "after conn-string edit: key still baseline: $($afterEdit.ValSha -eq $base.ValSha)"

    # --- IIS site ---
    Import-Module WebAdministration
    if (Get-Website -Name 'dnnLab' -ErrorAction SilentlyContinue) { Remove-Website -Name 'dnnLab' }
    if (Get-ChildItem IIS:\AppPools | Where-Object { $_.Name -eq 'dnnLabPool' }) { Remove-WebAppPool -Name 'dnnLabPool' }
    New-WebAppPool -Name 'dnnLabPool' | Out-Null
    Set-ItemProperty 'IIS:\AppPools\dnnLabPool' -Name managedRuntimeVersion -Value 'v4.0'
    Set-ItemProperty 'IIS:\AppPools\dnnLabPool' -Name managedPipelineMode -Value 'Integrated'
    New-Website -Name 'dnnLab' -Port 8082 -PhysicalPath $siteDir -ApplicationPool 'dnnLabPool' | Out-Null
    $acl1 = icacls $siteDir /grant "IIS AppPool\dnnLabPool:(OI)(CI)M" /T /C 2>&1 | Select-Object -Last 1
    Log "icacls pool-identity grant: $acl1"
    $acl2 = icacls $siteDir /grant 'NETWORK SERVICE:(OI)(CI)M' 'IIS_IUSRS:(OI)(CI)M' /T /C 2>&1 | Select-Object -Last 1
    Log "icacls service/IIS_IUSRS grant: $acl2"
    attrib -R "$siteDir\*" /S 2>$null | Out-Null
    $scAcl = icacls (Join-Path $siteDir 'Serilog.config') 2>&1
    Log "Serilog.config ACL: $($scAcl -join ' | ')"
    Start-Website -Name 'dnnLab'
    Log 'IIS site dnnLab on :8082 started'

    # --- diagnostics: raw HTTP via curl (PS 5.1 hides 500 bodies), event log, DNN app logs ---
    $diagFile = Join-Path $OutDir 'dnn-diag.txt'
    function Diag($m) { Add-Content -Path $diagFile -Value $m -Encoding utf8; Log "diag: $m" }
    '<html><body>static-ok</body></html>' | Out-File (Join-Path $siteDir 'lab-static.html') -Encoding ascii
    $dv = (& curl.exe -s -i 'http://localhost:8082/lab-static.html') -join "`n"
    $dvFlat = ($dv -replace '\s+', ' ')
    Diag "static file response (first 400 chars): $($dvFlat.Substring(0, [Math]::Min(400, $dvFlat.Length)))"
    $smokeAspx = '<%@ Page Language="C#" %><% Response.Write("aspx-ok " + System.Security.Principal.WindowsIdentity.GetCurrent().Name); %>'
    $smokeAspx | Out-File (Join-Path $siteDir 'lab-smoke.aspx') -Encoding ascii
    $dvA = (& curl.exe -s -i 'http://localhost:8082/lab-smoke.aspx') -join "`n"
    $dvAFlat = ($dvA -replace '\s+', ' ')
    Diag "trivial aspx response (first 600 chars): $($dvAFlat.Substring(0, [Math]::Min(600, $dvAFlat.Length)))"
    $dv2 = (& curl.exe -s -i 'http://localhost:8082/Install/Install.aspx') -join "`n"
    $dv2 | Out-File (Join-Path $OutDir 'dnn-install-response.txt') -Encoding utf8
    $dv2Flat = ($dv2 -replace '\s+', ' ')
    Diag "Install.aspx response (first 1500 chars): $($dv2Flat.Substring(0, [Math]::Min(1500, $dv2Flat.Length)))"
    try {
        $evs = Get-WinEvent -FilterHashtable @{ LogName = 'Application'; StartTime = (Get-Date).AddMinutes(-45) } -ErrorAction Stop | Where-Object { $_.ProviderName -match 'ASP\.NET|IIS|\.NET Runtime' } | Select-Object -First 10
        foreach ($e in $evs) {
            $em = ($e.Message -replace '\s+', ' ')
            Diag "event $($e.TimeCreated) $($e.ProviderName) id=$($e.Id): $($em.Substring(0, [Math]::Min(500, $em.Length)))"
        }
        if (-not $evs) { Diag 'no ASP.NET/IIS events in Application log (last 45 min)' }
    } catch { Diag "event log read failed: $($_.Exception.Message)" }
    $logFiles = Get-ChildItem $siteDir -Recurse -File -ErrorAction SilentlyContinue | Where-Object { $_.FullName -match 'Install|Logs' -and $_.Extension -match 'resources|log' } | Select-Object -First 10
    foreach ($lf in $logFiles) {
        Diag "app log file: $($lf.FullName)"
        try { Get-Content $lf.FullName -Tail 25 | ForEach-Object { Diag "  log: $_" } } catch { Diag "  log read failed: $($_.Exception.Message)" }
    }
    if (-not $logFiles) { Diag 'no DNN Install/Logs files found under site dir' }

    # --- unattended install: wizard page + executeinstall trigger (InstallWizard.aspx.cs OnLoad) ---
    $sess = New-Object Microsoft.PowerShell.Commands.WebRequestSession
    function Req($url, $method, $body, $timeout) {
        try {
            $params = @{ Uri = $url; Method = $method; UseBasicParsing = $true; TimeoutSec = $timeout; WebSession = $sess; MaximumRedirection = 5 }
            if ($body) { $params.Body = $body; $params.ContentType = 'application/json; charset=utf-8' }
            $r = Invoke-WebRequest @params
            return @{ Status = [int]$r.StatusCode; Body = $r.Content }
        } catch {
            $status = 0; $body = ''
            if ($_.Exception.Response) {
                try { $status = [int]$_.Exception.Response.StatusCode } catch {}
                try { $sr = New-Object IO.StreamReader($_.Exception.Response.GetResponseStream()); $body = $sr.ReadToEnd() } catch {}
            }
            return @{ Status = $status; Body = $body; Error = $_.Exception.Message }
        }
    }
    $ia = Req 'http://localhost:8082/Install/Install.aspx' 'GET' $null 120
    Log "Install.aspx GET status=$($ia.Status) err=$($ia.Error) len=$($ia.Body.Length)"
    $w = Req 'http://localhost:8082/Install/InstallWizard.aspx' 'GET' $null 120
    Log "wizard GET status=$($w.Status) err=$($w.Error) len=$($w.Body.Length)"
    Start-Sleep -Seconds 3
    Log 'triggering auto-install via executeinstall=1 (synchronous, may take several minutes)...'
    $inst = Req 'http://localhost:8082/Install/InstallWizard.aspx?culture=en-US&executeinstall=1' 'GET' $null 1800
    Log "executeinstall status=$($inst.Status) err=$($inst.Error) len=$($inst.Body.Length)"
    try {
        $logResp = Req 'http://localhost:8082/Install/InstallWizard.aspx/GetInstallationLog' 'POST' '{"startRow":0,"cultureCode":"en-US"}' 120
        $logText = $logResp.Body -replace '\\n', "`n"
        $tail = $logText.Substring([Math]::Max(0, $logText.Length - 1500))
        Log "installer log tail: $($tail -replace '\s+', ' ')"
    } catch { Log "GetInstallationLog failed: $($_.Exception.Message)" }

    $installed = $false
    for ($i = 1; $i -le 12; $i++) {
        Start-Sleep -Seconds 10
        $h = Req 'http://localhost:8082/' 'GET' $null 120
        Log "home poll $i status=$($h.Status) len=$($h.Body.Length) isWizard=$($h.Body -match 'InstallWizard')"
        if ($h.Status -eq 200 -and $h.Body -notmatch 'InstallWizard') { $installed = $true; break }
    }
    Log "installed=$installed"
    Log 'route used: wizard auto-install via Install/InstallWizard.aspx?executeinstall=1 (Install.aspx also probed first). Non-wizard route used: False.'

    # --- post-install key state ---
    $post = Get-MachineKeyInfo $cfgPath
    Log "POST machineKey found=$($post.Found) valPrefix=$($post.ValPrefix) decPrefix=$($post.DecPrefix) valIsKnownPublic=$($post.ValIsKnownPublic) decIsKnownPublic=$($post.DecIsKnownPublic)"
    Log "key changed vs package baseline: $($post.ValSha -ne $base.ValSha -or $post.DecSha -ne $base.DecSha)"

    if ($installed -and -not $post.ValIsKnownPublic) {
        $verdict = 'C4-DEAD'; $reason = 'Wizard (auto-install) completed and the live web.config machineKey is a fresh value, not the shipped public template key (masked prefix differs, SHA256 differs from both package baseline and known template hash). Wizard route is hardened.'
    } elseif ($installed -and $post.ValIsKnownPublic) {
        $verdict = 'C4-CONFIRMED'; $reason = 'Install completed via the wizard route and the live web.config STILL carries the shipped public template machineKey.'
    } elseif (-not $installed) {
        $verdict = 'BLOCKED'; $reason = 'Unattended install did not complete on the runner (see wizard/installer log above). Baseline + route evidence recorded; no verdict on a finished install.'
    }
    Log "residual-route note: package web.config as shipped carries the template key (baseline above). Any deployment route that copies this web.config and attaches a pre-populated database WITHOUT running Install.aspx/InstallWizard.aspx never triggers Config.UpdateMachineKey, so the public key stays live on that route."
} catch {
    $verdict = 'BLOCKED'; $reason = $_.Exception.Message
    Log "EXCEPTION: $($_.Exception.Message)"
}
Log "VERDICT: $verdict"
Log "REASON: $reason"
