const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const library = b.addModule("spsc_ring", .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
    });

    const app_module = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
    });
    app_module.addImport("spsc_ring", library);

    const exe = b.addExecutable(.{
        .name = "spsc-ring",
        .root_module = app_module,
    });
    b.installArtifact(exe);

    const tests = b.addTest(.{ .root_module = library });
    const test_step = b.step("test", "Run ring-buffer and arena tests");
    test_step.dependOn(&b.addRunArtifact(tests).step);
}
