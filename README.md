# spsc-ring

A bounded, allocation-free single-producer / single-consumer ring buffer for Zig, plus a fixed-capacity bump arena.

The implementation uses acquire/release atomics to publish initialized slots and to prevent the producer from reusing a slot before the consumer has read it. It has no third-party dependencies.

## Ring buffer

```zig
const std = @import("std");
const RingBuffer = @import("src/main.zig").RingBuffer;

var queue = RingBuffer(u32, 1024).init();

// Producer:
if (!queue.push(42)) {
    // Queue is full; apply backpressure or retry.
}

// Consumer:
if (queue.pop()) |value| {
    std.debug.print("received {d}\n", .{value});
}
```

- `capacity` must be a power of two and at least 2.
- One slot distinguishes full from empty, so usable capacity is `capacity - 1`.
- `push` returns `false` when full; `pop` returns `null` when empty.
- `pushSlice` and `popSlice` transfer as many elements as fit and return the count.
- `len` is a concurrent snapshot, not a synchronization primitive.
- The data structure is SPSC only. Do not use multiple producers or multiple consumers without external synchronization.

## Bump arena

```zig
const std = @import("std");
const Arena = @import("src/main.zig").Arena;

var arena = try Arena.init(std.heap.page_allocator, 64 * 1024);
defer arena.deinit();

const allocator = arena.allocator();
const bytes = try allocator.alloc(u8, 256);
@memset(bytes, 0xA5);

// Invalidates every allocation made from this arena.
arena.reset();
```

The arena checks alignment and allocation-size arithmetic before advancing its cursor. Individual frees are no-ops; resizing is unsupported. Keep the `Arena` at a stable address while its allocator is in use, and do not use any allocation after `reset`.

## Build and test

Requires Zig 0.17.1.

```sh
zig build test
zig build
zig build-exe src/main.zig -O ReleaseSafe
```

The test suite covers FIFO behavior, bulk transfers, full/empty transitions, wraparound, and arena exhaustion.

## Scope

This package currently provides the fixed-element SPSC queue and bump arena described above. It does not provide framed variable-length messages, blocking/futex waits, cache-line-padded indices, or a general multi-producer queue.

## License

MIT. See [LICENSE](LICENSE).
