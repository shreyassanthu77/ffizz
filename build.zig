const std = @import("std");
const cli = @import("src/main.zig");

pub const Output = cli.Output;

pub const Ffizz = struct {
    b: *std.Build,
    artifact: *std.Build.Step.Compile,
    cache: *Cache,

    pub fn gen(
        self: Ffizz,
        source: std.Build.LazyPath,
        output: Output,
    ) std.Build.LazyPath {
        const gop = self.cache.runs.getOrPut(
            self.b.graph.arena,
            sourceKey(self.b, source),
        ) catch @panic("OOM");

        if (!gop.found_existing) {
            const run = self.b.addRunArtifact(self.artifact);
            run.addFileArg(source);
            gop.value_ptr.* = run;
        }

        const run = gop.value_ptr.*;
        run.addArg(self.b.fmt("--{s}", .{@tagName(output)}));

        return switch (output) {
            .rust => run.addOutputFileArg2("types.rs", .{}),
            .c => run.addOutputFileArg2("types.h", .{}),
        };
    }
};

const Cache = struct {
    runs: std.StringHashMapUnmanaged(*std.Build.Step.Run) = .empty,
};

pub fn init(b: *std.Build) Ffizz {
    const dep = b.dependencyFromBuildZig(@This(), .{
        .target = b.graph.host,
        .optimize = .Debug,
    });

    const cache = b.graph.arena.create(Cache) catch @panic("OOM");
    cache.* = .{};

    return .{
        .b = b,
        .artifact = dep.artifact("ffizz"),
        .cache = cache,
    };
}

fn sourceKey(b: *std.Build, source: std.Build.LazyPath) []const u8 {
    return switch (source) {
        .src_path => |sp| b.fmt("src:{x}:{s}", .{ @intFromPtr(sp.owner), sp.sub_path }),
        .generated => |gen| b.fmt("gen:{d}:{d}:{s}", .{
            @backingInt(gen.index),
            gen.up,
            gen.sub_path,
        }),
        .cwd_relative => |path| b.fmt("cwd:{s}", .{path}),
        .relative => |rel| b.fmt("rel:{s}:{s}", .{ @tagName(rel.base), rel.sub_path }),
        .dependency => |dep| b.fmt("dep:{x}:{s}", .{
            @intFromPtr(dep.dependency),
            dep.sub_path,
        }),
    };
}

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

    const emit_c_mod = b.addModule("emit_c", .{
        .root_source_file = b.path("src/emit_c.zig"),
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
            .{ .name = "emit_c", .module = emit_c_mod },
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

    const test_step = b.step("test", "Run tests");

    const lib_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/root.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "ir", .module = ir_mod },
                .{ .name = "parse", .module = parse_mod },
                .{ .name = "emit_rust", .module = emit_rust_mod },
                .{ .name = "emit_c", .module = emit_c_mod },
            },
        }),
    });
    test_step.dependOn(&b.addRunArtifact(lib_tests).step);

    const cli_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "ffizz", .module = ffizz_mod },
            },
        }),
    });
    test_step.dependOn(&b.addRunArtifact(cli_tests).step);
}
