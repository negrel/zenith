const std = @import("std");
const Io = std.Io;
const testing = std.testing;

pub const stats = @import("./stats.zig");
pub const optim = @import("./optim.zig");

test {
    testing.refAllDecls(@This());
    _ = clock;
}

const clock = struct {
    /// Estimate clock precision (smallest non zero observable duration).
    fn estimatePrecision(io: Io, c: Io.Clock) Io.Duration {
        var min: Io.Duration = .max;

        var i: usize = 0;
        var iter: usize = 0;
        while (i < 100) {
            const start = c.now(io);
            for (0..iter) |j| std.mem.doNotOptimizeAway(j);
            const dur = start.untilNow(io, c);

            if (dur.nanoseconds > 0 and dur.nanoseconds < min.nanoseconds) {
                min = dur;
                i = 0;
                iter = 0;
            }
            i += 1;
        }

        return min;
    }

    test estimatePrecision {
        const prec = estimatePrecision(testing.io, .awake);
        try testing.expect(0 < prec.nanoseconds);
        // bro, buy a better computer...
        try testing.expect(std.time.ns_per_ms > prec.nanoseconds);
    }

    /// Returns globally cached clock precision. On first call, clock precision
    /// is estimated and saved.
    ///
    /// A single `std.Io.Clock` is cached at a time.
    pub fn getOrEstimatePrecision(io: Io, c: Io.Clock) Io.Duration {
        const cache = struct {
            const Value = struct {
                clock: Io.Clock,
                precision: Io.Duration,
            };
            var value: ?Value = null;
        };
        if (cache.value) |v|
            if (v.clock == c) return v.precision;
        const prec = estimatePrecision(io, c);
        cache.value = .{ .clock = c, .precision = prec };
        return prec;
    }

    test getOrEstimatePrecision {
        try testing.expectEqual(
            getOrEstimatePrecision(testing.io, .awake),
            getOrEstimatePrecision(testing.io, .awake),
        );
    }
};

/// Private benchmarking handle.
const Handle = struct {
    io: Io,
    clock: Io.Clock = .awake,
    sample_start: Io.Timestamp = undefined,
    iter: usize = 0,

    fn loop(self: *Handle) bool {
        // Reset timer no matter the outcome as benchmark may want continue to
        // collect sample.
        defer self.resetTimer();

        var duration: Io.Duration = .zero;
        if (self.iter > 0)
            duration = self.sample_start.untilNow(self.io, self.clock);

        if (duration.nanoseconds >= self.goal().nanoseconds)
            return false
        else
            self.iter = predictTargetIter(self.goal(), self.iter, duration);

        return true;
    }

    fn resetTimer(self: *Handle) void {
        self.sample_start = self.clock.now(self.io);
    }

    fn goal(self: *const Handle) Io.Duration {
        var dur = clock.getOrEstimatePrecision(self.io, self.clock);
        // Target at least 100 clock ticks to keep measurement error below 1%.
        dur.nanoseconds *= 100;
        return dur;
    }

    fn elapsed(self: *Handle) ?Io.Duration {
        const dur = self.sample_start.untilNow(self.io, self.clock);
        if (dur.nanoseconds >= self.goal().nanoseconds) return dur;
        return null;
    }

    fn predictTargetIter(
        g: Io.Duration,
        iter: usize,
        iter_dur: Io.Duration,
    ) usize {
        if (iter == 0)
            return 1;

        // Estimate number of iterations needed: iter_dur / (iter * goal)
        // We multiply first to reduce rounding error of integer arithmetic.
        var n: usize = @divCeil(
            @as(usize, @intCast(g.nanoseconds)) * iter,
            @as(usize, @intCast(iter_dur.nanoseconds)),
        );

        // Run more iterations than we think we need (120%).
        n += n / 5;

        // Don't grow too fast.
        n = @min(n, 100 *| iter);

        // Be sure to run at least one more than last time.
        n = @max(n, iter + 1);

        // Hard limit nuber of iterations to 1e9.
        n = @min(n, 1_000_000_000);

        return n;
    }
};

/// Handle passed to benchmarked functions.
///
/// ```zig
/// fn bench(b: B) void {
///     // Setup benchmark...
///     while (b.sample()) { // outer / sample loop
///         // Setup sample...
///         for (0..b.iter()) |_| { // inner / iter loop
///             // code to measure...
///         }
///         // Register sample metrics.
///         // Cleanup sample...
///     }
///     // Clean up benchmark...
/// }
/// ```
pub const B = struct {
    private: *anyopaque,

    /// Returns whether sample loop should continue.
    pub inline fn loop(self: B) bool {
        const handle: *Handle = @ptrCast(@alignCast(self.private));
        return handle.loop();
    }

    /// Returns number of iterations that must be performed within the sample
    /// loop.
    pub inline fn iter(self: B) usize {
        const handle: *Handle = @ptrCast(@alignCast(self.private));
        return handle.iter;
    }

    /// Reset current sample timer.
    ///
    /// This function should only be called from the outer loop.
    pub inline fn resetTimer(self: B) void {
        const handle: *Handle = @ptrCast(@alignCast(self.private));
        return handle.resetTimer();
    }

    /// Return elapsed time since start of sample if inner loop was long
    /// enough.
    ///
    /// This function should only be called from the outer loop.
    pub inline fn elapsed(self: B) ?Io.Duration {
        const handle: *Handle = @ptrCast(@alignCast(self.private));
        return handle.elapsed();
    }
};

/// Run benchmark function with an initialized benchmark handle.
pub fn run(
    io: Io,
    ctx: anytype,
    func: fn (ctx: @TypeOf(ctx), b: B) void,
) void {
    var handle: Handle = .{ .io = io };
    const b: B = .{ .private = @ptrCast(@alignCast(&handle)) };
    optim.call(.never_inline, func, .{ ctx, b });
    std.debug.assert(handle.iter > 0); // b.loop() not called.
}
