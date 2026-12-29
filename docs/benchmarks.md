# Benchmarks

These tests answer one question: how much of your Mac does Appidge use?

**Test machine:** M1 Max, 32 GB memory, macOS 27.2.1. **Date:** 2026-12-29. CPU is always a share of one core.

## 1. The installed app in light everyday use

App 2.0.0 (build 114), extension 0.2.46 (build 96), window open, four one-minute readings. CPU comes from the CPU time in `ps`. New connections are counted from the app's log.

| Reading | New connections | App CPU | Extension CPU | Together |
| --- | --- | --- | --- | --- |
| 1 | 19 | 2.07% | 0.70% | 2.77% |
| 2 | 22 | 1.67% | 0.55% | 2.22% |
| 3 | 4 | 0.93% | 0.17% | 1.10% |
| 4 | 3 | 0.50% | 0.12% | 0.62% |

| Memory | App | Extension |
| --- | --- | --- |
| Footprint, as `footprint` reports it | moved between 58 and 75 MB, 122 MB at its highest since launch | not measured |
| Resident size, as `ps` reports it | 149–150 MB | 23 MB |

Resident size includes memory shared with other apps, so it is higher than the footprint.

This was light traffic within about ten minutes of launch. Heavy downloads and many connections use more CPU: see the next two tests.

## 2. Forwarding speed and delay

This runs the extension's own dialing, forwarding and counting code between local connections, three times. "Without" is the same test with no Appidge code in between.

| | Without | With Appidge's forwarding code |
| --- | --- | --- |
| Speed, 1 connection | 95–109 Gbit/s | 10.2–11.0 Gbit/s |
| Speed, 32 connections | 63–65 Gbit/s | 13.4 Gbit/s |
| Round trip, median | 0.022 ms | 0.085 ms |
| Round trip, 99th percentile | 0.033–0.038 ms | 0.110–0.128 ms |
| New connection, median | 0.12–0.13 ms | 0.58–0.67 ms |
| New connection, 99th percentile | 0.17–0.22 ms | 0.75–1.06 ms |
| CPU time per GB | not measured | 0.59–0.67 s with 1 connection, 0.80–0.81 s with 32 |
| Resident memory | not measured | 21–30 MB, rising over the three runs |

At 0.67 s per GB, a steady 100 Mbit/s download works out to about 0.8% of one core for forwarding.

**Not covered:** the time macOS takes to hand a connection to the extension, and the delay of your proxy and network.

```bash
scripts/forward-bench/run.sh     # about 1 minute
```

## 3. The app under a flood of connections

This feeds simulated connection events through the app's real processing: decoding, state, history and saving to disk.

| Events per second | CPU | Longest main-thread pause | Memory, start → end |
| --- | --- | --- | --- |
| 0 | 2.2% | 5.9 ms | 16.3 → 16.3 MB |
| 10 | 3.2% | 8.1 ms | 16.4 → 16.5 MB |
| 100 | 8.1% | 10.3 ms | 16.6 → 17.2 MB |
| 1,000 | 30.6% | 19.3 ms | 17.4 → 15.4 MB |

The same run also checks correctness: every one of 135,000,000 bytes was counted once, the log file stayed at 2,000 lines, and none of 500 closed connections still showed as active.

**Not covered:** drawing the window and messages between the app and the extension. Memory here is for the test program, not the full app.

```bash
scripts/traffic-bench/run.sh     # about 40 seconds
```

## Run them yourself

Both scripts need Xcode. They don't install the extension or change your network settings. Close heavy apps first, because other work on the Mac changes the results.
