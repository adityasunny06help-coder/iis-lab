# OWN LAB ONLY. Umbraco 17.9.0 Delivery API Public Access sibling check.
# Setup in lab: parent page P protected (Public Access, member group A), child C under P with
# unique marker text; public sibling page with its own marker. Delivery API enabled, public access on.
param(
  [Parameter(Mandatory=$true)][string]$BaseUrl,       # e.g. http://localhost:5000
  [string]$ProtectedChildPath = "/protected/child",   # route of protected descendant
  [string]$PublicPath = "/",                          # route of a public page (negative control)
  [string]$Marker = "TRACKB-PROTECTED-MARKER"
)
$ErrorActionPreference = "Stop"
function Probe([string]$label, [string]$url) {
  try {
    $r = Invoke-WebRequest -Uri $url -UseBasicParsing -SkipHttpErrorCheck
    Write-Host "$label status=$($r.StatusCode) markerPresent=$($r.Content.Contains($Marker))"
  } catch { Write-Host "$label error=$($_.Exception.Message)" }
}
# Anonymous (no member token) probes:
Probe "POSITIVE by-route protected child " "$BaseUrl/umbraco/delivery/api/v2/content/item$ProtectedChildPath"
Probe "POSITIVE query fetch descendants  " "$BaseUrl/umbraco/delivery/api/v2/content?fetch=descendants:$ProtectedChildPath"
Probe "NEGATIVE by-route public page     " "$BaseUrl/umbraco/delivery/api/v2/content/item$PublicPath"
Write-Host "Also test in lab: (1) move a public page UNDER the protected parent, re-probe query;"
Write-Host "(2) add protection to ancestor AFTER child was indexed, re-probe; (3) expand=properties[author] picker to protected item."
Write-Host "PROVE: any anonymous 200 containing the protected marker. KILL: 401/403/404 or marker absent everywhere, public control 200."
