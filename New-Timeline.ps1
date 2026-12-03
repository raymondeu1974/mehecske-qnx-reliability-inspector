#requires -Version 7.5
param(
    [string]$Jsonl = (Join-Path $PSScriptRoot 'v3/vm-evidence.jsonl'),
    [string]$Html = (Join-Path $PSScriptRoot 'timeline.html')
)
$ErrorActionPreference = 'Stop'
function Encode($Value) { [System.Net.WebUtility]::HtmlEncode([string]$Value) }
function Percentage($Value) {
    if ($null -eq $Value) { return 'Unavailable' }
    ([double]$Value).ToString('0.00', [cultureinfo]::InvariantCulture) + '%'
}
$seen = [Collections.Generic.HashSet[string]]::new()
$records = @(foreach ($line in Get-Content -LiteralPath $Jsonl) {
    if ([string]::IsNullOrWhiteSpace($line)) { continue }
    $event = ConvertFrom-Json -InputObject $line -DateKind String -AsHashtable
    if ($event.type -cne 'alert' -or
        $event.source -cnotin @('live', 'fixture') -or
        $event.state -cnotin @('OK', 'WARNING', 'CRITICAL') -or
        $event.previous -cnotin @('OK', 'WARNING', 'CRITICAL') -or
        ($event.state -ne 'CRITICAL' -and $event.previous -ne 'CRITICAL') -or
        $event.event_id -cnotmatch "^[0-9a-f]{32}-$($event.sample)$" -or
        $event.timestamp -notmatch '^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ$' -or
        !$seen.Add($event.event_id)) { throw "Invalid or duplicate evidence record: $line" }
    $event
})
if (!$records.Count) { throw 'The input has no evidence records.' }
$cards = foreach ($e in ($records | Sort-Object -Stable { $_.timestamp }, { $_.sample })) {
    $source = if ($e.source -eq 'live') { 'Live measurement' } else { 'Fixture simulation' }
    $state = Encode $e.state
    $time = Encode $e.timestamp
    @"
<li class="$state">
  <article>
    <div class="meta"><time datetime="$time">$time</time><span>$source · sample $($e.sample)</span></div>
    <h2>$(Encode $e.previous) → $state</h2>
    <p class="reason">$(Encode $e.reason)</p>
    <dl><div><dt>CPU</dt><dd>$(Percentage $e.cpu_pct)</dd></div><div><dt>/data free</dt><dd>$(Percentage $e.data_free_pct)</dd></div></dl>
    <details><summary>Record details</summary><p>Event ID <code>$(Encode $e.event_id)</code></p><p>CPU errno $(Encode $e.cpu_errno) · storage errno $(Encode $e.data_errno)</p></details>
  </article>
</li>
"@
}
$file = Encode (Split-Path -Leaf $Jsonl)
$hash = (Get-FileHash -LiteralPath $Jsonl).Hash.ToLowerInvariant()
$page = @"
<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Méhecske · Incident timeline</title>
<style>
:root{color-scheme:dark;--base:#10141b;--panel:#19222d;--ink:#eef3f8;--muted:#a9bcce;--line:#45566a;--accent:#f5ca75}
*{box-sizing:border-box}body{margin:0;background:var(--base);color:var(--ink);font:1rem/1.5 system-ui,sans-serif}
main{width:min(54rem,100%);margin:auto;padding:3rem clamp(1rem,5vw,3rem)}
header{border-bottom:1px solid var(--line);margin-bottom:2rem;padding-bottom:1.6rem}
.brand{color:var(--accent);font-weight:650}h1{font-size:clamp(2rem,6vw,4rem);line-height:1.05;margin:.4rem 0 1rem}
header p,.meta,dt,footer{color:var(--muted)}ol{list-style:none;padding:0 0 0 1.25rem;border-left:2px solid var(--line);margin-left:.5rem}
li{--status:#76ddb3;position:relative;margin:0 0 1rem}li.CRITICAL{--status:#ff9292}li.WARNING{--status:#f5ca75}
li::before{content:'';position:absolute;left:-1.67rem;top:1.35rem;width:.7rem;height:.7rem;border-radius:50%;background:var(--status)}
article{background:var(--panel);border:1px solid var(--line);border-radius:.7rem;padding:1rem 1.2rem}
.meta,dl{display:flex;flex-wrap:wrap;gap:.4rem 1.5rem}.meta,code,time{font-family:ui-monospace,monospace;font-size:.86rem}
h2{color:var(--status);margin:.5rem 0 0;font-size:1.4rem}.reason{margin:.25rem 0}dl{margin:.75rem 0}dd{margin:0;font-weight:650}
details{border-top:1px solid var(--line);padding-top:.6rem}summary{cursor:pointer}code{overflow-wrap:anywhere}
</style>
</head>
<body><main>
<header><div class="brand">Méhecske / QNX Reliability Inspector</div><h1>Incident timeline</h1>
<p>$($records.Count) persisted transitions from <code>$file</code>. Times are UTC. Each event marks entry to or exit from CRITICAL. Ties are ordered by sample number, then input order.</p></header>
<ol aria-label="Persisted critical transitions">
$($cards -join [Environment]::NewLine)
</ol>
<footer>JSONL SHA-256 <code>$hash</code></footer>
</main></body></html>
"@
Set-Content -LiteralPath $Html -Value $page -Encoding utf8
