const std = @import("std");

const expected = [_][]const u8{
    "optim_asm_fixture.controlFixture:",
    "mov\teax, 4",
    "optim_asm_fixture.double:",
    "lea\trax, [rdi + rdi]",
    "optim_asm_fixture.blackBoxFixture:",
    "call\tzenith_noop@PLT",
    "call\toptim_asm_fixture.double",
};

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len != 2) {
        std.debug.print("usage: {s} <asm-file>\n", .{args[0]});
        return error.InvalidArgs;
    }

    const assembly = try std.Io.Dir.cwd().readFileAlloc(
        init.io,
        args[1],
        init.arena.allocator(),
        .unlimited,
    );

    for (expected) |needle| {
        if (std.mem.indexOf(u8, assembly, needle) == null) {
            std.debug.print("assembly does not contain expected string: {s}\n", .{needle});
            return error.AsmCheckFailed;
        }
    }
}
