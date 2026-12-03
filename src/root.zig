const std = @import("std");
const Atomic = std.atomic.Value;
const Allocator = std.mem.Allocator;

/// Bounded single-producer/single-consumer ring buffer.
///
/// Exactly one thread may call push/pushSlice and exactly one other thread
/// may call pop/popSlice. All slots are usable. Capacity must be a power of
/// two and at least two. Concurrent reset or multiple producers/consumers
/// are unsupported.
pub fn RingBuffer(comptime T: type, comptime capacity: usize) type {
    if (comptime capacity < 2 or !std.math.isPowerOfTwo(capacity)) {
        @compileError("capacity must be a power of two and at least 2");
    }

    return struct {
        const Self = @This();
        const mask: usize = capacity - 1;

        buffer: [capacity]T align(std.atomic.cache_line) = undefined,
        head: Atomic(usize) align(std.atomic.cache_line) = Atomic(usize).init(0),
        tail: Atomic(usize) align(std.atomic.cache_line) = Atomic(usize).init(0),

        pub fn init() Self {
            return .{};
        }

        /// Enqueue one item. Returns false when the queue is full.
        pub fn push(self: *Self, value: T) bool {
            const head = self.head.load(.monotonic);
            const tail = self.tail.load(.acquire);
            if (head -% tail >= capacity) return false;

            self.buffer[head & mask] = value;
            self.head.store(head +% 1, .release);
            return true;
        }

        /// Enqueue as many items as fit and return the number accepted.
        pub fn pushSlice(self: *Self, items: []const T) usize {
            if (items.len == 0) return 0;
            const head = self.head.load(.monotonic);
            const tail = self.tail.load(.acquire);
            const used = head -% tail;
            if (used >= capacity) return 0;
            const count = @min(items.len, capacity - used);
            for (items[0..count], 0..) |item, index| {
                self.buffer[(head +% index) & mask] = item;
            }
            self.head.store(head +% count, .release);
            return count;
        }

        /// Dequeue one item, or return null when empty.
        pub fn pop(self: *Self) ?T {
            const tail = self.tail.load(.monotonic);
            const head = self.head.load(.acquire);
            if (tail == head) return null;

            const value = self.buffer[tail & mask];
            self.tail.store(tail +% 1, .release);
            return value;
        }

        /// Dequeue up to out.len items and return the number written.
        pub fn popSlice(self: *Self, out: []T) usize {
            if (out.len == 0) return 0;
            const tail = self.tail.load(.monotonic);
            const head = self.head.load(.acquire);
            const available = head -% tail;
            const count = @min(out.len, available);
            for (0..count) |index| {
                out[index] = self.buffer[(tail +% index) & mask];
            }
            if (count != 0) self.tail.store(tail +% count, .release);
            return count;
        }

        /// Best-effort occupancy snapshot; it may be stale under concurrency.
        pub fn len(self: *const Self) usize {
            const head = self.head.load(.acquire);
            const tail = self.tail.load(.acquire);
            return @min(head -% tail, capacity);
        }

        pub fn isEmpty(self: *const Self) bool {
            return self.head.load(.acquire) == self.tail.load(.acquire);
        }
    };
}

