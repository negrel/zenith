const std = @import("std");

/// A comptime interface to a performance metric.
pub fn Metric(M: type) type {
    return struct {
        inner: M,

        const Self = @This();
        pub const Sample = M.Sample;

        // Start / resume recording of metrics.
        pub fn start(self: Metric) void {
            self.inner.start();
        }

        // Stop / pause recording of metrics.
        pub fn stop(self: Metric) void {
            self.inner.stop();
        }
    };
}

/// High precision time metric.
pub fn Time(clock: type) type {
    return struct {
        previous: std.Io.Timestamp = undefined,
        sample: Sample = .zero,

        const Self = @This();
        pub const Sample = std.Io.Duration;

        pub fn start(self: *Self) void {
            self.previous = clock.now();
        }

        fn stop(self: *Self) void {
            self.sample.nanoseconds += self.previous
                .durationTo(clock.now())
                .toNanoseconds();
        }
    };
}

test Time {
    const clock = @import("./clock.zig");

    const static_clock = clock.static(&.{
        .fromNanoseconds(1), // start
        // sleep 3ns
        .fromNanoseconds(4), // stop
        // sleep 10ns
        .fromNanoseconds(14), // start
        .fromNanoseconds(17), // stop
    });

    var t: Time(static_clock) = .{};

    t.start();
    // sleep 3ns
    t.stop();
    // sleep 10ns
    t.start();
    t.stop();

    try std.testing.expect(t.sample.toNanoseconds() == 6);
}

/// Performance metric for Linux.
pub const LinuxPerf = struct {
    leader: usize,
    fds: [counters.len]std.os.linux.fd_t,
    sample: Sample,

    const Self = @This();

    const PERF = std.os.linux.PERF;
    const Counter = struct {
        name: []const u8,
        config: PERF.COUNT.HW,
    };

    const counters = [_]Counter{
        .{ .name = "cpu_cycles", .config = PERF.COUNT.HW.CPU_CYCLES },
        .{ .name = "instructions", .config = PERF.COUNT.HW.INSTRUCTIONS },
        .{
            .name = "cache_references",
            .config = PERF.COUNT.HW.CACHE_REFERENCES,
        },
        .{ .name = "cache_misses", .config = PERF.COUNT.HW.CACHE_MISSES },
        .{ .name = "branch_misses", .config = PERF.COUNT.HW.BRANCH_MISSES },
    };

    pub const Sample = struct {
        cpu_cycles: u64,
        instructions: u64,
        cache_references: u64,
        cache_misses: u64,
        branch_misses: u64,

        const zero: Sample = .{
            .cpu_cycles = 0,
            .instructions = 0,
            .cache_references = 0,
            .cache_misses = 0,
            .branch_misses = 0,
        };
    };

    pub fn init() Self {
        var self: Self = .{
            .leader = 0,
            .fds = @splat(-1),
            .sample = .zero,
        };

        // Open perf events fds.
        for (counters, &self.fds) |ctr, *fd| {
            var attr: std.os.linux.perf_event_attr = .{
                .type = PERF.TYPE.HARDWARE,
                .config = @backingInt(ctr.config),
                .flags = .{
                    .disabled = true,
                    .inherit = true,
                    .exclude_kernel = true, // need root permission
                    .exclude_hv = true,
                    .enable_on_exec = true,
                },
            };
            fd.* = std.posix.perf_event_open(
                &attr,
                0, // observe this PID.
                -1, // observe all CPUs.
                self.fds[self.leader], // Define a group leader.
                PERF.FLAG.FD_CLOEXEC,
            ) catch |err| {
                std.log.warn(
                    "ignoring open perf event error for counter '{s}': {s}",
                    .{ ctr.name, @errorName(err) },
                );

                // Change leader.
                if (&self.fds[self.leader] == fd) self.leader += 1;

                continue;
            };
        }

        return self;
    }

    pub fn start(self: *Self) void {
        if (self.leader < self.fds.len) {
            // Reset counters.
            _ = std.os.linux.ioctl(
                self.fds[self.leader],
                PERF.EVENT_IOC.RESET,
                PERF.IOC_FLAG_GROUP,
            );
            // Enable counters.
            _ = std.os.linux.ioctl(
                self.fds[self.leader],
                PERF.EVENT_IOC.ENABLE,
                PERF.IOC_FLAG_GROUP,
            );
        }
    }

    pub fn stop(self: *Self) void {
        // Disable counters.
        if (self.leader < self.fds.len)
            _ = std.os.linux.ioctl(
                self.fds[self.leader],
                PERF.EVENT_IOC.DISABLE,
                PERF.IOC_FLAG_GROUP,
            );

        // Collect values.
        inline for (counters, self.fds) |ctr, fd| {
            if (fd >= 0) {
                const sample = &@field(self.sample, ctr.name);
                var counter: @TypeOf(sample.*) = undefined;

                if (std.posix.read(
                    fd,
                    std.mem.asBytes(&counter),
                )) |read| {
                    std.debug.assert(read == @sizeOf(@TypeOf(counter)));
                    sample.* += counter;
                } else |err| {
                    std.log.warn(
                        "ignoring failed to read perf event for counter '{s}': {s}",
                        .{ ctr.name, @errorName(err) },
                    );
                }
            }
        }
    }
};

/// Allocation metrics for benchmarks.
pub const Alloc = struct {
    started: bool = false,
    sample: Sample = .zero,

    pub const Sample = struct {
        pub const zero: Sample = .{
            .count = 0,
            .bytes = 0,
        };

        count: usize,
        bytes: usize,
    };

    pub fn start(self: *Alloc) void {
        self.started = true;
    }

    pub fn stop(self: *Alloc) void {
        self.started = false;
    }

    pub fn reportAlloc(self: *Alloc, bytes: usize) void {
        if (!self.started) return;
        self.sample.count += 1;
        self.sample.bytes += bytes;
    }
};
