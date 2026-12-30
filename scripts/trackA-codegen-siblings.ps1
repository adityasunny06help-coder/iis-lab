# Track A candidate (LAB ONLY, own site, harmless markers): dynamic-compilation
# codegen siblings on PATCHED build (System.Web.dll 4.8.9366.0 expected).
# Surfaces: C# .aspx (#line), VB .aspx (#ExternalSource), .ashx, .asmx,
# Global.asax, App_Code, .svc (if WCF HTTP activation present/enableable).
# Question per surface: does URL/filename marker text ever appear in generated
# source OUTSIDE a string literal / pragma filename? No code-exec payload is
# sent; markers are inert text. Positive control = canonical request compiles
# and marker is found inside quoted pragma/literal. Negative control =
# nonexistent marker file must 404 and produce no generated source.
# Output: out\trackA-codegen-siblings.txt
$ErrorActionPreference = 'Continue'
$OutDir = Join-Path (Get-Location) 'out'; New-Item -ItemType Directory -Force $OutDir | Out-Null
$LogFile = Join-Path $OutDir 'trackA-codegen-siblings.txt'
function Log($m){ $l="[{0}] {1}" -f (Get-Date -Format 'HH:mm:ss'),$m; Write-Host $l; Add-Content $LogFile $l -Encoding utf8 }
$Marker = 'TRACKAMARKER7F3A'; $NegMarker = 'TRACKANEGMARKER9B1C'
$Root = 'C:\lab-trackA\codegen-site'; $TempAsp = 'C:\lab-trackA\tempaspnet'; $Port = 18081
function Raw-Get($path){
  try {
    $tcp = New-Object Net.Sockets.TcpClient; $tcp.Connect('127.0.0.1',$Port)
    $s = $tcp.GetStream(); $req = "GET $path HTTP/1.1`r`nHost: 127.0.0.1:$Port`r`nConnection: close`r`n`r`n"
    $b = [Text.Encoding]::ASCII.GetBytes($req); $s.Write($b,0,$b.Length)
    $buf = New-Object byte[] 65536; $ms = New-Object IO.MemoryStream
    while(($n=$s.Read($buf,0,$buf.Length)) -gt 0){ $ms.Write($buf,0,$n) }
    $tcp.Close(); $t = [Text.Encoding]::UTF8.GetString($ms.ToArray())
    $status = if($t -match '^HTTP/1\.[01] (\d+)'){$Matches[1]}else{'ERR'}
    return @{Status=$status; Body=$t}
  } catch { return @{Status='EXC'; Body=$_.Exception.Message} }
}
try {
  Log '=== TrackA codegen siblings (patched-build patch-escape check) ==='
  $cv = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion'
  Log "OS build: $($cv.CurrentBuild).$($cv.UBR) (105519 fixed Server2025 = 26100.34034)"
  foreach($d in @('C:\Windows\Microsoft.NET\Framework64\v4.0.30319\System.Web.dll','C:\Windows\Microsoft.NET\Framework64\v4.0.30319\System.dll','C:\Windows\Microsoft.NET\Framework64\v4.0.30319\System.ServiceModel.Activation.dll')){
    if(Test-Path $d){ Log "$([IO.Path]::GetFileName($d)) FileVersion=$((Get-Item $d).VersionInfo.FileVersion)" } else { Log "$d MISSING" } }
  $opt = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\.NETFramework\AppContext' -ErrorAction SilentlyContinue
  Log "DoNotSanitizeCodeDomPragmaFileName switch present: $($null -ne $opt -and $null -ne $opt.'Switch.System.CodeDom.Compiler.DoNotSanitizeCodeDomPragmaFileName')"
  $features = @('IIS-WebServerRole','IIS-WebServer','IIS-CommonHttpFeatures','IIS-StaticContent','IIS-DefaultDocument','IIS-HttpErrors','IIS-RequestFiltering','IIS-NetFxExtensibility45','IIS-ISAPIExtensions','IIS-ISAPIFilter','IIS-ASPNET45','IIS-ApplicationDevelopment','IIS-Security')
  foreach($f in $features){ try{ Enable-WindowsOptionalFeature -Online -FeatureName $f -All -NoRestart -ErrorAction Stop | Out-Null }catch{ Log "feature FAILED $f" } }
  # WCF activation is optional for .svc surface; failure = SKIP that surface, not BLOCKED
  $wcf = $false
  foreach($f in @('WCF-Services45','WCF-HTTP-Activation45')){ try{ Enable-WindowsOptionalFeature -Online -FeatureName $f -All -NoRestart -ErrorAction Stop | Out-Null; $wcf=$true }catch{ Log "WCF feature unavailable $f (svc surface may SKIP)" } }
  if((Get-Service W3SVC).Status -ne 'Running'){ Start-Service W3SVC }
  Import-Module WebAdministration
  if(Get-Website -Name 'trackA-codegen' -ErrorAction SilentlyContinue){ Remove-Website -Name 'trackA-codegen' }
  if(Test-Path $Root){ Remove-Item $Root -Recurse -Force }; if(Test-Path $TempAsp){ Remove-Item $TempAsp -Recurse -Force }
  New-Item -ItemType Directory -Force $Root,$TempAsp,(Join-Path $Root 'App_Code') | Out-Null
  # grant app pool identity write to temp compilation dir
  & icacls $TempAsp /grant 'IIS_IUSRS:(OI)(CI)M' /T | Out-Null; & icacls $Root /grant 'IIS_IUSRS:(OI)(CI)RX' /T | Out-Null
  $webcfg = @"
<?xml version="1.0"?><configuration><system.web>
<compilation debug="true" targetFramework="4.8" tempDirectory="$TempAsp" />
<httpRuntime targetFramework="4.8" />
</system.web></configuration>
"@
  Set-Content (Join-Path $Root 'web.config') $webcfg -Encoding ascii
  Set-Content (Join-Path $Root "cs$Marker.aspx") "<%@ Page Language=`"C#`" %><% Response.Write(`"OK-CS-$Marker`"); %>" -Encoding ascii
  Set-Content (Join-Path $Root "vb$Marker.aspx") "<%@ Page Language=`"VB`" %><% Response.Write(`"OK-VB-$Marker`") %>" -Encoding ascii
  Set-Content (Join-Path $Root "handler$Marker.ashx") "<%@ WebHandler Language=`"C#`" Class=`"TrackAHandler`" %>`nusing System.Web; public class TrackAHandler : IHttpHandler { public bool IsReusable{get{return true;}} public void ProcessRequest(HttpContext c){ c.Response.Write(`"OK-ASHX-$Marker`"); } }" -Encoding ascii
  Set-Content (Join-Path $Root "service$Marker.asmx") "<%@ WebService Language=`"C#`" Class=`"TrackAAsm`" %>`nusing System.Web.Services; [WebService(Namespace=`"http://lab.local/`")] public class TrackAAsm : WebService { [WebMethod] public string Ping(){ return `"OK-ASMX-$Marker`"; } }" -Encoding ascii
  Set-Content (Join-Path $Root 'Global.asax') "<%@ Application Language=`"C#`" %><script runat=`"server`">void Application_Start(object s, System.EventArgs e){}</script>" -Encoding ascii
  Set-Content (Join-Path $Root "App_Code\Helper$Marker.cs") "public static class Helper$Marker { public static string V = `"$Marker`"; }" -Encoding ascii
  $svc = @"
<%@ ServiceHost Language="C#" Debug="true" Service="TrackASvc" %>
<script runat="server">
using System.ServiceModel;
[ServiceContract] public interface ITrackASvc { [OperationContract] string Ping(); }
public class TrackASvc : ITrackASvc { public string Ping(){ return "OK-SVC-$Marker"; } }
</script>
"@
  Set-Content (Join-Path $Root "svc$Marker.svc") $svc -Encoding ascii
  if(Get-ChildItem IIS:\AppPools | Where-Object { $_.Name -eq 'trackA-pool' }){ Remove-WebAppPool -Name 'trackA-pool' }
  New-WebAppPool -Name 'trackA-pool' | Out-Null
  Set-ItemProperty 'IIS:\AppPools\trackA-pool' -Name managedRuntimeVersion -Value 'v4.0'
  Set-ItemProperty 'IIS:\AppPools\trackA-pool' -Name managedPipelineMode -Value 'Integrated'
  Log "app pool trackA-pool exists: $([bool](Get-ChildItem IIS:\AppPools | Where-Object { $_.Name -eq 'trackA-pool' }))" 
  New-Website -Name 'trackA-codegen' -Port $Port -PhysicalPath $Root -ApplicationPool 'trackA-pool' | Out-Null
  Start-Website -Name 'trackA-codegen'; Start-Sleep -Seconds 3
  $start = Get-Date
  # positive controls (canonical) + variant paths carrying inert marker text only
  $probes = @(
    "/cs$Marker.aspx","/vb$Marker.aspx","/handler$Marker.ashx","/service$Marker.asmx",
    "/svc$Marker.svc","/svc$Marker.svc?wsdl",
    "/(S(trackalab))/cs$Marker.aspx","/(S(trackalab))/vb$Marker.aspx",
    "/cs$Marker.aspx/%E2%80%A8$Marker","/vb$Marker.aspx/%E2%80%A8$Marker",
    "/handler$Marker.ashx/%E2%80%A8$Marker","/service$Marker.asmx/%E2%80%A8$Marker",
    "/nonexistent$NegMarker.aspx"
  )
  foreach($p in $probes){ $r = Raw-Get $p; $hit = if($r.Body -match 'OK-(CS|VB|ASHX|ASMX|SVC)'){$Matches[0]}else{'none'}
    if($p -match 'svc' -and $r.Status -ne '200'){ $flat=($r.Body -replace '\s+',' '); Log "SVC-DIAG $p first900: $($flat.Substring(0,[Math]::Min(900,$flat.Length)))" }
    Log ("PROBE {0} -> HTTP {1} markerHit={2} len={3}" -f $p,$r.Status,$hit,$r.Body.Length) }
  Start-Sleep -Seconds 2
  # inspect generated source: marker inside quoted pragma/literal vs outside
  $genDirs = @($TempAsp,'C:\Windows\Microsoft.NET\Framework64\v4.0.30319\Temporary ASP.NET Files','C:\Windows\Microsoft.NET\Framework\v4.0.30319\Temporary ASP.NET Files')
  $outside = 0; $inside = 0; $files = 0
  foreach($d in $genDirs){ if(-not (Test-Path $d)){ continue }
    Get-ChildItem $d -Recurse -Include *.cs,*.vb -ErrorAction SilentlyContinue | Where-Object { $_.LastWriteTime -ge $start.AddMinutes(-2) } | ForEach-Object {
      $files++; foreach($line in (Get-Content $_.FullName -ErrorAction SilentlyContinue)){
        if($line -cmatch [regex]::Escape($Marker)){
          # inside = marker within a quoted string on a pragma line or string-literal line
          Log "PRAGMA-LINE $($_.Name): $($line.Trim())"; if($line -match '^\s*(#line|#ExternalSource)' -and $line -match ('"[^"]*' + [regex]::Escape($Marker) + '[^"]*"')){ $inside++ }
          elseif($line -match ('"[^"]*' + [regex]::Escape($Marker) + '[^"]*"')){ $inside++ }
          else { $outside++; Log "OUTSIDE-LITERAL candidate in $($_.FullName): $($line.Trim())" }
        }
        if($line -match [regex]::Escape($NegMarker)){ Log "NEGATIVE-CONTROL FAILURE: neg marker in generated source $($_.FullName)" }
      } } }
  Log "Generated source files inspected: $files markerInsideLiteralOrPragma=$inside markerOutside=$outside"
  Log "WCF activation attempted: $wcf (svc probe status above decides svc surface: 200/wsdl=compiled, 404/500.21=SKIP-not-evidence)"
  if($outside -gt 0){ Log 'VERDICT: CANDIDATE-PRIMITIVE (marker outside literal in generated source - coordinator to verify manually, NOT verified RCE)' }
  elseif($inside -gt 0){ Log 'VERDICT: NO-PRIMITIVE on tested surfaces (positive control compiled, marker only inside quoted pragma/literal; patched sanitizer/path-check holding)' }
  else { Log 'VERDICT: INCONCLUSIVE (no generated source found - check tempDirectory/debug/AppPool perms before concluding)' }
} catch { Log "EXCEPTION: $($_.Exception.Message)"; Log 'VERDICT: BLOCKED' }
