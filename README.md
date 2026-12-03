# Méhecske QNX Reliability Inspector

Méhecske helps embedded developers capture what triggered a CPU or storage incident and whether the target recovered. It is a foreground C program for QNX 8.0. It streams JSON Lines and keeps a bounded local journal of transitions into and out of CRITICAL.

[75-second rehearsal timeline](evidence/demo/timeline.html) · [Capture log](evidence/demo/capture.log) · [Full verification log](evidence/vm-test.log) · [Archive timeline](timeline.html)

## Build and run

The verified configuration uses a Windows host, QNX SDP 8.0, the QNX `qcc -Vgcc_ntox86_64` toolchain, and a QNX 8.0.0 x86-64 VirtualBox guest. Get your own licensed SDK through [QNX Everywhere](https://www.qnx.com/products/everywhere/). The SDK, target image, and generated binaries are external to this repository.

From the repository root in PowerShell, set the paths and endpoint for your environment. The endpoint must be reachable over your development network with qconn already running. The PowerShell tools require version 7.5 or later.

~~~powershell
$sdp = Read-Host 'QNX SDP installation directory'
$target = Read-Host 'QNX qconn endpoint (host:port)'
cmd.exe /d /c v3\build.cmd "$sdp"
# Proceed after the build succeeds.
pwsh -NoProfile -File ./v3/verify-v3.ps1 -Sdp $sdp -Target $target
pwsh -NoProfile -File ./Invoke-Demo.ps1 -Sdp $sdp -Target $target -OpenTimeline
~~~

The build produces `v3/inspector-v3` and `v3/inspector-v3-fixtures`. For manual operation, transfer the live binary to an executable working directory on QNX. Run with access to the process manager's idle-thread clocks through `/proc/1/as`, an existing `/data` mount or directory, and a trusted writable parent for the evidence directory.

~~~sh
chmod u+x ./inspector-v3
./inspector-v3 --count 10 --evidence-dir ./mehecske-evidence --evidence-bytes 65536
~~~

Use `--help` for thresholds and sampling options. Omit `--count` for continuous operation. SIGINT and SIGTERM stop the monitor. The verifier expects a quiet x86-64 development guest, two vCPUs recommended for the transient single-thread load case, and permission to execute from guest `/tmp`. The scripts transfer binaries using QNX GDB and check cleanup of their temporary files.

### QEMU reproduction target

For an explicitly listed contest target, boot the official [QNX 8.0 Quick Start Target Image for x86-64 QEMU](https://qnx.com/developers/docs/qnxeverywhere/com.qnx.doc.target_images/topic/qsti_qemu/about.html) on its documented Ubuntu host. Check `uname -a`, confirm `/data` and clock access, and use the Windows cross-build and the same scripts with the QEMU guest’s reachable qconn endpoint. A QEMU run and footage are still pending. The archived rehearsal evidence is from VirtualBox, whose contest eligibility remains unconfirmed. See the [official rules](https://qnx.devpost.com/rules).

## Architecture

| Stage | Implementation |
| --- | --- |
| Measure | Query idle-thread CPU clocks with QNX procfs and `ClockId`; calculate aggregate utilization from deltas. Query available blocks via `statvfs("/data")`. |
| Classify | Report OK, WARNING, or CRITICAL. Default CPU thresholds are at least 80% and 95%. Default space thresholds are below 15% and 5%. An unavailable measurement is JSON null with an error number and sets CRITICAL. |
| Emit | Write every sample to stdout. The first establishes a baseline. Each later state change emits one alert with UTC time, event ID, readings, and reason. |
| Retain | Journal alerts on entry to and exit from CRITICAL. The directory is private, with an exclusive writer lock and owner-only evidence files. The journal synchronizes writes, repairs a partial final line at startup, and retains the active file and one previous file, each subject to the configured cap. |
| Inspect | Render journal JSONL into a self-contained offline HTML timeline with `New-Timeline.ps1`. Run it directly to rebuild the archive view. |

Exit status 0 indicates a run without measurement or journal errors, including runs that reported a critical threshold crossing. Status 2 indicates invalid arguments, measurement errors, or an evidence failure.

## Results and scope

A clean Windows cross-build of both executables completed on December 3, 2026. A rerun with those executables passed all eight checks and completed the same 75-second rehearsal on the existing VirtualBox guest.

The archived suite passed 8/8 on QNX 8.0.0 x86-64. It covered idle CPU and storage, transient CPU load and recovery, simulated threshold crossings and read errors, 512-byte rotation, initial-state handling, symlink rejection, partial-line repair, and exclusive writer locking.

The rehearsal starts with two live readings, then switches to the fixture executable. Simulated space falls to **4.99%** and recovers to **15.00%**, producing **OK → CRITICAL → OK**. Both retained JSONL rows matched the emitted alerts byte for byte. The run lasted 75 seconds and used small temporary files. Fresh runs write the log, JSONL, and HTML into a unique local `runs/` directory. The [storyboard](STORYBOARD.md) covers the recording sequence.

Storage pressure in the rehearsal is simulated. The measurements describe the guest and its `/data` filesystem. The evidence covers a single x86-64 guest configuration. Hardware validation, real-time timing guarantees, long-duration testing, and safety certification are outside the verified scope. The historical logs redact the local endpoint and guest hostname. The JSONL event records are preserved.

## License

See [LICENSE](LICENSE) for the MIT license for the original project code. QNX tools and images are obtained separately under their own terms.
