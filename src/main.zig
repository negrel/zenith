const std = @import("std");
const testing = std.testing;

const benchmarking = @import("./benchmarking/root.zig");

pub fn main(init: std.process.Init) !void {
    const arena = init.arena;

    var measurements: std.MultiArrayList(benchmarking.Measurement) =
        try .initCapacity(arena.allocator(), 100);

    benchmarking.run(init.io, struct {
        fn func(b: benchmarking.B) void {
            while (b.loop()) {
                const i = 10;
                std.mem.doNotOptimizeAway(i);
                std.mem.doNotOptimizeAway(fibIterative(i));
            }
        }
    }.func, .{ .measurements = &measurements });
    std.debug.print("iterative: {}\n", .{measurements.len});
    for (0..measurements.len) |i| {
        const m = measurements.get(i);
        std.debug.print("iter: {}\nduration: {f}\n", .{
            m.iter,
            m.duration,
        });
    }
    measurements.len = 0;

    benchmarking.run(init.io, struct {
        fn func(b: benchmarking.B) void {
            while (b.loop()) {
                const i = 10;
                std.mem.doNotOptimizeAway(i);
                std.mem.doNotOptimizeAway(fibRecursive(i));
            }
        }
    }.func, .{ .measurements = &measurements });
    std.debug.print("recursive: {}\n", .{measurements.len});
    for (0..measurements.len) |i| {
        const m = measurements.get(i);
        std.debug.print("iter: {}\nduration: {f}\n", .{
            m.iter,
            m.duration,
        });
    }
}

fn fibIterative(n: usize) usize {
    var prev: usize = 0;
    var curr: usize = 1;

    for (0..n) |_| {
        const tmp = curr;
        curr += prev;
        prev = tmp;
    }

    return prev;
}

test fibIterative {
    try testing.expectEqual(0, fibIterative(0));
    try testing.expectEqual(1, fibIterative(1));
    try testing.expectEqual(2, fibIterative(1));
    try testing.expectEqual(3, fibIterative(2));
}

fn fibRecursive(n: usize) usize {
    if (n < 2) return n;
    return fibRecursive(n - 1) + fibRecursive(n - 2);
}

test fibRecursive {
    try testing.expectEqual(0, fibRecursive(0));
    try testing.expectEqual(1, fibRecursive(1));
    try testing.expectEqual(2, fibRecursive(1));
    try testing.expectEqual(3, fibRecursive(2));
}
