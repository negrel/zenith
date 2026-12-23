const std = @import("std");
const path = std.fs.path;

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const test_step = b.step("test", "Run tests");

    const mod = b.addModule("zenith", .{
        .target = target,
        .optimize = optimize,
        .root_source_file = b.path("src/benchmarking/root.zig"),
    });
    addTests(b, test_step, mod);
}

fn addTests(
    b: *std.Build,
    test_step: *std.Build.Step,
    m: *std.Build.Module,
) void {
    const name = moduleName(m);

    const tests = b.addTest(.{
        .root_module = m,
        .name = name,
    });

    const run_test = b.addRunArtifact(tests);
    const install = b.addInstallArtifact(tests, .{
        .dest_dir = .{ .override = .{ .custom = "tests" } },
        .dest_sub_path = name,
    });

    test_step.dependOn(&run_test.step);
    test_step.dependOn(&install.step);
}

fn moduleName(m: *std.Build.Module) []const u8 {
    return path.basename(
        path.dirname(m.root_source_file.?.src_path.sub_path).?,
    );
}
