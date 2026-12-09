# Phase 1 - mojoPortal C0: does a real install keep the shipped default <machineKey>?
# Config verification ONLY. No ViewState payloads are built or sent.
# Output: out\mojo-c0.txt (uploaded as workflow artifact). Never prints full key values.

$ErrorActionPreference = 'Continue'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$OutDir = Join-Path (Get-Location) 'out'
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
$LogFile = Join-Path $OutDir 'mojo-c0.txt'

# Known publicly-shipped default keys from the audited repo Web/Web.config (SHA256 of the hex strings, not the keys)
$KnownValidationSha = '076dfaacc2ff38badfe643e1039b4d0553212ebfe7708eaba0e7cbd47a3de47c' # prefix BC4BACC8
$KnownDecryptionSha = 'b890f949f70fdff6bc0e62e102b6d03d8fded302738db94d494492872df1b908' # prefix 81F52D8F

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
    # only consider machineKey elements that are NOT inside XML comments: strip comments first
    $stripped = [regex]::Replace($text, '(?s)<!--.*?-->', '')
    $m = [regex]::Match($stripped, '<machineKey[^>]*validationKey="([0-9A-Fa-f]+)"[^>]*decryptionKey="([0-9A-Fa-f]+)"')
    if (-not $m.Success) {
        $m = [regex]::Match($stripped, '<machineKey[^>]*decryptionKey="([0-9A-Fa-f]+)"[^>]*validationKey="([0-9A-Fa-f]+)"')
        if (-not $m.Success) { return @{ Found = $false } }
        $dec = $m.Groups[1].Value; $val = $m.Groups[2].Value
    } else {
        $val = $m.Groups[1].Value; $dec = $m.Groups[2].Value
    }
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
function Http-Get($url, $timeoutSec) {
    try {
        $r = Invoke-WebRequest -Uri $url -UseBasicParsing -TimeoutSec $timeoutSec -MaximumRedirection 5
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

$verdict = 'BLOCKED'
$reason = 'not yet determined'
try {
    Log '=== mojoPortal C0 run ==='
    Enable-Iis

    # --- obtain deployable package (i7MEDIA/mojoportal releases; the old mojoPortal/mojoportal repo has none) ---
    $zipUrl = $null; $zipSha = $null; $tag = $null
    try {
        $rel = Invoke-RestMethod -Uri 'https://api.github.com/repos/i7MEDIA/mojoportal/releases?per_page=5' -Headers @{ 'User-Agent' = 'lab' } -TimeoutSec 60
        foreach ($r in $rel) {
            $asset = $r.assets | Where-Object { $_.name -match '^mojoportal-mssql-.*\.zip$' } | Select-Object -First 1
            if ($asset) { $zipUrl = $asset.browser_download_url; $tag = $r.tag_name; if ($asset.digest) { $zipSha = ($asset.digest -replace 'sha256:', '') }; break }
        }
    } catch { Log "releases API failed: $($_.Exception.Message)" }
    if (-not $zipUrl) {
        $zipUrl = 'https://github.com/i7MEDIA/mojoportal/releases/download/v4.0.0/mojoportal-mssql-4.0.0.zip'
        $zipSha = '76e65cdb0afd8e1d8e5bac64d4e6240ebb1bc84ec77bbe48b2778df3d28a3472'
        $tag = 'v4.0.0 (fallback)'
    }
    Log "package: $zipUrl (tag $tag)"
    $zipPath = 'C:\lab\mojo.zip'
    New-Item -ItemType Directory -Force -Path 'C:\lab' | Out-Null
    Invoke-WebRequest -Uri $zipUrl -OutFile $zipPath -TimeoutSec 600 -UseBasicParsing
    $dlSha = (Get-FileHash $zipPath -Algorithm SHA256).Hash.ToLower()
    Log "downloaded sha256=$dlSha expected=$zipSha match=$($dlSha -eq $zipSha)"
    Expand-Archive -Path $zipPath -DestinationPath 'C:\lab\mojo-pkg' -Force
    # --- enumerate the package's ACTUAL layout (previous run died assuming a wwwroot folder) ---
    $layoutFile = Join-Path $OutDir 'layout.txt'
    '=== top-level ===' | Out-File $layoutFile -Encoding utf8
    Get-ChildItem 'C:\lab\mojo-pkg' | ForEach-Object { "{0} {1}" -f $(if ($_.PSIsContainer) { 'DIR ' } else { 'FILE' }), $_.Name } | Out-File $layoutFile -Append -Encoding utf8
    '' | Out-File $layoutFile -Append -Encoding utf8
    '=== second level ===' | Out-File $layoutFile -Append -Encoding utf8
    Get-ChildItem 'C:\lab\mojo-pkg' -Directory | ForEach-Object { $d = $_; Get-ChildItem $d.FullName | ForEach-Object { "{0} {1}\{2}" -f $(if ($_.PSIsContainer) { 'DIR ' } else { 'FILE' }), $d.Name, $_.Name } } | Out-File $layoutFile -Append -Encoding utf8
    Get-Content $layoutFile | ForEach-Object { Log "layout: $_" }
    # --- locate the web root: folder containing the site Web.config (shallowest match wins) ---
    $webConfigs = Get-ChildItem 'C:\lab\mojo-pkg' -Recurse -Filter 'Web.config' -File | Sort-Object { $_.FullName.Length }
    foreach ($wc in $webConfigs) { Log "layout: Web.config candidate: $($wc.FullName)" }
    if (-not $webConfigs) { throw 'no Web.config found anywhere in package - cannot identify web root' }
    $wwwroot = $webConfigs[0].Directory
    Log "web root (folder containing Web.config): $($wwwroot.FullName)"
    $siteDir = 'C:\inetpub\mojoportal'
    New-Item -ItemType Directory -Force -Path $siteDir | Out-Null
    Copy-Item (Join-Path $wwwroot.FullName '*') $siteDir -Recurse -Force
    $cfgPath = Join-Path $siteDir 'Web.config'
    if (-not (Test-Path $cfgPath)) { throw 'Web.config missing in deployed package' }

    # --- baseline (as shipped, before setup runs) ---
    $base = Get-MachineKeyInfo $cfgPath
    $baseFileHash = (Get-FileHash $cfgPath -Algorithm SHA256).Hash
    Log "BASELINE machineKey found=$($base.Found) valPrefix=$($base.ValPrefix) decPrefix=$($base.DecPrefix) valIsKnownPublic=$($base.ValIsKnownPublic) decIsKnownPublic=$($base.DecIsKnownPublic)"
    Log "BASELINE Web.config sha256=$baseFileHash"

    # --- database (runner ships no SQL Server instance - install Express first) ---
    $sqlOk = Install-SqlExpress
    Log "sql express ready: $sqlOk"
    $dbOk = $false
    if ($sqlOk) { $dbOk = Setup-SqlDb 'mojoportal' }
    Log "db ready: $dbOk"
    if ($dbOk) {
        $cfg = Get-Content $cfgPath -Raw
        if ($cfg -match 'MSSQLConnectionString') {
            $newCfg = [regex]::Replace($cfg, '(<add key="MSSQLConnectionString" value=")[^"]*(")', '${1}server=localhost\SQLEXPRESS;database=mojoportal;uid=lab;pwd=Lab!Pass2026;${2}')
            if ($newCfg -ne $cfg) { Set-Content $cfgPath $newCfg -Encoding UTF8; Log 'connection string set (MSSQLConnectionString)' }
            else { Log 'connection string regex did not change config' }
        } else { Log 'MSSQLConnectionString key not found in Web.config' }
    }

    # --- IIS site ---
    Import-Module WebAdministration
    if (Get-Website -Name 'mojoLab' -ErrorAction SilentlyContinue) { Remove-Website -Name 'mojoLab' }
    if (Get-ChildItem IIS:\AppPools | Where-Object { $_.Name -eq 'mojoLabPool' }) { Remove-WebAppPool -Name 'mojoLabPool' }
    New-WebAppPool -Name 'mojoLabPool' | Out-Null
    Set-ItemProperty 'IIS:\AppPools\mojoLabPool' -Name managedRuntimeVersion -Value 'v4.0'
    Set-ItemProperty 'IIS:\AppPools\mojoLabPool' -Name managedPipelineMode -Value 'Integrated'
    New-Website -Name 'mojoLab' -Port 8081 -PhysicalPath $siteDir -ApplicationPool 'mojoLabPool' | Out-Null
    icacls $siteDir /grant "IIS AppPools\mojoLabPool:(OI)(CI)M" /T /Q | Out-Null
    icacls $siteDir /grant "IUSR:(OI)(CI)M" /T /Q | Out-Null
    Start-Website -Name 'mojoLab'
    Log 'IIS site mojoLab on :8081 started'

    if (-not $dbOk) { throw 'No SQL Server available on runner - setup cannot run' }

    # --- run setup flow ---
    # mojoPortal setup is a WebForms page: capture its visible text and try one postback
    try {
        $sess = New-Object Microsoft.PowerShell.Commands.WebRequestSession
        $get = Invoke-WebRequest -Uri 'http://localhost:8081/Setup/Default.aspx' -WebSession $sess -UseBasicParsing -TimeoutSec 120
        $html = $get.Content
        $text = (($html -replace '<script[\s\S]*?</script>', ' ' -replace '<style[\s\S]*?</style>', ' ' -replace '<[^>]+>', ' ') -replace '\s+', ' ').Trim()
        Log "setup page visible text (first 2000): $($text.Substring(0, [Math]::Min(2000, $text.Length)))"
        $fields = @{}
        foreach ($m in [regex]::Matches($html, '<input[^>]*type="hidden"[^>]*>')) {
            $tag = $m.Value
            $nm = [regex]::Match($tag, 'name="([^"]+)"').Groups[1].Value
            $vl = [regex]::Match($tag, 'value="([^"]*)"').Groups[1].Value
            if ($nm) { $fields[$nm] = $vl }
        }
        $btn = [regex]::Match($html, '<input[^>]*type="submit"[^>]*name="([^"]+)"')
        if (-not $btn.Success) { $btn = [regex]::Match($html, '<button[^>]*name="([^"]+)"') }
        $action = [regex]::Match($html, '<form[^>]*action="([^"]+)"').Groups[1].Value
        if (-not $action) { $action = './Default.aspx' }
        if ($btn.Success) {
            $fields[$btn.Groups[1].Value] = 'x'
            $postUrl = if ($action -match '^https?://') { $action } elseif ($action.StartsWith('./')) { 'http://localhost:8081/Setup/' + $action.Substring(2) } elseif ($action.StartsWith('/')) { "http://localhost:8081$action" } else { "http://localhost:8081/Setup/$action" }
            $pr = Invoke-WebRequest -Uri $postUrl -Method Post -Body $fields -WebSession $sess -UseBasicParsing -TimeoutSec 600
            $ptext = (($pr.Content -replace '<[^>]+>', ' ') -replace '\s+', ' ').Trim()
            Log "setup postback status=$($pr.StatusCode) visible text (first 1500): $($ptext.Substring(0, [Math]::Min(1500, $ptext.Length)))"
        } else { Log 'setup page: no submit button found for postback' }
    } catch { Log "setup postback attempt failed: $($_.Exception.Message)" }

    $setupDone = $false
    for ($i = 1; $i -le 10; $i++) {
        $r = Http-Get 'http://localhost:8081/Setup/Default.aspx' 300
        $snippet = (($r.Body -replace '\s+', ' ').Substring(0, [Math]::Min(300, ($r.Body -replace '\s+', ' ').Length)))
        Log "setup hit $i status=$($r.Status) err=$($r.Error) snippet=$snippet"
        if ($r.Body -match 'Setup is complete|setup has completed|mojoPortal Setup.*[Cc]omplete|site is ready') { $setupDone = $true; break }
        Start-Sleep -Seconds 10
    }
    $homeResp = Http-Get 'http://localhost:8081/' 120
    Log "home status=$($homeResp.Status) err=$($homeResp.Error) bodyLen=$($homeResp.Body.Length)"
    if ($homeResp.Status -eq 200 -and $homeResp.Body -notmatch '/Setup/') { $setupDone = $true }
    Log "setupDone=$setupDone"

    # --- post-setup config state ---
    $post = Get-MachineKeyInfo $cfgPath
    $postFileHash = (Get-FileHash $cfgPath -Algorithm SHA256).Hash
    Log "POST machineKey found=$($post.Found) valPrefix=$($post.ValPrefix) decPrefix=$($post.DecPrefix) valIsKnownPublic=$($post.ValIsKnownPublic) decIsKnownPublic=$($post.DecIsKnownPublic)"
    Log "POST Web.config sha256=$postFileHash changed=$($postFileHash -ne $baseFileHash) lastWrite=$((Get-Item $cfgPath).LastWriteTime)"
    Log "key unchanged by setup: $($post.ValSha -eq $base.ValSha -and $post.DecSha -eq $base.DecSha)"

    if ($setupDone -and $post.ValIsKnownPublic -and $post.DecIsKnownPublic) {
        $verdict = 'C0-CONFIRMED'; $reason = 'Setup completed and the deployed Web.config still carries the shipped, publicly known default machineKey (masked prefixes match, SHA256 equals the repo-shipped values). No rotation was offered or performed during setup.'
    } elseif ($setupDone -and -not ($post.ValIsKnownPublic -and $post.DecIsKnownPublic)) {
        $verdict = 'C0-DEAD'; $reason = 'Setup completed and the installed machineKey no longer equals the shipped public default - install regenerated/rotated it.'
    } elseif (-not $setupDone) {
        $verdict = 'BLOCKED'; $reason = 'Setup flow did not reach completion on the runner (see setup hits above); post-state recorded but no verdict on a finished install.'
    }
} catch {
    $verdict = 'BLOCKED'; $reason = $_.Exception.Message
    Log "EXCEPTION: $($_.Exception.Message)"
}
Log "VERDICT: $verdict"
Log "REASON: $reason"
