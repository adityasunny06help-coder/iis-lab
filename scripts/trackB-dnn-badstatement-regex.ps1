# OWN LAB ONLY. DNN 10.5.0 PortalSecurity BadStatementExpression \b sibling check.
# Filter-semantics marker only. This does NOT prove SQL injection (quote-doubling still applies).
$ErrorActionPreference = "Stop"

# Exact C# non-verbatim string semantics: "\b" in a regular C# string is U+0008 BACKSPACE.
$bad = ";|--" + [char]8 + "create" + [char]8 + "|" + [char]8 + "drop" + [char]8 + "|" + [char]8 + "select" + [char]8 +
       "|" + [char]8 + "insert" + [char]8 + "|" + [char]8 + "delete" + [char]8 + "|" + [char]8 + "update" + [char]8 +
       "|" + [char]8 + "union" + [char]8 + "|sp_|xp_|" + [char]8 + "exec" + [char]8 + "|" + [char]8 + "execute" + [char]8 +
       "|/\*.*\*/|" + [char]8 + "declare" + [char]8 + "|" + [char]8 + "waitfor" + [char]8 + "|%|&"
$rx = [regex]::new($bad, 'IgnoreCase')
function Format-RemoveSQL([string]$s) { return $rx.Replace($s, " ").Replace("'", "''") }

$tests = @(
  @("POSITIVE keyword survives", "x UNION SELECT y"),
  @("POSITIVE exec survives",    "exec xp_cmdshell"),
  @("NEGATIVE semicolon removed","a;b"),
  @("NEGATIVE quote doubled",    "o'brien"),
  @("CONTROL sp_ removed",       "sp_help")
)
foreach ($t in $tests) { Write-Host "$($t[0]): in=[$($t[1])] out=[$(Format-RemoveSQL $t[1])]" }
Write-Host "Expected: UNION/SELECT/exec survive (word-boundary alternatives dead); ; and sp_ removed; ' doubled."
Write-Host "Lab follow-up: call MemberDirectory AdvancedSearch with searchTerm containing UNION SELECT marker;"
Write-Host "a normal empty result = no SQLi (expected, quote-doubling holds). Any SQL error/data = escalate."
