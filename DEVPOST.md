# Devpost draft

**Project name** — Méhecske QNX Reliability Inspector

**Category** — Developer Tooling & Host Tools

**Tagline** — Capture critical CPU and storage transitions on QNX and reproduce recovery in a controlled test.

## Inspiration

A brief CPU spike or low-space incident can disappear before an embedded developer collects enough evidence to explain it. Méhecske captures the triggering measurement and the recovery in records that can be inspected after the test session.

## What it does

The native inspector samples aggregate CPU utilization and the available space on the filesystem backing `/data`. It streams JSONL samples and state changes. A bounded journal retains critical entry and recovery alerts. The offline timeline shows when each transition occurred, the underlying readings, the reason, and the event ID.

## How we built and tested it

The C implementation in `v3/inspector-v3.c` reads QNX process-manager idle-thread clocks through procfs and `ClockId`. It uses `statvfs` for storage and builds with QNX SDP 8.0 using `qcc -Vgcc_ntox86_64`. The PowerShell harness deploys to QNX via GDB/qconn and verifies the guest journal against stdout.

Eight regression cases passed in a QNX 8.0.0 x86-64 guest on VirtualBox. The 75-second rehearsal captured two live readings, then simulated 4.99% free space and recovery to 15.00% with the fixture build. Both journal entries matched stdout. The controlled case exercised the alert path with no disk-filling workload.

## Before submitting

- Confirm authorization to use the QNX SDK. Confirm eligibility and document the project's creation or significant updates within the competition window.
- Validate the intended target on QEMU or QNX-supported hardware, or get written organizer confirmation that the documented VirtualBox setup qualifies. Update the target evidence and description to reflect the actual result.
- Add the published repository URL and the URL of a publicly visible YouTube video under three minutes. Show the working QNX target and use material you have permission to publish.
- Submit by December 15, 2026 at 21:00 Bucharest time (14:00 EST). See the [official rules](https://qnx.devpost.com/rules).
