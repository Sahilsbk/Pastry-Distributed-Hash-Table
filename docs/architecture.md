# Architecture and protocol

## Peer state

Each peer maintains its numeric ID, routing table, leaf set, neighborhood set, locally known peer PIDs, process monitors, failed links and a local key-value map. IDs occupy a circular 16-bit space and are represented as eight base-4 digits. The routing table has at most 24 non-self slots (eight rows, three alternative digits per row). The leaf set has up to two predecessors and two successors; the neighborhood has at most four entries, selected by absolute numeric ID distance. Known-peer maps are trimmed to locally referenced peers.

## Join and routing

A new peer starts independently and sends a join request through the bootstrap actor. The route accumulates state snapshots, allowing the joining peer to initialize its tables, exchange information and announce its presence. The coordinator waits for join acknowledgements before starting the next peer.

For a request, the peer first considers the circular range covered by its leaf set. Otherwise it looks for a routing entry that matches the next base-4 digit of the key, with a fallback to locally known candidates that preserve the current prefix and improve distance. Messages carry a visited list and a hop counter. One forwarding step increments the hop count; local delivery counts as zero hops.

## Key-value messages

The application API sends a tagged request with a unique reference, waits for the matching reply, and returns the response and hop count. PUT writes a string into the terminal actor's local map; GET returns the value or a not-found result. The routing metadata and local storage are separate concerns.

## Failure handling

Known peers are monitored. On process termination, surviving actors remove failed state and request repair information. Explicit link disable/restore messages rebuild the local routing state. An unavailable next hop can trigger local fallback. The independent benchmark audit compares every recorded delivery with the global closest live peer; delivery alone is not proof of ownership.

Neither replication nor failure-safe key migration is implemented. The post-crash GET of key 3 demonstrates data loss despite successful routing. Link failures may leave a peer with no strictly closer available candidate, so delivery can terminate at the wrong owner. No physical network, latency simulation, automatic rejoining, or consensus protocol is implemented.

## Complexity considerations

The fixed routing table is bounded at 24 entries; leaf and neighborhood sets are capped at four entries each. Candidate-table construction scans potential peers for each slot and sorts candidate lists for leaf selection. Join exchanges and repair add overhead; the visited list may grow with the number of hops. Normal-workload and arbitrary-key hop statistics are measured separately. No asymptotic logarithmic-routing guarantee is established for this implementation or the sequential-ID experiments.
