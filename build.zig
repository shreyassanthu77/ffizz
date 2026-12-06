const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const ir_mod = b.addModule("ir", .{
        .root_source_file = b.path("src/ir.zig"),
        .target = target,
        .optimize = optimize,
    });

    const parse_mod = b.addModule("parse", .{
        .root_source_file = b.path("src/parse.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "ir", .module = ir_mod },
        },
    });

    const emit_rust_mod = b.addModule("emit_rust", .{
        .root_source_file = b.path("src/emit_rust.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "ir", .module = ir_mod },
        },
    });

    const ffizz_mod = b.addModule("ffizz", .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "ir", .module = ir_mod },
            .{ .name = "parse", .module = parse_mod },
            .{ .name = "emit_rust", .module = emit_rust_mod },
        },
    });

    const exe = b.addExecutable(.{
        .name = "ffizz",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "ffizz", .module = ffizz_mod },
            },
        }),
    });
    b.installArtifact(exe);

    const run_cmd = b.addRunArtifact(exe);
    run_cmd.step.dependOn(b.getInstallStep());
    run_cmd.addPassthruArgs();
    const run_step = b.step("run", "Run ffizz");
    run_step.dependOn(&run_cmd.step);

    const tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/root.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "ir", .module = ir_mod },
                .{ .name = "parse", .module = parse_mod },
                .{ .name = "emit_rust", .module = emit_rust_mod },
            },
        }),
    });
    const run_tests = b.addRunArtifact(tests);
    const test_step = b.step("test", "Run tests");
    test_step.dependOn(&run_tests.step);
}
