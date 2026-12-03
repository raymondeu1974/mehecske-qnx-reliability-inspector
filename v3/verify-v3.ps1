[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Target,
    [Parameter(Mandatory)][string]$Sdp,
    [string]$Log = (Join-Path $PSScriptRoot 'vm-test.local.log')
)

$ErrorActionPreference = 'Stop'
if ($Target -notmatch '^[A-Za-z0-9.-]+:[0-9]+$') { throw 'Expected target host:port.' }
$env:QNX_HOST = Join-Path $Sdp 'host/win64/x86_64'
$env:QNX_TARGET = Join-Path $Sdp 'target/qnx'
$debugger = Join-Path $env:QNX_HOST 'usr/bin/ntox86_64-gdb.exe'
if (!(Test-Path -LiteralPath $debugger)) { throw "QNX debugger missing: $debugger" }
$Log = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Log)
Set-Content -LiteralPath $Log -Encoding utf8 -Value "QNX VM verification via qconn | $Target | $([DateTime]::UtcNow.ToString('u'))"

function Log-Line($Line) {
    Add-Content -LiteralPath $Log -Encoding utf8 -Value $Line
    Write-Host $Line
}

function Assert-True($Condition, [string]$Message) {
    if (!$Condition) { throw $Message }
}

function Invoke-Case([string]$Name, [string]$Binary, [string]$Command, [int]$ExitCode) {
    Log-Line "`n[$Name]"
    $remote = '/tmp/mehecske-v3-' + [guid]::NewGuid().ToString('N')
    $directory = "$remote-evidence"
    $commandText = $Command.Replace('EVIDENCE', '"$d"').Replace('PROGRAM', '"$p" --evidence-dir "$d"')
    $shell = 'run -c ''p=REMOTE; d=$p-evidence; trap "rm -f $p; rm -rf $d" EXIT; umask 077; uname -a; COMMAND; code=$?; echo APP_EXIT=$code; for file in "$d"/evidence.previous.jsonl "$d"/evidence.jsonl; do if test ! -L "$d" && test -f "$file"; then echo BYTES=$(wc -c < "$file"); while IFS= read -r line; do echo "EVIDENCE=$line"; done < "$file"; fi; done; rm -f "$p" && rm -rf "$d" && test ! -e "$p" && test ! -e "$d" && echo CLEANED'''.
        Replace('REMOTE', $remote).Replace('COMMAND', $commandText)
    # GDB diagnostics are recorded alongside output. APP_EXIT comes from the guest shell.
    $raw = & $debugger -nx -batch "./$Binary" -ex "target qnx $Target" -ex "upload ./$Binary $remote" -ex 'set nto-executable /bin/sh' -ex $shell 2>&1
    $debuggerExit = $LASTEXITCODE
    $lines = @($raw | ForEach-Object { "$_".TrimEnd() })
    $lines | ForEach-Object { Log-Line $_ }
    if ($lines -cnotcontains 'CLEANED') {
        $cleanup = "run -c 'rm -f $remote && rm -rf $directory && test ! -e $remote && test ! -e $directory && echo CLEANED'"
        & $debugger -nx -batch -ex "target qnx $Target" -ex 'set nto-executable /bin/sh' -ex $cleanup 2>&1 |
            ForEach-Object { Log-Line "$_" }
        throw 'Guest command did not finish normally. See the fallback cleanup output.'
    }
    Assert-True ($debuggerExit -eq 0) "GDB exited $debuggerExit"
    Assert-True ($lines -ccontains "APP_EXIT=$ExitCode") "Expected guest exit $ExitCode"
    Assert-True ([bool]($lines -match '^QNX \S+ 8\.0\.0 .* x86_64$')) 'Unexpected guest identity'
    $events = @($lines | Where-Object { $_.StartsWith('{') } | ForEach-Object {
        Assert-True ($_ -match '"timestamp":"[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z"') 'Invalid UTC timestamp'
        $_ | ConvertFrom-Json -ErrorAction Stop
    })
    $records = @($lines | Where-Object { $_.StartsWith('EVIDENCE=') } | ForEach-Object { $_.Substring(9) })
    $alerts = @($lines | Where-Object { $_ -match '^\{"type":"alert"' })
    foreach ($record in $records) {
        Assert-True ($alerts -ccontains $record) 'Evidence differs from stdout alert'
    }
    return @{
        Events = $events
        Records = @($records | ForEach-Object { $_ | ConvertFrom-Json -ErrorAction Stop })
        Sizes = @($lines | Where-Object { $_ -match '^BYTES=\s*\d+' } | ForEach-Object { [int]$_.Substring(6) })
        Lines = $lines
    }
}

