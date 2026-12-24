const std = @import("std");
const Io = std.Io;
const testing = std.testing;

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

const Instrument = struct {
    start: Io.Timestamp = undefined,

    pub fn startMeasurement(
        self: *Instrument,
        io: Io,
        c: Io.Clock,
    ) void {
        self.start = c.now(io);
    }

    pub fn stopMeasurement(
        self: *const Instrument,
        io: Io,
        c: Io.Clock,
        iter: usize,
    ) Measurement {
        return .{
            .duration = self.start.untilNow(io, c),
            .iter = iter,
        };
    }
};

/// A set of measured values.
pub const Measurement = struct {
    duration: Io.Duration,
    iter: usize,
};

/// Private benchmarking handle.
const Handle = struct {
    io: Io,
    clock: Io.Clock = .awake,
    instrument: Instrument = .{},
    measurements: *std.MultiArrayList(Measurement),

    iter: usize = 0,
    iter_target: usize = 0,

    /// Returns whether the benchmark should run another iteration.
    pub inline fn loop(self: *Handle) bool {
        // Fast path is inlined.
        if (self.iter < self.iter_target) {
            self.iter += 1;
            return true;
        }

        return self.loopSlowPath();
    }

    fn loopSlowPath(self: *Handle) bool {
        std.debug.assert(self.iter == self.iter_target);

        var goal = clock.getOrEstimatePrecision(self.io, self.clock);
        goal.nanoseconds *= 100;

        // Collect measurement.
        var duration: Io.Duration = .zero;
        if (self.iter_target > 0) {
            const measurement = self.instrument.stopMeasurement(
                self.io,
                self.clock,
                self.iter,
            );
            duration = measurement.duration;
            self.measurements.set(self.measurements.len - 1, measurement);
        } else {
            std.debug.assert(self.measurements.len == 0);
            std.debug.assert(self.measurements.capacity > 0);
            _ = self.measurements.addOneAssumeCapacity();
        }

        if (duration.nanoseconds >= goal.nanoseconds) {
            if (self.measurements.len == self.measurements.capacity)
                return false;
            _ = self.measurements.addOneAssumeCapacity();
        } else {
            self.iter_target = predictTargetIter(goal, self.iter, duration);
        }

        self.instrument.startMeasurement(self.io, self.clock);
        self.iter = 1;

        return true;
    }

    fn predictTargetIter(
        goal: Io.Duration,
        iter: usize,
        iter_dur: Io.Duration,
    ) usize {
        if (iter == 0)
            return 1;

        // Estimate number of iterations needed: iter_dur / (iter * goal)
        // We multiply first to reduce rounding error of integer arithmetic.
        var n: usize = @divCeil(
            @as(usize, @intCast(goal.nanoseconds)) * iter,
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

/// Benchmarking handle.
pub const B = struct {
    private: *anyopaque,

    pub inline fn loop(self: B) bool {
        const handle: *Handle = @ptrCast(@alignCast(self.private));
        return handle.loop();
    }
};

pub const RunOptions = struct {
    /// Pre-allocated list of measurement.
    measurements: *std.MultiArrayList(Measurement),
};

pub fn run(io: Io, func: fn (b: B) void, options: RunOptions) void {
    var handle: Handle = .{ .io = io, .measurements = options.measurements };
    const b: B = .{ .private = @ptrCast(@alignCast(&handle)) };
    @call(.never_inline, func, .{b});
    std.debug.assert(handle.iter_target > 0); // b.loop() not called.
    std.debug.assert(options.measurements.len == options.measurements.capacity); 
}

