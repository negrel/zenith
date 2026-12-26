const optim = @import("optim.zig");

fn double(n: usize) usize {
    return n * 2;
}

/// Must stay opaque to the optimizer: call zenith_noop, reload, call double.
export fn blackBoxFixture() usize {
    return optim.call(.never_inline, double, .{@as(usize, 2)});
}

/// Control: the optimizer should fold this to a constant.
export fn controlFixture() usize {
    return double(2);
}
