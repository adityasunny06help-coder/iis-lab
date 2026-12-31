# DNN residual (non-wizard) route test
# Question: fresh shipped web.config + pre-built DB, installer untouched - public machineKey live?
# and does the package ship a route that leaves the known public key live?
# Config verification ONLY. No ViewState payloads are built or sent.
# Output: out\dnn-residual.txt. Never prints full key values.

$ErrorActionPreference = 'Continue'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$OutDir = Join-Path (Get-Location) 'out'
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
$LogFile = Join-Path $OutDir 'dnn-residual.txt'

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


# --- DNN RESIDUAL (non-wizard) route test, appended main ---
# Phase A: normal auto-install into DNNLab DB (creates pre-built DB, key regenerates).
# Phase B: FRESH package copy + shipped web.config (only conn-string edited, AutoUpgrade
#          left as shipped) pointed at the SAME pre-built DB. Installer never touched.
#          Question: does first request regenerate the shipped public machineKey, or
#          does the site serve with the public key live?
# Phase C: same as B but AutoUpgrade=false (only if B regenerates, to isolate trigger).
# Config verification ONLY. No ViewState payloads. Full key values never printed.

function Deploy-DnnCopy($dir, $zipPath, $conn, $autoUpgrade) {
    if (Test-Path $dir) { Remove-Item $dir -Recurse -Force -ErrorAction SilentlyContinue }
    New-Item -ItemType Directory -Force -Path $dir | Out-Null
    Expand-Archive -Path $zipPath -DestinationPath $dir -Force
    $cfgPath = Join-Path $dir 'web.config'
    $cfg = Get-Content $cfgPath -Raw
    $cfg = [regex]::Replace($cfg, '(<add name="SiteSqlServer" connectionString=")[^"]*(")', "`${1}$conn`${2}")
    $cfg = [regex]::Replace($cfg, '(<add key="SiteSqlServer" value=")[^"]*(")', "`${1}$conn`${2}")
    if ($null -ne $autoUpgrade) {
        $cfg = [regex]::Replace($cfg, '(<add key="AutoUpgrade" value=")[^"]*(")', "`${1}$autoUpgrade`${2}")
    }
    Set-Content $cfgPath $cfg -Encoding UTF8
    return $cfgPath
}
function Start-DnnSite($name, $pool, $port, $dir) {
    Import-Module WebAdministration
    if (Get-Website -Name $name -ErrorAction SilentlyContinue) { Remove-Website -Name $name }
    if (Get-ChildItem IIS:\AppPools | Where-Object { $_.Name -eq $pool }) { Remove-WebAppPool -Name $pool }
    New-WebAppPool -Name $pool | Out-Null
    Set-ItemProperty "IIS:\AppPools\$pool" -Name managedRuntimeVersion -Value 'v4.0'
    Set-ItemProperty "IIS:\AppPools\$pool" -Name managedPipelineMode -Value 'Integrated'
    New-Website -Name $name -Port $port -PhysicalPath $dir -ApplicationPool $pool | Out-Null
    $a1 = icacls $dir /grant "IIS AppPool\${pool}:(OI)(CI)M" /T /C 2>&1 | Select-Object -Last 1
    Log "icacls $name pool grant: $a1"
    $a2 = icacls $dir /grant 'NETWORK SERVICE:(OI)(CI)M' 'IIS_IUSRS:(OI)(CI)M' /T /C 2>&1 | Select-Object -Last 1
    Log "icacls $name service grant: $a2"
    attrib -R "$dir\*" /S 2>$null | Out-Null
    Start-Website -Name $name
    Log "site $name on :$port started (dir $dir)"
}
function Req2($url, $timeout) {
    try {
        $r = Invoke-WebRequest -Uri $url -Method GET -UseBasicParsing -TimeoutSec $timeout -MaximumRedirection 5
        return @{ Status = [int]$r.StatusCode; Body = $r.Content; Error = '' }
    } catch {
        $status = 0; $body = ''
        if ($_.Exception.Response) {
            try { $status = [int]$_.Exception.Response.StatusCode } catch {}
            try { $sr = New-Object IO.StreamReader($_.Exception.Response.GetResponseStream()); $body = $sr.ReadToEnd() } catch {}
        }
        return @{ Status = $status; Body = $body; Error = $_.Exception.Message }
    }
}
function Poll-Home($port, $label, $tries) {
    $ok = $false
    for ($i = 1; $i -le $tries; $i++) {
        $h = Req2 "http://localhost:$port/" 180
        Log "$label home poll $i status=$($h.Status) len=$($h.Body.Length) isWizard=$($h.Body -match 'InstallWizard') err=$($h.Error)"
        if ($h.Status -eq 200 -and $h.Body -notmatch 'InstallWizard') { $ok = $true; break }
        Start-Sleep -Seconds 10
    }
    return $ok
}

