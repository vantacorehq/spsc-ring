# spsc-ring

A bounded, single-producer/single-consumer ring buffer and a caller-backed bump arena, implemented in Zig.

## Ring buffer

- Power-of-two capacity, with **all slots usable**
- Monotonic wrapping cursors and acquire/release publication
- Producer and consumer cursors isolated on separate cache lines, with the slot array separately aligned
- Single-item and bulk operations: `push`, `pop`, `pushSlice`, `popSlice`; each bulk operation snapshots the opposite cursor once and publishes one cursor update
- No allocation on queue operations
- `len` and `isEmpty` are observational snapshots, not synchronization primitives

The queue is strictly SPSC: exactly one producer and one consumer may access it concurrently. MPSC/MPMC use, concurrent reset, and concurrent destruction are unsupported. Atomic lock-freedom depends on the target and compiler.

## Example

```zig
const std = @import("std");
const queue = @import("spsc_ring");

var ring = queue.RingBuffer(u64, 1024).init();

if (!ring.push(42)) return error.QueueFull;
const value = ring.pop() orelse return error.QueueEmpty;
std.debug.print("{d}\n", .{value});
```

## Arena

The arena allocates from caller-owned backing storage, aligns the **absolute address** of each allocation, and supports bulk invalidation through `reset()`.

- Single-threaded; no internal synchronization
- Keep the arena at a stable address after obtaining its allocator
- Individual frees and resizes do not reclaim storage
- `reset()` invalidates every outstanding allocation
- A zero-byte backing region is rejected

## Build and test

Requires Zig 0.17.1.

```sh
zig build test
zig build
```

The tests cover full-capacity behavior, cursor wraparound, FIFO ordering, bulk wraparound, concurrent producer/consumer sequence integrity, cache-line placement, absolute alignment, exhaustion, and arena reuse.

## License

MIT
