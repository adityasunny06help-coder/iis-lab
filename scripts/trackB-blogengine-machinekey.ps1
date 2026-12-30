# OWN LAB ONLY. BlogEngine.NET 3.3.8 shipped machineKey hash-match check.
# Prints ONLY masked prefix + hash-match booleans. Full key values are never printed.
param([Parameter(Mandatory=$true)][string]$WebConfigPath)
$ErrorActionPreference = "Stop"

# SHA-256 (first 16 hex) of the shipped 3.3.8.0 keys, computed from repo tag e81ba742.
$shippedValHash = "4e2559a4ff89f962"   # validationKey, len 128, prefix D9F7
$shippedDecHash = "26843f8879350e89"   # decryptionKey, len 64,  prefix BDAA

function Get-KeyInfo([string]$path) {
  $text = Get-Content -Raw $path
  $text = [regex]::Replace($text, '<!--.*?-->', '', 'Singleline')
  $m = [regex]::Match($text, '<machineKey[^>]*>')
  if (-not $m.Success) { return $null }
  $info = @{}
  foreach ($attr in @("validationKey","decryptionKey")) {
    $mm = [regex]::Match($m.Value, $attr + '="([^"]*)"')
    if ($mm.Success) {
      $v = $mm.Groups[1].Value
      $sha = [System.BitConverter]::ToString(
        [System.Security.Cryptography.SHA256]::Create().ComputeHash([Text.Encoding]::UTF8.GetBytes($v))
      ).Replace("-","").ToLowerInvariant().Substring(0,16)
      $info[$attr] = @{ len = $v.Length; prefix = $v.Substring(0,[Math]::Min(4,$v.Length)); sha16 = $sha; auto = $v.Contains("AutoGenerate") }
    }
  }
  return $info
}

$info = Get-KeyInfo $WebConfigPath
if ($null -eq $info) { Write-Host "machineKey element: ABSENT (AutoGenerate default)"; exit 0 }
foreach ($attr in @("validationKey","decryptionKey")) {
  $i = $info[$attr]
  $expected = if ($attr -eq "validationKey") { $shippedValHash } else { $shippedDecHash }
  Write-Host "$attr len=$($i.len) prefix=$($i.prefix) autoGenerate=$($i.auto) hashMatchShipped=$($i.sha16 -eq $expected)"
}
Write-Host "POSITIVE (known-key): both hashMatchShipped=True on a fresh lab install = shipped key live, no rotation."
Write-Host "NEGATIVE control: rotate keys in lab Web.config, re-run: both must be False."