$verdict = 'BLOCKED'
$reason = 'not yet determined'
try {
    Log '=== DNN residual (non-wizard) route run ==='
    Enable-Iis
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
        $zipUrl = 'https://github.com/dnnsoftware/Dnn.Platform/releases/download/v10.5.0/DNN_Platform_10.5.0_Install.zip'
        $tag = 'v10.5.0 (fallback)'
    }
    Log "package: $zipUrl (tag $tag)"
    New-Item -ItemType Directory -Force -Path 'C:\lab' | Out-Null
    $zipPath = 'C:\lab\dnn.zip'
    Invoke-WebRequest -Uri $zipUrl -OutFile $zipPath -TimeoutSec 900 -UseBasicParsing
    Log "downloaded $([Math]::Round((Get-Item $zipPath).Length/1MB,1)) MB sha256=$((Get-FileHash $zipPath -Algorithm SHA256).Hash.ToLower())"

    $sqlOk = Install-SqlExpress
    Log "sql express ready: $sqlOk"
    if (-not $sqlOk) { throw 'SQL Server Express install failed on runner' }
    $dbOk = Setup-SqlDb 'DNNLab'
    Log "db ready: $dbOk"
    if (-not $dbOk) { throw 'DNNLab database/login setup failed' }
    $conn = 'Server=localhost\SQLEXPRESS;Database=DNNLab;User ID=lab;Password=Lab!Pass2026;TrustServerCertificate=True'

    # ---- Phase A: normal install (pre-built DB creation) ----
    $cfgA = Deploy-DnnCopy 'C:\inetpub\dnnA' $zipPath $conn $null
    $baseA = Get-MachineKeyInfo $cfgA
    Log "A BASELINE shipped key found=$($baseA.Found) valPrefix=$($baseA.ValPrefix) decPrefix=$($baseA.DecPrefix) valIsKnownPublic=$($baseA.ValIsKnownPublic) decIsKnownPublic=$($baseA.DecIsKnownPublic)"
    Start-DnnSite 'dnnA' 'dnnAPool' 8082 'C:\inetpub\dnnA'
    $ia = Req2 'http://localhost:8082/Install/Install.aspx' 180
    Log "A Install.aspx GET status=$($ia.Status) len=$($ia.Body.Length)"
    $inst = Req2 'http://localhost:8082/Install/InstallWizard.aspx?culture=en-US&executeinstall=1' 1800
    Log "A executeinstall status=$($inst.Status) len=$($inst.Body.Length) err=$($inst.Error)"
    $installedA = Poll-Home 8082 'A' 12
    $postA = Get-MachineKeyInfo $cfgA
    Log "A POST-INSTALL key valPrefix=$($postA.ValPrefix) decPrefix=$($postA.DecPrefix) valIsKnownPublic=$($postA.ValIsKnownPublic) changedVsBaseline=$($postA.ValSha -ne $baseA.ValSha)"
    Log "A installed=$installedA"
    if (-not $installedA) { throw 'Phase A install did not complete - pre-built DB not created, residual route cannot be tested' }
    # stop A so only B/C serve the DB
    try { Stop-Website -Name 'dnnA'; Stop-WebAppPool -Name 'dnnAPool' } catch { Log "stop A: $($_.Exception.Message)" }
    Start-Sleep -Seconds 5

    # ---- Phase B: fresh shipped config + pre-built DB, AutoUpgrade as shipped ----
    $cfgB = Deploy-DnnCopy 'C:\inetpub\dnnB' $zipPath $conn $null
    $baseB = Get-MachineKeyInfo $cfgB
    $cfgBText = Get-Content $cfgB -Raw
    $auB = ''; if ($cfgBText -match '<add key="AutoUpgrade" value="([^"]*)"') { $auB = $Matches[1] }
    Log "B BASELINE shipped key valPrefix=$($baseB.ValPrefix) valIsKnownPublic=$($baseB.ValIsKnownPublic) AutoUpgrade(shipped)=$auB"
    Start-DnnSite 'dnnB' 'dnnBPool' 8082 'C:\inetpub\dnnB'
    $servedB = Poll-Home 8082 'B' 12
    $loginB = Req2 'http://localhost:8082/Login' 120
    $diagB = (& curl.exe -s -i 'http://localhost:8082/') -join ' '
    Log "B diag curl home first 1200: $($diagB.Substring(0,[Math]::Min(1200,$diagB.Length)))"
    try { Get-WinEvent -FilterHashtable @{LogName='Application';StartTime=(Get-Date).AddMinutes(-20)} -ErrorAction Stop | Where-Object {$_.ProviderName -match 'ASP.NET|IIS|.NET Runtime'} | Select-Object -First 5 | ForEach-Object { $em=($_.Message -replace '\s+',' '); Log "B event $($_.ProviderName) id=$($_.Id): $($em.Substring(0,[Math]::Min(600,$em.Length)))" } } catch { Log "B event log: $($_.Exception.Message)" }
    Get-ChildItem 'C:\inetpub\dnnB' -Recurse -File -ErrorAction SilentlyContinue | Where-Object {$_.FullName -match 'Logs' -and $_.Extension -match 'resources|log'} | Select-Object -First 5 | ForEach-Object { Log "B logfile $($_.FullName)"; try{ Get-Content $_.FullName -Tail 15 | ForEach-Object { Log "  B log: $_" } }catch{} }
    Log "B /Login status=$($loginB.Status) len=$($loginB.Body.Length)"
    Start-Sleep -Seconds 5
    $postB = Get-MachineKeyInfo $cfgB
    Log "B POST-REQUEST key valPrefix=$($postB.ValPrefix) decPrefix=$($postB.DecPrefix) valIsKnownPublic=$($postB.ValIsKnownPublic) decIsKnownPublic=$($postB.DecIsKnownPublic) unchangedVsShipped=$($postB.ValSha -eq $baseB.ValSha -and $postB.DecSha -eq $baseB.DecSha)"
    Log "B served=$servedB (installer pages never requested on B)"

    if ($servedB -and $postB.ValIsKnownPublic -and $postB.DecIsKnownPublic) {
        $verdict = 'RESIDUAL-CONFIRMED'
        $reason = "Fresh shipped web.config + pre-built DB (AutoUpgrade=$auB as shipped, installer never touched) serves HTTP 200 with the publicly known shipped machineKey still live (masked prefixes match, SHA256 equals shipped template). Non-wizard deployment route keeps the public key."
    } elseif ($servedB -and -not $postB.ValIsKnownPublic) {
        # Phase C isolate: AutoUpgrade=false
        Log 'B regenerated the key - running Phase C with AutoUpgrade=false to isolate trigger'
        try { Stop-Website -Name 'dnnB'; Stop-WebAppPool -Name 'dnnBPool' } catch {}
        Start-Sleep -Seconds 5
        $cfgC = Deploy-DnnCopy 'C:\inetpub\dnnC' $zipPath $conn 'false'
        $baseC = Get-MachineKeyInfo $cfgC
        Log "C BASELINE shipped key valPrefix=$($baseC.ValPrefix) valIsKnownPublic=$($baseC.ValIsKnownPublic) AutoUpgrade=false"
        Start-DnnSite 'dnnC' 'dnnCPool' 8084 'C:\inetpub\dnnC'
        $servedC = Poll-Home 8084 'C' 12
        Start-Sleep -Seconds 5
        $postC = Get-MachineKeyInfo $cfgC
        Log "C POST-REQUEST key valPrefix=$($postC.ValPrefix) valIsKnownPublic=$($postC.ValIsKnownPublic) unchangedVsShipped=$($postC.ValSha -eq $baseC.ValSha)"
        Log "C served=$servedC"
        if ($servedC -and $postC.ValIsKnownPublic) {
            $verdict = 'RESIDUAL-CONFIRMED-AUTOUPGRADE-OFF-ONLY'
            $reason = 'With AutoUpgrade as shipped the key regenerated on first request (B), but with AutoUpgrade=false + pre-built DB + shipped config the site serves with the public key live (C). Residual route exists only where AutoUpgrade is disabled.'
        } elseif ($servedC) {
            $verdict = 'RESIDUAL-DEAD'
            $reason = 'Both AutoUpgrade-as-shipped (B) and AutoUpgrade=false (C) fresh-config + pre-built-DB deployments regenerated the machineKey before/at serving. Residual route does not keep the public key on this version.'
        } else {
            $verdict = 'RESIDUAL-DEAD-SHIPPED-CONFIG'
            $reason = 'B (AutoUpgrade as shipped) regenerated the key; C (AutoUpgrade=false) did not serve a working site, so no working residual route demonstrated.'
        }
    } elseif (-not $servedB) {
        Log 'B did not serve - trying B2: fresh package + generated state (App_Data, Portals, config) copied from A, shipped web.config kept, same port'
        try { Stop-Website -Name 'dnnB'; Stop-WebAppPool -Name 'dnnBPool' } catch {}
        Start-Sleep -Seconds 5
        $cfgB2 = Deploy-DnnCopy 'C:\inetpub\dnnB2' $zipPath $conn $null
        foreach ($sub in 'App_Data','Portals','config') {
            $src = Join-Path 'C:\inetpub\dnnA' $sub; $dst = Join-Path 'C:\inetpub\dnnB2' $sub
            if (Test-Path $src) { Copy-Item $src $dst -Recurse -Force -ErrorAction SilentlyContinue; Log "B2 copied generated $sub from A" }
        }
        # re-assert shipped web.config (Deploy already wrote it; copies above must not overwrite it)
        $baseB2 = Get-MachineKeyInfo $cfgB2
        Log "B2 BASELINE shipped key valPrefix=$($baseB2.ValPrefix) valIsKnownPublic=$($baseB2.ValIsKnownPublic)"
        Start-DnnSite 'dnnB2' 'dnnB2Pool' 8082 'C:\inetpub\dnnB2'
        $servedB2 = Poll-Home 8082 'B2' 12
        Start-Sleep -Seconds 5
        $postB2 = Get-MachineKeyInfo $cfgB2
        Log "B2 POST-REQUEST key valPrefix=$($postB2.ValPrefix) valIsKnownPublic=$($postB2.ValIsKnownPublic) decIsKnownPublic=$($postB2.DecIsKnownPublic) unchangedVsShipped=$($postB2.ValSha -eq $baseB2.ValSha)"
        Log "B2 served=$servedB2"
        if ($servedB2 -and $postB2.ValIsKnownPublic -and $postB2.DecIsKnownPublic) {
            $verdict = 'RESIDUAL-CONFIRMED-GENERATED-STATE'
            $reason = 'Pure fresh-package + pre-built DB (B, same port/alias) did not serve, but fresh package + generated state copied from a completed install + shipped web.config (B2, installer never touched on B2) serves HTTP 200 with the publicly known shipped machineKey live. Migration/restore route that re-deploys package files with only conn-string edited keeps the public key.'
        } elseif ($servedB2) {
            $verdict = 'RESIDUAL-DEAD'
            $reason = 'B2 served but regenerated the machineKey; B did not serve. No working residual route demonstrated on this version.'
        } else {
            Log 'B2 did not serve - trying B3: full deployed file tree copied from A, web.config replaced with shipped package config (only conn-string edited)'
            try { Stop-Website -Name 'dnnB2'; Stop-WebAppPool -Name 'dnnB2Pool' } catch {}
            Start-Sleep -Seconds 5
            $dirB3 = 'C:\inetpub\dnnB3'
            if (Test-Path $dirB3) { Remove-Item $dirB3 -Recurse -Force -ErrorAction SilentlyContinue }
            Copy-Item 'C:\inetpub\dnnA' $dirB3 -Recurse -Force
            $cfgB3 = Join-Path $dirB3 'web.config'
            # extract shipped web.config from package zip
            $tmpPkg = 'C:\lab\dnn-pkg-extract'
            if (Test-Path $tmpPkg) { Remove-Item $tmpPkg -Recurse -Force }
            Expand-Archive -Path $zipPath -DestinationPath $tmpPkg -Force
            Copy-Item (Join-Path $tmpPkg 'web.config') $cfgB3 -Force
            $cfgText3 = Get-Content $cfgB3 -Raw
            $cfgText3 = [regex]::Replace($cfgText3, '(<add name="SiteSqlServer" connectionString=")[^"]*(")', "`${1}$conn`${2}")
            $cfgText3 = [regex]::Replace($cfgText3, '(<add key="SiteSqlServer" value=")[^"]*(")', "`${1}$conn`${2}")
            Set-Content $cfgB3 $cfgText3 -Encoding UTF8
            $baseB3 = Get-MachineKeyInfo $cfgB3
            Log "B3 BASELINE shipped key valPrefix=$($baseB3.ValPrefix) valIsKnownPublic=$($baseB3.ValIsKnownPublic)"
            Start-DnnSite 'dnnB3' 'dnnB3Pool' 8082 $dirB3
            $servedB3 = Poll-Home 8082 'B3' 12
            Start-Sleep -Seconds 5
            $postB3 = Get-MachineKeyInfo $cfgB3
            Log "B3 POST-REQUEST key valPrefix=$($postB3.ValPrefix) valIsKnownPublic=$($postB3.ValIsKnownPublic) decIsKnownPublic=$($postB3.DecIsKnownPublic) unchangedVsShipped=$($postB3.ValSha -eq $baseB3.ValSha)"
            Log "B3 served=$servedB3"
            if ($servedB3 -and $postB3.ValIsKnownPublic -and $postB3.DecIsKnownPublic) {
                $verdict = 'RESIDUAL-CONFIRMED-FULL-TREE'
                $reason = 'B (fresh package + pre-built DB) and B2 (+generated state) did not serve (Skin.GetSkin NRE - install-generated files missing), but B3 (full deployed tree + shipped package web.config with only conn-string edited, installer never touched on B3) serves HTTP 200 with the publicly known shipped machineKey live. Restore/migration route that re-deploys package web.config keeps the public key.'
            } elseif ($servedB3) {
                $verdict = 'RESIDUAL-DEAD'
                $reason = 'B3 served but regenerated the machineKey; B/B2 did not serve. No working residual route demonstrated.'
            } else {
                $verdict = 'BLOCKED'
                $reason = 'B, B2 and B3 (full tree + shipped config) all failed to serve HTTP 200 home; residual route neither confirmed nor dead. Diagnostics logged above.'
            }
        }
    }
} catch {
    $verdict = 'BLOCKED'; $reason = $_.Exception.Message
    Log "EXCEPTION: $($_.Exception.Message)"
}
Log "VERDICT: $verdict"
Log "REASON: $reason"
