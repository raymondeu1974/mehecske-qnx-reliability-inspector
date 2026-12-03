# Méhecske · 75-second recording storyboard

Start recording the PowerShell window and run `pwsh -NoProfile -File ./Invoke-Demo.ps1 -Sdp $sdp -Target $target -OpenTimeline`. Keep the QNX guest console available for the native target shot. Capture the terminal content and the timeline, and use your own narration. Timings are approximate until the timeline opens.

| Time | Picture | English narration |
| --- | --- | --- |
| 00:00–00:07 | Start the command and hold on the project title. | “When an embedded target enters a critical state, the engineering team needs to know what triggered it and whether the system recovered.” |
| 00:07–00:18 | Show the QNX 8.0.0 x86-64 identity and the two live readings. | “This is Méhecske running on QNX 8.0. It reads CPU utilization and available space on the file system that backs slash data.” |
| 00:18–00:41 | Keep the fixture label and normal samples visible. Point to the free-space column. | “Now we run a repeatable storage test on the same target. The test binary feeds controlled values into the monitor. The first readings are healthy. The guest disk stays as it is.” |
| 00:41–00:52 | Show the 4.99% CRITICAL line and the 15.00% OK line as they appear. | “At four point nine nine percent free, the monitor records a critical transition. At fifteen percent it records recovery. Both alerts are saved as JSON Lines.” |
| 00:52–01:07 | Switch to the generated timeline. Open Record details on a card. | “These two entries came directly from the QNX journal. Each carries the UTC time, the previous and new state, the readings, and an event ID you can match to the raw record.” |
| 01:07–01:15 | Hold on both transitions and the PASS terminal line. | “Méhecske gives embedded developers a repeatable way to verify threshold handling and inspect what happened after an incident.” |

## Short pitch

Méhecske helps QNX developers answer two questions after a test incident: what triggered the alert, and did the system recover? The native inspector turns CPU and storage readings into state changes and saves critical transitions in a bounded JSONL journal. Developers can reproduce a low-space incident without filling the target disk, then trace both alerts in an offline timeline.
