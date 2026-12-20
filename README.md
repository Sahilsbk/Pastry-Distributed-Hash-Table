# Pastry Distributed Hash Table

An Erlang-based simulation of a Pastry-style peer-to-peer overlay and distributed in-memory key-value service. Each peer is an independent actor with local routing state, prefix-based message forwarding, dynamic joining and failure-aware routing.

## Features

- 16-bit circular identifier space with eight base-4 digits.
- Prefix routing tables, predecessor/successor leaf sets and neighborhood sets.
- Bootstrap-based peer joining, state exchange and local routing-table updates.
- Routed string-valued PUT and GET operations.
- Concurrent request rounds with independent response deadlines.
- Process-crash detection and routing-state repair through Erlang monitors.
- Temporary and permanent simulated bidirectional link failures.
- Boundary-key routing validation, delivery metrics and independent destination audits.
- Reproducible benchmarks, archived measurement logs, plots and automated tests.

## Architecture

```mermaid
flowchart TD
    CLI["CLI / simulation coordinator"] --> B["Bootstrap peer"]
    B <-->|Join and state exchange| P["Peer actor"]
    P <-->|Prefix-based forwarding| Q["Peer actor"]
    Q <-->|Message routing / repair| R["Peer actor"]
    P --> S["Local routing table, leaf set, neighborhood, storage"]
    Q --> T["Local peer state"]
    CLI --> V["Routing validation and failure experiments"]
    V --> M["Delivery, ownership correctness and hop counts"]
```

The coordinator creates peers, starts workload rounds and collects results. Peer actors manage their own routing state and forward messages using local information rather than asking the coordinator to choose destinations. All actors run within a single Erlang VM. See [architecture details](docs/architecture.md).

## Build and run

Requires Erlang/OTP (CI targets OTP 27), Make and Python 3 for tests and benchmarks.

```bash
make
./pastry 5 1
./pastry 25 3
```

The arguments specify the number of peers (3–65535) and requests per peer (positive integer). The upper bound reflects the identifier space, not a verified capacity. The simulator joins peers sequentially with IDs 1 through N. During the normal workload, each peer sends one request per one-second round, starting immediately. It then exercises arbitrary-key routing and failure scenarios before stopping all peers.

### Key-value API

```erlang
pastry_application:put(StartPeerPid, Key, "example", 5000).
pastry_application:get(StartPeerPid, Key, 5000).
```

Keys are integers from 0 through 65535. The timeout is in milliseconds. Values are stored in the memory of the peer where routing terminates. There is no replication or persistent storage.

### Failure experiments

The simulation executes these phases in sequence:

| Phase | Behavior |
|---|---|
| Normal workload | Each peer routes the configured number of requests |
| Arbitrary-key validation | 27 boundary and intermediate keys per peer |
| Node crash | Terminate peer 3 and route requests among surviving peers |
| Temporary link failure | Disable the link between peers 1 and 2 |
| Restoration | Restore that link and repeat routing |
| Permanent link failure | Disable the same link for the remainder of the run |

All link experiments occur after the crash of peer 3. A successful delivery means an actor accepted a message; it does **not** imply the correct global owner was reached. The benchmark parser independently checks destinations against the closest live ID by circular distance.

## Recorded performance

The archived runs cover networks of 5, 25 and 50 peers, with three normal requests per peer and 27 arbitrary-key checks per peer. These are single historical runs per size, not repeated measurements.

| Peers | Normal deliveries | Normal mean hops | Correct arbitrary-key routes | Validation mean hops |
|---:|---:|---:|---:|---:|
| 5 | 15/15 | 1.000 | 135/135 | 0.807 |
| 25 | 75/75 | 1.213 | 675/675 | 2.892 |
| 50 | 150/150 | 1.193 | 1,350/1,350 | 4.672 |

![Historical routing hops](docs/figures/historical_routing.png)

All 240 normal requests and 2,160 arbitrary-key checks reached the expected destination. Across the four failure phases, 308 of 308 requests reported delivery, but only 176 reached the globally closest live peer. Link outages accounted for all 132 destination mismatches. After the crash of the peer storing key 3, the value was not recovered.

![Historical failure experiments](docs/figures/historical_failures.png)