function Assert-Live($Events, $Count) {
    $samples = @($Events | Where-Object type -eq 'sample')
    Assert-True ($samples.Count -eq $Count) 'Wrong live sample count'
    for ($i = 0; $i -lt $Count; ++$i) {
        $s = $samples[$i]
        Assert-True ($s.sample -eq ($i+1) -and $s.source -ceq 'live' -and
            $s.cpu_errno -eq 0 -and $s.data_errno -eq 0 -and
            $null -ne $s.cpu_pct -and $s.cpu_pct -ge 0 -and $s.cpu_pct -le 100 -and
            $null -ne $s.data_free_pct -and $s.data_free_pct -ge 0 -and $s.data_free_pct -le 100) 'Invalid live reading'
    }
}

function Assert-Transitions($Run, [string]$Expected) {
    $samples = @($Run.Events | Where-Object type -eq 'sample')
    $alerts = @($Run.Events | Where-Object type -eq 'alert')
    $changed = @(for ($i = 1; $i -lt $samples.Count; ++$i) {
        if ($samples[$i].state -cne $samples[$i-1].state) { $samples[$i].sample }
    })
    Assert-True (($alerts.sample -join ',') -ceq ($changed -join ',')) 'Alerts do not match state changes'
    Assert-True (($Run.Records.sample -join ',') -ceq $Expected) 'Unexpected retained evidence'
    $ids = @($alerts | ForEach-Object {
        Assert-True ($_.event_id -cmatch ("^[0-9a-f]{32}-" + $_.sample + '$')) 'Invalid event ID'
        $current = $samples[$_.sample-1]
        $previous = $samples[$_.sample-2]
        Assert-True ($_.previous -ceq $previous.state) 'Invalid preceding state'
        foreach ($field in 'timestamp','source','state','reason','cpu_pct','data_free_pct','cpu_errno','data_errno') {
            Assert-True ($_.$field -ceq $current.$field) "Alert differs from sample in $field"
        }
        $_.event_id
    })
    Assert-True (@($ids | Select-Object -Unique).Count -eq $ids.Count) 'Duplicate event ID'
}

