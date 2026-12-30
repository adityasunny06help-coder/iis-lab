# OWN LAB ONLY. mojoPortal 4.2.1 site-logo SVG upload sanitization check.
# Harmless marker SVG: sets document.title only. Operator uploads it via Admin > Site Settings
# logo upload in the LAB, then passes the resulting logo URL here.
param([string]$LogoUrl = "")
$ErrorActionPreference = "Stop"
$marker = "TRACKB-MARKER"
$svg = "<svg xmlns=`"http://www.w3.org/2000/svg`" width=`"10`" height=`"10`"><script>document.title='$marker'</script><rect width=`"10`" height=`"10`" fill=`"red`"/></svg>"
$tmp = Join-Path $env:TEMP "trackb-marker-logo.svg"
Set-Content -Path $tmp -Value $svg -Encoding UTF8
Write-Host "Marker SVG written: $tmp"
Write-Host "Step 1 (lab, site-admin): upload it as site logo. Step 2: re-run with -LogoUrl <served logo URL>."
if ($LogoUrl) {
  $resp = Invoke-WebRequest -Uri $LogoUrl -UseBasicParsing
  Write-Host "status=$($resp.StatusCode) contentType=$($resp.Headers['Content-Type']) csp=$($resp.Headers['Content-Security-Policy']) disposition=$($resp.Headers['Content-Disposition'])"
  Write-Host "scriptSurvives=$($resp.Content.Contains('<script')) markerPresent=$($resp.Content.Contains($marker))"
  Write-Host "PROVE: script survives + served as image/svg+xml without CSP/sandbox -> direct navigation executes in site origin."
  Write-Host "KILL: script stripped on upload, or served with Content-Security-Policy: sandbox / attachment."
  Write-Host "NEGATIVE control: same marker as .png-named file must be rejected or inert; FileManager-uploaded SVG is sanitized (prior audit) - compare."
}