/// Caller-backed, single-threaded bump arena.
///
/// Keep the Arena at a stable address after calling allocator(); the returned
/// allocator stores a pointer to it. Individual frees and resizes are no-ops
/// or unsupported; reset() invalidates all outstanding allocations.
pub const Arena = struct {
    underlying: Allocator,
    buffer: []u8,
    offset: usize = 0,

    pub fn init(underlying: Allocator, size: usize) !Arena {
        if (size == 0) return error.InvalidSize;
        return .{
            .underlying = underlying,
            .buffer = try underlying.alloc(u8, size),
        };
    }

    pub fn deinit(self: *Arena) void {
        self.underlying.free(self.buffer);
        self.* = undefined;
    }

    /// Invalidates every outstanding allocation. Does not clear memory.
    pub fn reset(self: *Arena) void {
        self.offset = 0;
    }

    pub fn used(self: *const Arena) usize {
        return self.offset;
    }

    pub fn capacity(self: *const Arena) usize {
        return self.buffer.len;
    }

    pub fn remaining(self: *const Arena) usize {
        return self.buffer.len - self.offset;
    }

    pub fn allocator(self: *Arena) Allocator {
        return .{
            .ptr = self,
            .vtable = &.{
                .alloc = alloc,
                .resize = resize,
                .remap = remap,
                .free = free,
            },
        };
    }

    fn alloc(ctx: *anyopaque, len: usize, alignment: std.mem.Alignment, _: usize) ?[*]u8 {
        const self: *Arena = @ptrCast(@alignCast(ctx));
        const alignment_bytes = alignment.toByteUnits();
        if (alignment_bytes == 0) return null;
        const base = @intFromPtr(self.buffer.ptr);
        const current = std.math.add(usize, base, self.offset) catch return null;
        const padded = std.math.add(usize, current, alignment_bytes - 1) catch return null;
        const aligned_address = padded & ~(alignment_bytes - 1);
        const aligned_offset = aligned_address - base;
        const end = std.math.add(usize, aligned_offset, len) catch return null;
        if (end > self.buffer.len) return null;

        self.offset = end;
        return @ptrFromInt(aligned_address);
    }

    fn resize(_: *anyopaque, _: []u8, _: std.mem.Alignment, _: usize, _: usize) bool {
        return false;
    }

    fn remap(_: *anyopaque, _: []u8, _: std.mem.Alignment, _: usize, _: usize) ?[*]u8 {
        return null;
    }

    fn free(_: *anyopaque, _: []u8, _: std.mem.Alignment, _: usize) void {}
};

test "ring uses every slot and preserves FIFO order" {
    var rb = RingBuffer(u32, 4).init();
    try std.testing.expect(rb.push(10));
    try std.testing.expect(rb.push(20));
    try std.testing.expect(rb.push(30));
    try std.testing.expect(rb.push(40));
    try std.testing.expect(!rb.push(50));
    try std.testing.expectEqual(@as(usize, 4), rb.len());
    try std.testing.expectEqual(@as(?u32, 10), rb.pop());
    try std.testing.expectEqual(@as(?u32, 20), rb.pop());
    try std.testing.expectEqual(@as(?u32, 30), rb.pop());
    try std.testing.expectEqual(@as(?u32, 40), rb.pop());
    try std.testing.expectEqual(@as(?u32, null), rb.pop());
}

test "ring wraps monotonic cursors" {
    var rb = RingBuffer(u8, 2).init();
    const start = std.math.maxInt(usize) - 1;
    rb.head.store(start, .monotonic);
    rb.tail.store(start, .monotonic);

    try std.testing.expect(rb.push(1));
    try std.testing.expect(rb.push(2));
    try std.testing.expect(!rb.push(3));
    try std.testing.expectEqual(@as(?u8, 1), rb.pop());
    try std.testing.expectEqual(@as(?u8, 2), rb.pop());
    try std.testing.expect(rb.pop() == null);
}

test "bulk operations preserve order across usize cursor wrap" {
    var rb = RingBuffer(u8, 4).init();
    const start = std.math.maxInt(usize) - 1;
    rb.head.store(start, .monotonic);
    rb.tail.store(start, .monotonic);

    try std.testing.expectEqual(@as(usize, 4), rb.pushSlice(&.{ 1, 2, 3, 4 }));
    try std.testing.expectEqual(@as(usize, 4), rb.len());
    var out: [4]u8 = undefined;
    try std.testing.expectEqual(@as(usize, 4), rb.popSlice(&out));
    try std.testing.expectEqualSlices(u8, &.{ 1, 2, 3, 4 }, &out);
    try std.testing.expect(rb.isEmpty());
}

test "bulk operations preserve order and report partial progress" {
    var rb = RingBuffer(u32, 4).init();
    try std.testing.expectEqual(@as(usize, 4), rb.pushSlice(&.{ 1, 2, 3, 4 }));
    try std.testing.expectEqual(@as(usize, 0), rb.pushSlice(&.{5}));
    var out: [3]u32 = undefined;
    try std.testing.expectEqual(@as(usize, 3), rb.popSlice(&out));
    try std.testing.expectEqualSlices(u32, &.{ 1, 2, 3 }, &out);
    try std.testing.expectEqual(@as(?u32, 4), rb.pop());
}