See [benchmark methodology and results](docs/benchmarks.md) for per-phase details and limitations. The largest archived network has 50 peers.

## Performance Benchmarks

Benchmarked on an Apple M5 MacBook Air using Erlang/OTP 29
with 10 online schedulers.

The evaluation consists of nine independent simulation runs,
covering three network sizes with three repetitions per size.

### Routing Performance

| Peers | Normal Requests | Correct Arbitrary-Key Routes | Normal Median Mean Hops | Arbitrary-Key Median Mean Hops |
|---:|---:|---:|---:|---:|
| 5 | 45/45 | 405/405 | 1.000 | 0.807 |
| 25 | 225/225 | 2,025/2,025 | 1.213 | 2.892 |
| 50 | 450/450 | 4,050/4,050 | 1.193 | 4.672 |

![Routing performance](docs/figures/current_routing.png)

### Failure-Model Evaluation

| Scenario | Delivered Requests | Correct Global Destination |
|---|---:|---:|
| Node Crash | 231/231 | 231/231 |
| Temporary Link Failure | 231/231 | 33/231 |
| Connection Restoration | 231/231 | 231/231 |
| Permanent Link Failure | 231/231 | 33/231 |
| Total | 924/924 | 528/924 |

![Failure-model evaluation](docs/figures/current_failures.png)

### Key Findings

- Successfully completed all nine benchmark simulations.
- Correctly routed 720 normal workload requests.
- Achieved 100% destination accuracy across 6,480 arbitrary-key routing checks.
- Delivered all 924 requests across the four failure scenarios.
- Restored correct destination ownership in all tested connection-restoration requests.
- Maintained normal-workload median mean hop counts below 1.22 across all tested network sizes.
- Passed all nine automated correctness tests.

Message delivery does not necessarily imply correct destination
ownership during link failures. The implementation also does not
replicate stored values, so routing recovery does not guarantee
data recovery.

The complete benchmark datasets and execution logs are available
in [data/current](data/current/).

See [Benchmark Methodology and Results](docs/benchmarks.md)
for detailed measurements and experimental limitations.

## Tests and benchmarks

```bash
make test
make benchmark
```

The test suite covers routing helpers, failure-state helpers, invalid input, archived log accounting, normal request delivery, arbitrary-key validation, key-value storage and loss, and failure experiment accounting. GitHub Actions is configured to compile and run the suite.

The benchmark runs three trials each at 5, 25 and 50 peers, retaining logs and per-phase CSV reports in `results/`. It records end-to-end CLI time including setup, scheduled request rounds, diagnostics and failure waits, rather than isolated routing latency.

Optional charts:

```bash
python3 -m venv .venv
source .venv/bin/activate
python -m pip install -r requirements-plot.txt
make plots
```

## Repository layout

```text
src/pastry_simulator.erl    Coordinator and experiments
src/pastry_node.erl         Peer actor and local routing state
src/pastry_routing.erl      Identifier, leaf set and routing algorithms
src/pastry_application.erl  Routed PUT/GET API
src/pastry_validation.erl   Arbitrary-key destination validation
src/pastry_failure.erl      Failure-state utilities
src/pastry_metrics.erl      Routing statistics utilities
scripts/                   Benchmark and plot generation
tests/                     Unit and integration checks
data/historical/           Archived logs and derived CSVs
docs/                      Architecture, analysis and figures
.github/workflows/         Continuous integration
pastry                     CLI launcher
Makefile                   Build, test and benchmark targets
data/current/              Apple M5 benchmark datasets and logs
```

## Scope and limitations

This is a single-VM Pastry-inspired simulator, not a production DHT or a complete implementation of the original protocol. Sequential peer identifiers are not uniformly random; results do not prove logarithmic scaling. Neighborhood selection uses ID distance rather than measured physical proximity. Routing can stop at a locally optimal but globally incorrect peer under link failures. Storage is volatile and unreplicated, with no migration on joins or crash recovery. The failure schedule is fixed, and experiments do not establish general fault tolerance.

## Reference

Antony Rowstron and Peter Druschel, *Pastry: Scalable, decentralized object location and routing for large-scale peer-to-peer systems* (2001).
