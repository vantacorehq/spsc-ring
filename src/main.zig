const std = @import("std");
const ringbuf = @import("spsc_ring");

pub fn main(_: std.process.Init) void {
    std.debug.print("spsc-ring ready\n", .{});
    var rb = ringbuf.RingBuffer(u64, 32).init();
    _ = rb.pushSlice(&.{ 7, 8, 9 });
    while (rb.pop()) |value| {
        std.debug.print("{d} ", .{value});
    }
    std.debug.print("\n", .{});
}
