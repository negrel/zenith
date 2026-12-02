const std = @import("std");

test {
    std.testing.refAllDecls(@This());
}

/// A comptime interface to a performance metric.
pub fn Metric(M: type) type {
    return struct {
        inner: M,

        const Self = @This();
        pub const Sample = M.Sample;

        // Start / resume recording of metrics.
        pub fn start(self: *Metric) void {
            self.inner.start();
        }

        // Stop / pause recording of metrics.
        pub fn stop(self: *Metric) void {
            self.inner.stop();
        }
    };
}

/// A group of metrics.
pub fn Group(Metrics: type) type {
    const ti = @typeInfo(Metrics).@"struct";

    return struct {
        started: bool = false,
        metrics: Metrics = .{},

        const Self = @This();

        pub fn start(self: *Self) void {
            if (self.started) return;
            self.started = true;
            inline for (ti.field_names) |f_name|
                @field(self.metrics, f_name).start();
        }

        pub fn stop(self: *Self) void {
            if (!self.started) return;
            self.started = false;
            inline for (ti.field_names) |f_name|
                @field(self.metrics, f_name).stop();
        }
    };
}

test Group {
    const clock = @import("./clock.zig");

    const static_clock1 = clock.static(&.{
        .fromNanoseconds(1), // start
        // sleep 3ns
        .fromNanoseconds(4), // stop
        // sleep 10ns
        .fromNanoseconds(14), // start
        .fromNanoseconds(17), // stop
    });
    const static_clock2 = clock.static(&.{
        .fromNanoseconds(0), // start
        // sleep 1ns
        .fromNanoseconds(1), // stop
        // sleep 10ns
        .fromNanoseconds(11), // start
        .fromNanoseconds(17), // stop
    });

    const G = Group(struct {
        time1: Time(static_clock1) = .{},
        time2: Time(static_clock2) = .{},
    });

    var group: G = .{};
    group.start();
    group.start(); // ignored
    group.stop();
    group.stop(); // ignored

    try std.testing.expectEqual(3, group.metrics.time1.sample.toNanoseconds());
    try std.testing.expectEqual(1, group.metrics.time2.sample.toNanoseconds());

    group.start();
    group.stop();

    try std.testing.expectEqual(6, group.metrics.time1.sample.toNanoseconds());
    try std.testing.expectEqual(7, group.metrics.time2.sample.toNanoseconds());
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

/// A std.mem.Allocator implementation that collect metrics about allocation.
pub const Alloc = struct {
    backing_allocator: std.mem.Allocator = std.testing.allocator,
    sample: Sample = .zero,

    const Self = @This();
    pub const Sample = struct {
        pub const zero: Sample = .{
            .count = 0,
            .bytes = 0,
        };

        count: usize,
        bytes: usize,
    };

    pub fn start(_: *Self) void {}
    pub fn stop(_: *Self) void {}

    pub fn allocator(self: *Self) std.mem.Allocator {
        return .{
            .ptr = self,
            .vtable = &.{
                .alloc = &alloc,
                .free = &free,
                .remap = &remap,
                .resize = &resize,
            },
        };
    }

    fn reportAlloc(self: *Self, allocated: usize) void {
        self.sample.count += @intFromBool(allocated > 0);
        self.sample.bytes += allocated;
    }

    fn alloc(
        ptr: *anyopaque,
        len: usize,
        alignment: std.mem.Alignment,
        ret_addr: usize,
    ) ?[*]u8 {
        const self: *Self = @ptrCast(@alignCast(ptr));
        const alloc_ptr = self.backing_allocator.rawAlloc(
            len,
            alignment,
            ret_addr,
        );
        if (alloc_ptr) |_| {
            self.reportAlloc(len);
        }
        return alloc_ptr;
    }

    test alloc {
        var buffer: [4096]u8 = undefined;
        var buf_alloc: std.heap.FixedBufferAllocator = .init(buffer[0..]);

        var metric = Alloc{
            .backing_allocator = buf_alloc.allocator(),
        };
        const gpa = metric.allocator();

        try std.testing.expectEqual(0, metric.sample.count);
        try std.testing.expectEqual(0, metric.sample.bytes);

        gpa.destroy(try gpa.create(struct {}));
        try std.testing.expectEqual(0, metric.sample.count);
        try std.testing.expectEqual(0, metric.sample.bytes);

        gpa.destroy(try gpa.create(bool));
        try std.testing.expectEqual(1, metric.sample.count);
        try std.testing.expectEqual(@sizeOf(bool), metric.sample.bytes);

        gpa.destroy(try gpa.create(bool));
        try std.testing.expectEqual(2, metric.sample.count);
        try std.testing.expectEqual(2 * @sizeOf(bool), metric.sample.bytes);

        gpa.destroy(try gpa.create(u64));
        try std.testing.expectEqual(3, metric.sample.count);
        try std.testing.expectEqual(
            2 * @sizeOf(bool) + @sizeOf(u64),
            metric.sample.bytes,
        );
    }

    fn free(
        ptr: *anyopaque,
        memory: []u8,
        alignment: std.mem.Alignment,
        ret_addr: usize,
    ) void {
        const self: *Self = @ptrCast(@alignCast(ptr));
        return self.backing_allocator.vtable.free(
            self.backing_allocator.ptr,
            memory,
            alignment,
            ret_addr,
        );
    }

    test free {
        var buffer: [4096]u8 = undefined;
        // Resize always succeed when resized pointer is the last allocated.
        var buf_alloc: std.heap.FixedBufferAllocator = .init(buffer[0..]);

        var metric: Alloc = .{
            .backing_allocator = buf_alloc.allocator(),
        };
        const gpa = metric.allocator();

        const slice = try buf_alloc.allocator().alloc(u8, 1);

        try std.testing.expectEqual(0, metric.sample.count);
        try std.testing.expectEqual(0, metric.sample.bytes);

        gpa.free(slice);

        try std.testing.expectEqual(0, metric.sample.count);
        try std.testing.expectEqual(0, metric.sample.bytes);
    }

    fn resize(
        ptr: *anyopaque,
        memory: []u8,
        alignment: std.mem.Alignment,
        new_len: usize,
        ret_addr: usize,
    ) bool {
        const self: *Self = @ptrCast(@alignCast(ptr));
        const resized = self.backing_allocator.rawResize(
            memory,
            alignment,
            new_len,
            ret_addr,
        );
        if (resized)
            self.reportAlloc(new_len -| memory.len);
        return resized;
    }

    test resize {
        var buffer: [4096]u8 = undefined;
        // Resize always succeed when resized pointer is the last allocated.
        var buf_alloc: std.heap.FixedBufferAllocator = .init(buffer[0..]);

        var metric: Alloc = .{
            .backing_allocator = buf_alloc.allocator(),
        };
        const gpa = metric.allocator();

        var slice = try buf_alloc.allocator().alloc(u8, 1);

        try std.testing.expectEqual(0, metric.sample.count);
        try std.testing.expectEqual(0, metric.sample.bytes);

        try std.testing.expect(gpa.resize(slice, 1));
        try std.testing.expectEqual(0, metric.sample.count);
        try std.testing.expectEqual(0, metric.sample.bytes);

        try std.testing.expect(gpa.resize(slice, 2));
        slice.len = 2;
        try std.testing.expectEqual(1, metric.sample.count);
        try std.testing.expectEqual(1, metric.sample.bytes);

        try std.testing.expect(gpa.resize(slice, 4));
        slice.len = 4;
        try std.testing.expectEqual(2, metric.sample.count);
        try std.testing.expectEqual(3, metric.sample.bytes);

        try std.testing.expect(gpa.resize(slice, 8));
        slice.len = 8;
        try std.testing.expectEqual(3, metric.sample.count);
        try std.testing.expectEqual(7, metric.sample.bytes);

        try std.testing.expect(gpa.resize(slice, 4));
        slice.len = 4;
        try std.testing.expectEqual(3, metric.sample.count);
        try std.testing.expectEqual(7, metric.sample.bytes);

        try std.testing.expect(gpa.resize(slice, 0));
        try std.testing.expectEqual(3, metric.sample.count);
        try std.testing.expectEqual(7, metric.sample.bytes);

        try std.testing.expect(!gpa.resize(slice, 2 * buffer.len));
        try std.testing.expectEqual(3, metric.sample.count);
        try std.testing.expectEqual(7, metric.sample.bytes);
    }

    fn remap(
        ptr: *anyopaque,
        memory: []u8,
        alignment: std.mem.Alignment,
        new_len: usize,
        ret_addr: usize,
    ) ?[*]u8 {
        const self: *Self = @ptrCast(@alignCast(ptr));

        const delta = new_len -| memory.len;
        const remap_ptr = self.backing_allocator.rawRemap(
            memory,
            alignment,
            new_len,
            ret_addr,
        );
        if (remap_ptr != null)
            self.reportAlloc(delta);
        return remap_ptr;
    }

    test remap {
        var buffer: [4096]u8 = undefined;
        // Remap always succeed when resized pointer is the last allocated.
        var buf_alloc: std.heap.FixedBufferAllocator = .init(buffer[0..]);

        var metric: Alloc = .{
            .backing_allocator = buf_alloc.allocator(),
        };
        const gpa = metric.allocator();

        var slice = try buf_alloc.allocator().alloc(u8, 1);

        try std.testing.expectEqual(0, metric.sample.count);
        try std.testing.expectEqual(0, metric.sample.bytes);

        slice = gpa.remap(slice, 1).?;
        try std.testing.expectEqual(0, metric.sample.count);
        try std.testing.expectEqual(0, metric.sample.bytes);

        slice = gpa.remap(slice, 2).?;
        try std.testing.expectEqual(1, metric.sample.count);
        try std.testing.expectEqual(1, metric.sample.bytes);

        slice = gpa.remap(slice, 4).?;
        try std.testing.expectEqual(2, metric.sample.count);
        try std.testing.expectEqual(3, metric.sample.bytes);

        slice = gpa.remap(slice, 8).?;
        try std.testing.expectEqual(3, metric.sample.count);
        try std.testing.expectEqual(7, metric.sample.bytes);

        slice = gpa.remap(slice, 4).?;
        try std.testing.expectEqual(3, metric.sample.count);
        try std.testing.expectEqual(7, metric.sample.bytes);

        try std.testing.expectEqual(null, gpa.remap(slice, 2 * buffer.len));
        try std.testing.expectEqual(3, metric.sample.count);
        try std.testing.expectEqual(7, metric.sample.bytes);

        slice = gpa.remap(slice, 0).?;
        try std.testing.expectEqual(3, metric.sample.count);
        try std.testing.expectEqual(7, metric.sample.bytes);
    }
};
