# IIS parser-differential BENIGN probes on the runner's own default site.
# Marker files only, created by this script in C:\inetpub\wwwroot.
# No external target, no payloads, no config disclosure attempts beyond own markers.
# Output: out\iis-probes.txt

$ErrorActionPreference = 'Continue'
$OutDir = Join-Path (Get-Location) 'out'
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
$LogFile = Join-Path $OutDir 'iis-probes.txt'
function Log($m) {
    $line = "[{0}] {1}" -f (Get-Date -Format 'HH:mm:ss'), $m
    Write-Host $line
    Add-Content -Path $LogFile -Value $line -Encoding utf8
}

try {
    Log '=== IIS benign parser probes ==='
    # fingerprint extras
    $cv = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion'
    Log "ProductName: $($cv.ProductName) DisplayVersion: $($cv.DisplayVersion) Build: $($cv.CurrentBuild).$($cv.UBR)"
    $rel = (Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\NET Framework Setup\NDP\v4\Full').Release
    Log "NETFrameworkRelease: $rel"
    $dll = 'C:\Windows\Microsoft.NET\Framework64\v4.0.30319\System.Web.dll'
    if (Test-Path $dll) { Log "SystemWebDllFileVersion: $((Get-Item $dll).VersionInfo.FileVersion) (NemesIIS fixed = 4.8.9366.0)" }
    $iisVer = (Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\InetStp' -ErrorAction SilentlyContinue)
    if ($iisVer) { Log "IIS MajorVersion: $($iisVer.MajorVersion) MinorVersion: $($iisVer.MinorVersion) SetupString: $($iisVer.SetupString)" }
    $w3wp = 'C:\Windows\System32\inetsrv\w3wp.exe'
    if (Test-Path $w3wp) { Log "w3wp FileVersion: $((Get-Item $w3wp).VersionInfo.FileVersion)" }
    Log "dotnet SDKs: $((& dotnet --list-sdks 2>$null) -join ' | ')"

    # enable IIS (same feature set as lab-smoke)
    $features = @('IIS-WebServerRole','IIS-WebServer','IIS-CommonHttpFeatures','IIS-StaticContent','IIS-DefaultDocument','IIS-HttpErrors','IIS-RequestFiltering','IIS-NetFxExtensibility45','IIS-ISAPIExtensions','IIS-ISAPIFilter','IIS-ASPNET45','IIS-ApplicationDevelopment','IIS-Security','IIS-WindowsAuthentication')
    foreach ($f in $features) {
        try { Enable-WindowsOptionalFeature -Online -FeatureName $f -All -NoRestart -ErrorAction Stop | Out-Null }
        catch { Log "feature FAILED ${f}: $($_.Exception.Message)" }
    }
    $svc = Get-Service W3SVC -ErrorAction SilentlyContinue
    if ($svc -and $svc.Status -ne 'Running') { Start-Service W3SVC }
    Log "W3SVC: $((Get-Service W3SVC -ErrorAction SilentlyContinue).Status)"

    Import-Module WebAdministration
    $site = Get-Website -Name 'Default Web Site' -ErrorAction SilentlyContinue
    if ($site) {
        Log "Default Web Site state=$($site.State) physicalPath=$($site.physicalPath) bindings=$($site.bindings.Collection.bindingInformation -join ',')"
        if ($site.State -ne 'Started') { Start-Website -Name 'Default Web Site' }
        $root = [Environment]::ExpandEnvironmentVariables($site.physicalPath)
    } else {
        Log 'Default Web Site MISSING - creating probe site on :8080'
        $root = 'C:\inetpub\wwwroot'
        New-Item -ItemType Directory -Force -Path $root | Out-Null
        New-Website -Name 'probeLab' -Port 8080 -PhysicalPath $root | Out-Null
        Start-Website -Name 'probeLab'
    }
    $port = 80
    if (-not $site) { $port = 8080 }
    Log "probe root: $root port: $port"

    # marker files (own content only)
    New-Item -ItemType Directory -Force -Path (Join-Path $root 'labsub') | Out-Null
    'LABMARKER-ROOT-7f3a' | Out-File (Join-Path $root 'labmarker.txt') -Encoding ascii
    'LABMARKER-SUB-9b1c' | Out-File (Join-Path $root 'labsub\labmarker.txt') -Encoding ascii
    '<%@ Page Language="C#" %><% Response.Write("LABMARKER-ASPX-4d2e path=" + Request.Path); %>' | Out-File (Join-Path $root 'labprobe.aspx') -Encoding ascii
    'LABMARKER-STATIC-HTML' | Out-File (Join-Path $root 'labstatic.html') -Encoding ascii
    Start-Sleep -Seconds 2

    $probes = @(
        '/labmarker.txt',
        '/LABMARKER.TXT',
        '/./labmarker.txt',
        '//labmarker.txt',
        '/labsub/../labmarker.txt',
        '/labsub/%2e%2e/labmarker.txt',
        '/%2e/labmarker.txt',
        '/labmarker%2etxt',
        '/labmarker.txt/',
        '/labmarker.txt/.',
        '/labmarker.txt%00.html',
        '/labmarker.txt;.html',
        '/labmarker.txt%3b.html',
        '/labmarker.txt::$DATA',
        '/labmarker.txt%3a%3a%24DATA',
        '\labmarker.txt',
        '/labsub\labmarker.txt',
        '/labsub%5clabmarker.txt',
        '/labmarker..txt',
        '/labmarker.txt.',
        '/labmarker.txt%20',
        '/labstatic.html',
        '/labstatic.html/extra',
        '/labprobe.aspx',
        '/labprobe.aspx/extra',
        '/labprobe.aspx%2fextra',
        '/LABPROBE.ASPX',
        '/labprobe.aspx;.html',
        '/labprobe.aspx%00.html',
        '/nonexistent-lab-404.txt',
        '/labsub/',
        '/labsub',
        '/..%c0%af/labmarker.txt',
        '/%c0%ae/labmarker.txt',
        '/labmarker.txt%2520',
        '/%252e/labmarker.txt'
    )
    foreach ($p in $probes) {
        $url = "http://localhost:$port$p"
        $resp = & curl.exe -s -i --path-as-is --max-time 30 $url 2>$null
        $text = ($resp -join "`n")
        $statusLine = ($resp | Select-Object -First 1)
        $marker = 'none'
        if ($text -match 'LABMARKER-ROOT') { $marker = 'ROOT' }
        elseif ($text -match 'LABMARKER-SUB') { $marker = 'SUB' }
        elseif ($text -match 'LABMARKER-ASPX') { $marker = 'ASPX' }
        elseif ($text -match 'LABMARKER-STATIC') { $marker = 'STATIC' }
        $server = ''
        if ($text -match '(?im)^Server:\s*(.+)$') { $server = $Matches[1].Trim() }
        $loc = ''
        if ($text -match '(?im)^Location:\s*(.+)$') { $loc = $Matches[1].Trim() }
        Log ("PROBE {0} -> {1} marker={2} server={3} location={4} len={5}" -f $p, $statusLine, $marker, $server, $loc, $text.Length)
    }

    # method / verb probes on own marker (benign)
    foreach ($m in 'HEAD','OPTIONS','TRACE','PUT','DELETE') {
        $resp = & curl.exe -s -i --max-time 30 -X $m "http://localhost:$port/labmarker.txt" 2>$null
        $statusLine = ($resp | Select-Object -First 1)
        Log ("METHOD {0} /labmarker.txt -> {1}" -f $m, $statusLine)
    }
    Log 'VERDICT: DONE (probe table above; differentials = any non-canonical path returning a marker, or handler confusion aspx<->static)'
} catch {
    Log "EXCEPTION: $($_.Exception.Message)"
    Log 'VERDICT: BLOCKED'
}
