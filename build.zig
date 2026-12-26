const std = @import("std");
const path = std.fs.path;

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const test_step = b.step("test", "Run tests");

    const noop = b.addLibrary(.{
        .linkage = .static,
        .name = "noop",
        .root_module = b.createModule(.{
            .target = target,
            .optimize = optimize,
            .root_source_file = b.path("src/noop/root.zig"),
        }),
    });
    noop.lto = .none; // Prevent link time optimization of noop function.
    b.installArtifact(noop);

    const mod = b.addModule("benchmarking", .{
        .target = target,
        .optimize = optimize,
        .root_source_file = b.path("src/benchmarking/root.zig"),
    });
    mod.linkLibrary(noop);
    addTests(b, test_step, mod);
    addAsmTest(b, test_step);
}

fn addAsmTest(
    b: *std.Build,
    test_step: *std.Build.Step,
) void {
    const fixture = b.addObject(.{
        .name = "optim_asm_fixture",
        .root_module = b.createModule(.{
            .target = b.resolveTargetQuery(.{
                .cpu_arch = .x86_64,
                .os_tag = .linux,
            }),
            .optimize = .ReleaseFast,
            .root_source_file = b.path("src/benchmarking/optim_asm_fixture.zig"),
        }),
    });

    const checker = b.addExecutable(.{
        .name = "optim_asm_check",
        .root_module = b.createModule(.{
            .target = b.graph.host,
            .optimize = .Debug,
            .root_source_file = b.path("src/benchmarking/optim_asm_check.zig"),
        }),
    });

    const run = b.addRunArtifact(checker);
    run.addFileArg(fixture.getEmittedAsm());
    run.has_side_effects = true;
    test_step.dependOn(&run.step);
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
