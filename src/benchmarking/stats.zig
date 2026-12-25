const std = @import("std");
const testing = std.testing;

/// Returns the median of the given sorted set of T.
/// If list contains an even number of values, median is computed via linear
/// interpolation.
///
/// Asserts that `set.len` > 0.
pub fn median(T: type, list: []const T) T {
    std.debug.assert(list.len > 0);
    const mid = list.len / 2;

    if (list.len % 2 == 0)
        return (list[mid -| 1] + list[mid]) / 2
    else
        return list[mid];
}

/// Returns the nearest-rank `p` percentile value of the given sorted list of
/// T.
/// Asserts that 0 < `p` < 100.
/// Asserts that `set.len` > 0.
pub fn percentile(T: type, list: []const T, p: u7) T {
    std.debug.assert(0 < p and p < 100);
    std.debug.assert(list.len > 0);
    return list[list.len * p / 100];
}

test percentile {
    {
        const list: []const f64 = &.{ 0, 1, 2, 3, 4, 5, 6, 7, 8, 9 };
        for (1..100) |p| {
            try testing.expectEqual(
                @as(f64, @floatFromInt(p / 10)),
                percentile(f64, list[0..], @intCast(p)),
            );
        }
    }
    {
        var list: [100]f64 = undefined;
        for (&list, 0..) |*l, i| l.* = @floatFromInt(i);

        for (1..100) |p| {
            try testing.expectEqual(
                @as(f64, @floatFromInt(p)),
                percentile(f64, list[0..], @intCast(p)),
            );
        }
    }

    {
        var list: [200]f64 = undefined;
        for (&list, 0..) |*l, i| l.* = @floatFromInt(i);

        for (1..100) |p| {
            try testing.expectEqual(
                @as(f64, @floatFromInt(2 * p)),
                percentile(f64, list[0..], @intCast(p)),
            );
        }
    }
}

/// Computes interquartile range of the given sorted list of T.
///
/// Asserts that `set.len` > 0.
pub fn iqr(
    T: type,
    sub: fn (a: T, b: T) T,
    list: []const T,
) T {
    std.debug.assert(list.len > 0);

    return sub(percentile(T, list, 75), percentile(T, list, 25));
}

test iqr {
    try testing.expectEqual(1, iqr(f64, opSub(f64), &.{ 1, 2 }));
    try testing.expectEqual(3, iqr(f64, opSub(f64), &.{ 1, 2, 5, 5 }));
}

/// Generates a function that substract values of type T using the `-`
/// operator.
pub fn opSub(T: type) fn (a: T, b: T) T {
    return struct {
        fn sub(a: T, b: T) T {
            return a - b;
        }
    }.sub;
}