Push-Location $PSScriptRoot
try {
    $live = Invoke-Case 'live idle CPU and /data' 'inspector-v3' 'PROGRAM --count 3' 0
    Assert-Live $live.Events 3
    Assert-Transitions $live ''
    Log-Line 'PASS'

    $loaded = Invoke-Case 'live critical CPU transition and recovery' 'inspector-v3' '(sleep 2; SECONDS=0; while ((SECONDS < 3)); do :; done) & load=$!; PROGRAM --count 7 --cpu-warning 10 --cpu-critical 30; result=$?; wait $load; (exit $result)' 0
    Assert-Live $loaded.Events 7
    $samples = @($loaded.Events | Where-Object type -eq 'sample')
    Assert-True ($samples[0].state -ceq 'OK' -and $samples[-1].state -ceq 'OK') 'Expected idle baseline and recovery'
    $criticalAlerts = @($loaded.Events | Where-Object { $_.type -ceq 'alert' -and ($_.state -ceq 'CRITICAL' -or $_.previous -ceq 'CRITICAL') })
    Assert-True ($criticalAlerts.Count -eq 2 -and $criticalAlerts[0].reason -ceq 'cpu_threshold') 'Expected live CPU incident'
    Assert-Transitions $loaded ($criticalAlerts.sample -join ',')
    Log-Line 'PASS'

    $fixture = Invoke-Case 'fixtures for high CPU, low space, measurement errors, and recovery' 'inspector-v3-fixtures' 'PROGRAM --interval-ms 10' 2
    $samples = @($fixture.Events | Where-Object type -eq 'sample')
    Assert-True (($samples.state -join ',') -ceq 'OK,WARNING,CRITICAL,OK,CRITICAL,OK,OK,CRITICAL,CRITICAL,OK') 'Unexpected fixture states'
    Assert-Transitions $fixture '3,4,5,6,8,10'
    Assert-True ($fixture.Records[0].cpu_pct -eq 95 -and $fixture.Records[0].reason -ceq 'cpu_threshold') 'CPU boundary differs'
    Assert-True ($fixture.Records[2].data_free_pct -eq 4.99 -and $fixture.Records[2].reason -ceq 'data_threshold') 'Low-space value differs'
    Assert-True ($null -eq $fixture.Records[4].cpu_pct -and $null -eq $fixture.Records[4].data_free_pct -and
        $fixture.Records[4].cpu_errno -gt 0 -and $fixture.Records[4].data_errno -gt 0 -and
        $fixture.Records[4].reason -ceq 'cpu_and_data_unavailable' -and $null -eq $samples[8].cpu_pct -and
        $fixture.Records[5].reason -ceq 'within_limits') 'Missing error or recovery evidence'
    Log-Line 'PASS'

    $rotation = Invoke-Case 'bounded rotation at 512 bytes per file' 'inspector-v3-fixtures' 'PROGRAM --interval-ms 10 --evidence-bytes 512' 2
    Assert-Transitions $rotation '8,10'
    Assert-True ($rotation.Sizes.Count -eq 2 -and @($rotation.Sizes | Where-Object { $_ -le 0 -or $_ -gt 512 }).Count -eq 0) 'Invalid file sizes'
    Log-Line 'PASS'

    $baseline = Invoke-Case 'initial and repeated critical state' 'inspector-v3-fixtures' 'PROGRAM --interval-ms 10 --count 2 --cpu-warning 5 --cpu-critical 10' 0
    Assert-Transitions $baseline ''
    Assert-True (($baseline.Events.state -join ',') -ceq 'CRITICAL,CRITICAL' -and $baseline.Sizes[0] -eq 0) 'Initial critical state wrote evidence'
    Log-Line 'PASS'

    $unsafe = Invoke-Case 'reject symbolic-link log directory' 'inspector-v3-fixtures' 'ln -s /tmp EVIDENCE && PROGRAM --count 1' 2
    Assert-True ($unsafe.Events.Count -eq 0 -and [bool]($unsafe.Lines -match 'initialize evidence')) 'Unsafe directory was not rejected'
    Log-Line 'PASS'

    $repair = Invoke-Case 'restart repairs a partial final record' 'inspector-v3-fixtures' 'PROGRAM --interval-ms 10 --count 3 && printf "{partial" >> "$d/evidence.jsonl" && PROGRAM --interval-ms 10 --count 1' 0
    Assert-True (($repair.Records.sample -join ',') -ceq '3' -and @($repair.Events | Where-Object type -eq 'sample').Count -eq 4) 'Restart lost a complete record or a sample'
    Log-Line 'PASS'

    $locked = Invoke-Case 'reject concurrent writer' 'inspector-v3' 'PROGRAM --count 3 & writer=$!; sleep 1; PROGRAM --count 1; echo SECOND_EXIT=$?; wait $writer' 0
    Assert-Live $locked.Events 3
    Assert-True ($locked.Lines -ccontains 'SECOND_EXIT=2' -and [bool]($locked.Lines -match 'initialize evidence')) 'A second process obtained the writer lock'
    Log-Line 'PASS'

    Log-Line "8/8 cases passed."
}
catch {
    Log-Line "FAIL: $_"
    throw
}
finally {
    Pop-Location
}