test "bulk operations cross the physical end of the ring" {
    var rb = RingBuffer(u32, 4).init();
    try std.testing.expectEqual(@as(usize, 3), rb.pushSlice(&.{ 1, 2, 3 }));
    var first: [2]u32 = undefined;
    try std.testing.expectEqual(@as(usize, 2), rb.popSlice(&first));
    try std.testing.expectEqualSlices(u32, &.{ 1, 2 }, &first);
    try std.testing.expectEqual(@as(usize, 3), rb.pushSlice(&.{ 4, 5, 6 }));
    var rest: [4]u32 = undefined;
    try std.testing.expectEqual(@as(usize, 4), rb.popSlice(&rest));
    try std.testing.expectEqualSlices(u32, &.{ 3, 4, 5, 6 }, &rest);
}
test "ring cursors occupy separate cache lines" {
    const Rb = RingBuffer(u8, 8);
    var rb = Rb.init();
    const head_addr = @intFromPtr(&rb.head);
    const tail_addr = @intFromPtr(&rb.tail);
    try std.testing.expectEqual(@as(usize, 0), head_addr % std.atomic.cache_line);
    try std.testing.expectEqual(@as(usize, 0), tail_addr % std.atomic.cache_line);
    try std.testing.expect(tail_addr - head_addr >= std.atomic.cache_line);
    const buffer_addr = @intFromPtr(&rb.buffer);
    try std.testing.expectEqual(@as(usize, 0), buffer_addr % std.atomic.cache_line);
}

const StressRing = RingBuffer(u64, 256);

fn stressProducer(ring: *StressRing, count: u64) void {
    var value: u64 = 0;
    while (value < count) {
        if (ring.push(value)) value += 1;
    }
}

fn stressConsumer(ring: *StressRing, count: u64, failed: *Atomic(bool)) void {
    var expected: u64 = 0;
    while (expected < count) {
        if (ring.pop()) |value| {
            if (value != expected) failed.store(true, .release);
            expected += 1;
        }
    }
}

test "concurrent producer and consumer preserve sequence across wraparound" {
    var ring = StressRing.init();
    var failed = Atomic(bool).init(false);
    const count: u64 = 100_000;
    const producer = try std.Thread.spawn(.{}, stressProducer, .{ &ring, count });
    const consumer = try std.Thread.spawn(.{}, stressConsumer, .{ &ring, count, &failed });
    producer.join();
    consumer.join();
    try std.testing.expect(!failed.load(.acquire));
    try std.testing.expect(ring.isEmpty());
}
test "arena aligns absolute addresses and tracks usage" {
    var arena = try Arena.init(std.testing.allocator, 512);
    defer arena.deinit();

    const a = arena.allocator();
    const bytes = try a.alignedAlloc(u8, .@"64", 17);
    try std.testing.expectEqual(@as(usize, 0), @intFromPtr(bytes.ptr) % 64);
    try std.testing.expect(arena.used() >= 17);
    try std.testing.expect(arena.used() <= 17 + 63);

    const aligned = try a.alignedAlloc(u8, .@"64", 8);
    try std.testing.expectEqual(@as(usize, 0), @intFromPtr(aligned.ptr) % 64);
}

test "arena exhaustion reset and zero-size validation" {
    try std.testing.expectError(error.InvalidSize, Arena.init(std.testing.allocator, 0));

    var arena = try Arena.init(std.testing.allocator, 64);
    defer arena.deinit();
    const a = arena.allocator();
    const first = try a.alloc(u8, 64);
    first[0] = 0xA5;
    try std.testing.expectError(error.OutOfMemory, a.alloc(u8, 1));

    arena.reset();
    const reused = try a.alloc(u8, 64);
    try std.testing.expectEqual(first.ptr, reused.ptr);
    try std.testing.expectEqual(@as(usize, 64), arena.used());
    try std.testing.expectEqual(@as(usize, 0), arena.remaining());
}
