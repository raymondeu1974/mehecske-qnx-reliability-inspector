#requires -Version 7.5
param(
    [Parameter(Mandatory)][string]$Target,
    [Parameter(Mandatory)][string]$Sdp,
    [switch]$OpenTimeline
)
$ErrorActionPreference = 'Stop'
if ($Target -notmatch '^[A-Za-z0-9.-]+:[0-9]+$') { throw 'Expected host:port.' }
$env:QNX_HOST = Join-Path $Sdp 'host/win64/x86_64'
$env:QNX_TARGET = Join-Path $Sdp 'target/qnx'
$debugger = Join-Path $env:QNX_HOST 'usr/bin/ntox86_64-gdb.exe'
if (!(Test-Path -LiteralPath $debugger)) { throw "QNX debugger missing: $debugger" }
$clock = [Diagnostics.Stopwatch]::StartNew()
$runDir = Join-Path $PSScriptRoot ('runs/' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $runDir -Force | Out-Null
$log = Join-Path $runDir 'capture.log'

function Wait-Until([int]$Second) {
    $remaining = $Second * 1000 - $clock.ElapsedMilliseconds
    if ($remaining -gt 0) { Start-Sleep -Milliseconds $remaining }
}

function Invoke-Guest([string]$Binary, [string]$Options) {
    $remote = '/tmp/mehecske-demo-' + [guid]::NewGuid().ToString('N')
    $shell = 'run -c ''p=REMOTE; d=$p-evidence; trap "rm -f $p; rm -rf $d" EXIT; umask 077; uname -a; "$p" --evidence-dir "$d" --evidence-bytes 2048 OPTIONS; code=$?; echo APP_EXIT=$code; if test -f "$d/evidence.jsonl"; then while IFS= read -r line; do echo "EVIDENCE=$line"; done < "$d/evidence.jsonl"; fi; rm -f "$p" && rm -rf "$d" && test ! -e "$p" && test ! -e "$d" && echo CLEANED'''.Replace('REMOTE', $remote).Replace('OPTIONS', $Options)
    Add-Content -LiteralPath $log -Value "[$Binary $Options]"
    $lines = @(& $debugger -nx -batch "./$Binary" -ex "target qnx $Target" -ex "upload ./$Binary $remote" -ex 'set nto-executable /bin/sh' -ex $shell 2>&1 | ForEach-Object {
        $line = "$_".TrimEnd()
        Add-Content -LiteralPath $log -Value $line
        if ($line -match '^QNX ') { Write-Host $line }
        if ($line.StartsWith('{')) {
            $e = ConvertFrom-Json -InputObject $line -DateKind String
            if ($e.type -eq 'sample') {
                Write-Host ('  {0}  #{1}  {2,-8}  CPU {3:F2}%  /data free {4:F2}%' -f $e.source, $e.sample, $e.state, $e.cpu_pct, $e.data_free_pct)
            }
        }
        $line
    })
    $debuggerExit = $LASTEXITCODE
    if ($lines -cnotcontains 'CLEANED') {
        $cleanup = "run -c 'rm -f $remote && rm -rf $remote-evidence && test ! -e $remote && test ! -e $remote-evidence && echo CLEANED'"
        & $debugger -nx -batch -ex "target qnx $Target" -ex 'set nto-executable /bin/sh' -ex $cleanup 2>&1 |
            ForEach-Object { Add-Content -LiteralPath $log -Value "$_" }
        throw "Guest run did not confirm cleanup. See $log"
    }
    if ($debuggerExit -ne 0 -or $lines -cnotcontains 'APP_EXIT=0' -or
        !($lines -match '^QNX .+ 8\.0\.0 .* x86_64$')) { throw "Guest verification failed. See $log" }

    $records = @($lines | Where-Object { $_.StartsWith('EVIDENCE=') } | ForEach-Object { $_.Substring(9) })
    $alerts = @($lines | Where-Object { $_ -match '^\{"type":"alert"' })
    foreach ($record in $records) {
        if ($alerts -cnotcontains $record) { throw 'Persisted event differs from stdout.' }
    }
    @{
        Records = $records
        Events = @($lines | Where-Object { $_.StartsWith('{') } | ForEach-Object { ConvertFrom-Json -InputObject $_ -DateKind String })
    }
}

Write-Host 'Méhecske | QNX Reliability Inspector'
Write-Host 'Native QNX readings and a controlled storage threshold test.'
Push-Location (Join-Path $PSScriptRoot 'v3')
try {
    Wait-Until 7
    Write-Host 'LIVE | read CPU and /data on the QNX target'
    $live = Invoke-Guest 'inspector-v3' '--count 2'
    $liveSamples = @($live.Events | Where-Object type -eq 'sample')
    if ($liveSamples.Count -ne 2 -or @($liveSamples | Where-Object {
        $_.source -ne 'live' -or $_.cpu_errno -or $_.data_errno -or
        $null -eq $_.cpu_pct -or $null -eq $_.data_free_pct
    }).Count) { throw 'Expected two complete live samples.' }

    Wait-Until 18
    Write-Host 'FIXTURE | low free space is simulated; the guest disk is not filled'
    $fixture = Invoke-Guest 'inspector-v3-fixtures' '--count 6 --interval-ms 5000 --cpu-warning 98 --cpu-critical 99'
} finally {
    Pop-Location
}
$samples = @($fixture.Events | Where-Object type -eq 'sample')
$alerts = @($fixture.Events | Where-Object type -eq 'alert')
if (($samples.state -join ',') -cne 'OK,OK,OK,OK,CRITICAL,OK' -or
    @($samples | Where-Object source -ne 'fixture').Count -ne 0 -or
    $alerts.Count -ne 2 -or $fixture.Records.Count -ne 2 -or
    $alerts[0].previous -cne 'OK' -or $alerts[0].reason -cne 'data_threshold' -or
    $alerts[0].data_free_pct -ne 4.99 -or $alerts[1].previous -cne 'CRITICAL' -or
    $alerts[1].data_free_pct -ne 15 -or $alerts[1].reason -cne 'within_limits' -or
    $fixture.Records[0] -ceq $fixture.Records[1]) { throw "Unexpected fixture sequence. See $log" }

$jsonl = Join-Path $runDir 'demo-evidence.jsonl'
$html = Join-Path $runDir 'timeline.html'
Set-Content -LiteralPath $jsonl -Value $fixture.Records -Encoding utf8
& (Join-Path $PSScriptRoot 'New-Timeline.ps1') -Jsonl $jsonl -Html $html
Write-Host 'PASS | both saved records match the QNX stdout alerts. Guest files removed.'
Write-Host "Timeline: $html"
if ($OpenTimeline) { Start-Process -FilePath $html }
Wait-Until 75
$elapsed = [Math]::Round($clock.Elapsed.TotalSeconds, 1)
Add-Content -LiteralPath $log -Value "PASS | elapsed $elapsed s"
Write-Host "Rehearsal complete in $elapsed seconds."
