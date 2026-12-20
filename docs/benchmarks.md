# Routing and failure experiments

## Historical measurements

The original saved execution logs in [data/historical](../data/historical/) cover 5, 25 and 50 peers, one run at each size, with three requests per actor and 27 arbitrary keys per actor. Only the simulator banner and completion wording were normalized; measurement lines are unchanged. Hardware and OTP version for these archived executions are not independently documented. The CSVs were generated from these logs by the included parser and the figures from the resulting summaries.

| Initial peers | Normal mean hops | Validation mean hops | Crash | Temporary outage | Restored | Permanent outage |
|---:|---:|---:|---:|---:|---:|---:|
| 5 | 1.000 | 0.807 | 0.750 | 0.500 | 0.750 | 0.500 |
| 25 | 1.213 | 2.892 | 2.125 | 1.917 | 2.750 | 1.917 |
| 50 | 1.193 | 4.672 | 1.837 | 1.776 | 2.694 | 1.776 |

Hop averages are over delivered routes, except validation, which averages correct routes. These are single measurements, not repeated-run medians.

![Historical hops](figures/historical_routing.png)

## Failure modeling and ownership audit

The node crash, disabled link, restored link and permanent disabled link phases occur on the same network, in that order. Each phase sends one request per survivor. The crash phase targets key 3; the link phases target key 1. The audit independently computes the expected owner from all live IDs using minimum circular distance, breaking ties by smaller ID.

| Phase | Requests delivered | Correct owner | Wrong owner |
|---|---:|---:|---:|
| Node crash | 77/77 | 77 | 0 |
| Temporary link outage | 77/77 | 11 | 66 |
| Link restored | 77/77 | 77 | 0 |
| Permanent link outage | 77/77 | 11 | 66 |
| Total | 308/308 | 176 | 132 |

![Historical failure outcomes](figures/historical_failures.png)

All normal (240) and arbitrary-key (2,160) cases reached the expected owner. Although all recorded failure-scenario requests were delivered, the link-outage phases frequently ended at another peer. Routing recovered correct ownership after restoration in these runs. The stored value at the crashed node was lost in all three runs. These findings show why delivery success, destination correctness and data durability must be reported separately.

## Reproduce

```bash
make test
make benchmark
```

Or customize the benchmark:
```bash
python3 scripts/benchmark.py --sizes 5 25 50 --requests 3 --trials 3 --timeout 90
```

Each trial creates a new network and executes every phase. The runner preserves full logs, per-phase counts, mean hop measurements and CLI wall time. For external timeouts, incomplete parses or process errors, a run-level status is recorded rather than treating it as a success; the summary includes those errors in the trial denominator. Validation's incorrect-destination count includes non-delivery errors reported by the original validator; timeout counts are separate. For other phases, the parser does not infer timeout counts from the aggregate failure counter.

The CLI wall time covers VM startup, joins, network-state logging, one-second workload cadence, validation, deliberate failure waits and shutdown. It is repeated on each phase row for the same trial; do not sum it across phases. Phase summaries report medians of per-run successful hop means, not pooled means or latency.

Generate plots from current results after installing Matplotlib:
```bash
make plots
```

Regenerate archived CSVs and figures:
```bash
python3 scripts/benchmark.py --historical
python3 scripts/plot_results.py --historical
```

## Limitations

The archived experiments use sequential peer IDs, deterministic key choices, fixed failure targets and small networks. They do not establish behavior with random IDs, larger networks, arbitrary failures, physical hosts or persistent storage. New measurements should include hardware, OTP version, number of schedulers, sizes, repetitions and subprocess deadline.

## Apple M5 Benchmark Results

### Test Environment

- Device: Apple M5 MacBook Air
- Operating System: macOS
- Erlang/OTP Version: 29
- Online Schedulers: 10
- Identifier Space: 16-bit
- Identifier Representation: Base-4
- Network Sizes: 5, 25 and 50 peers
- Normal Requests per Peer: 3
- Arbitrary-Key Checks per Peer: 27
- Trials per Configuration: 3
- Total Simulation Runs: 9

### Experiment Summary

| Metric | Result |
|---|---:|
| Completed Simulation Runs | 9/9 |
| Normal Requests Correctly Routed | 720/720 |
| Arbitrary-Key Checks Passed | 6,480/6,480 |
| Failure-Scenario Requests Delivered | 924/924 |
| Correct Destinations During Failure Experiments | 528/924 |
| Automated Tests Passed | 9/9 |

### Routing Hop Analysis

| Peers | Normal | Arbitrary Keys | Node Crash | Temporary Failure | Restored Link | Permanent Failure |
|---:|---:|---:|---:|---:|---:|---:|
| 5 | 1.000 | 0.807 | 0.750 | 0.500 | 0.750 | 0.500 |
| 25 | 1.213 | 2.892 | 1.542 | 1.417 | 2.250 | 1.417 |
| 50 | 1.193 | 4.672 | 1.755 | 1.694 | 2.612 | 1.694 |

Values represent the median of per-run mean hop counts across
three repetitions.

![Routing hop analysis](figures/current_routing.png)

### End-to-End Simulation Runtime

| Peers | Median Runtime (ms) | Minimum Runtime (ms) | Maximum Runtime (ms) |
|---:|---:|---:|---:|
| 5 | 3354.349 | 3320.889 | 3369.251 |
| 25 | 3383.547 | 3373.293 | 3383.731 |
| 50 | 3425.321 | 3408.270 | 3441.682 |

These measurements include Erlang VM startup, network
initialization, scheduled request rounds, validation,
failure experiments, deliberate waiting periods and shutdown.
They do not represent isolated request latency or maximum
routing throughput.

### Failure-Model Analysis

| Scenario | Requests | Delivered | Correct Destination | Incorrect Destination |
|---|---:|---:|---:|---:|
| Node Crash | 231 | 231 | 231 | 0 |
| Temporary Link Failure | 231 | 231 | 33 | 198 |
| Connection Restoration | 231 | 231 | 231 | 0 |
| Permanent Link Failure | 231 | 231 | 33 | 198 |
| Total | 924 | 924 | 528 | 396 |

![Failure-model analysis](figures/current_failures.png)

### Observations

- Normal-workload median mean hop counts remained below 1.22
  across all tested network sizes.
- All 6,480 arbitrary-key routing checks reached their
  expected destinations.
- Node-crash recovery successfully routed all tested requests
  to the closest surviving peer.
- Connection restoration recovered correct destination
  ownership across all 231 tested requests.
- Temporary and permanent link failures reduced destination
  ownership accuracy despite successful message delivery.
- No benchmark process or parsing errors were recorded.

### Limitations

The experiments use sequential peer identifiers, fixed failure
targets, small network sizes and three repetitions per
configuration.

The results do not establish logarithmic routing complexity,
large-scale network performance or general fault-tolerance
guarantees.

The implementation distinguishes successful message delivery,
correct destination ownership and key-value durability.

### Reproducibility

Run the benchmarks:

```bash
make benchmark
```

Generate performance figures:

```bash
make plots
```

Raw execution logs, per-trial measurements and aggregate
summaries are available in [data/current](../data/current/).

Historical and current measurements are preserved separately.