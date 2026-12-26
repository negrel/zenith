//! Utils functions to prevent the compiler from optimizing code.

const std = @import("std");

/// A noop function used to prevent compiler to optimize ptr.
extern fn zenith_noop(ptr: *anyopaque) void;

/// A function that is opaque to the optimizer, used to prevent the compiler
/// from optimizing away computations in a benchmark.
///
/// `v` must be a runtime value with a representation that can be stored in
/// memory (not a comptime-only or zero-sized type).
///
/// Example:
///
/// ```zig
/// // Work will be executed at runtime even though it uses a constant
/// // argument.
/// work(blackBox(@as(usize, 128)));
/// ```
pub inline fn blackBox(v: anytype) @TypeOf(v) {
    var copy = v;
    _ = zenith_noop(@ptrCast(&copy));
    return copy;
}

pub const blackHole = std.mem.doNotOptimizeAway;

fn fnInfo(comptime F: type) std.builtin.Type.Fn {
    const info = @typeInfo(F);
    if (info != .@"fn")
        @compileError("optim.call expects a function, got " ++ @typeName(F));
    const f = info.@"fn";
    if (f.is_generic)
        @compileError("optim.call does not support generic functions or comptime parameters");
    if (f.attrs.varargs)
        @compileError("optim.call does not support variadic functions");
    return f;
}

fn ReturnType(comptime F: type) type {
    const f = fnInfo(F);
    return f.return_type orelse
        @compileError("optim.call does not support generic functions");
}

/// Calls `func` with `args` and prevents the compiler from optimizing the
/// arguments (using `blackBox()`).
///
/// Similar to the `@call` built-in, with these restrictions:
/// - `func` must be a concrete, non-generic, non-variadic function;
/// - `func` cannot have comptime parameters;
/// - `args` must be a tuple with the exact arguments of `func`.
pub fn call(
    comptime modifier: std.builtin.CallModifier,
    func: anytype,
    args: anytype,
) ReturnType(@TypeOf(func)) {
    const f = fnInfo(@TypeOf(func));
    const args_info = @typeInfo(@TypeOf(args));
    if (args_info != .@"struct" or !args_info.@"struct".is_tuple)
        @compileError("optim.call expects a tuple of arguments");
    if (args_info.@"struct".field_names.len != f.param_types.len)
        @compileError("optim.call argument count does not match function");

    const Args = std.meta.ArgsTuple(@TypeOf(func));
    var a: Args = undefined;
    inline for (@typeInfo(Args).@"struct".field_names, 0..) |f_name, i| {
        const T = @TypeOf(@field(a, f_name));
        @field(a, f_name) = blackBox(@as(T, args[i]));
    }

    return @call(modifier, func, a);
}

/// Same as `call` but returns void and prevents the compiler from optimizing
/// result returned by `func`.
pub fn voidCall(
    comptime modifier: std.builtin.CallModifier,
    func: anytype,
    args: anytype,
) void {
    const result = call(modifier, func, args);
    blackHole(result);
}

test "blackBox preserves value" {
    try std.testing.expectEqual(@as(u32, 42), blackBox(@as(u32, 42)));

    var x: u32 = 7;
    const p: *const u32 = &x;
    try std.testing.expectEqual(p, blackBox(p));

    const Pair = struct { a: u32, b: f64 };
    const pair: Pair = .{ .a = 1, .b = 2.5 };
    try std.testing.expectEqual(pair, blackBox(pair));

    var i: u32 = 0;
    while (i < 100) : (i += 1) {
        try std.testing.expectEqual(i, blackBox(i));
    }
}

fn add(a: u32, b: u32) u32 {
    return a + b;
}

test "call" {
    try std.testing.expectEqual(
        @as(u32, 5),
        call(.never_inline, add, .{ 2, 3 }),
    );
}
