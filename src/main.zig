const std = @import("std");

pub const Output = enum { rust, c };

pub const Options = struct {
    input: ?[]const u8 = null,
    paths: [@typeInfo(Output).@"enum".field_names.len]?[]const u8 = @splat(null),

    pub fn set(self: *Options, output: Output, path: []const u8) void {
        self.paths[@intCast(@backingInt(output))] = path;
    }

    pub fn get(self: Options, output: Output) ?[]const u8 {
        return self.paths[@intCast(@backingInt(output))];
    }

    pub fn any(self: Options) bool {
        for (self.paths) |path| {
            if (path != null) return true;
        }
        return false;
    }
};

pub fn main(init: std.process.Init) !void {
    const ffizz = @import("ffizz");
    const gpa = init.gpa;
    const io = init.io;

    var args = try init.minimal.args.iterateAllocator(gpa);
    defer args.deinit();
    _ = args.skip();

    const options = try parseArgs(&args);
    const input = options.input.?;

    const source = try std.Io.Dir.cwd().readFileAllocOptions(
        io,
        input,
        gpa,
        .unlimited,
        .of(u8),
        0,
    );
    defer gpa.free(source);

    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const allocator = arena.allocator();

    const module = try ffizz.parse.parse(allocator, source);

    if (!options.any()) {
        const rust = try ffizz.emit_rust.emit(allocator, module);
        try std.Io.File.stdout().writeStreamingAll(io, rust);
        return;
    }

    inline for (@typeInfo(Output).@"enum".field_names) |field_name| {
        const output = @field(Output, field_name);
        if (options.get(output)) |path| {
            const text = switch (output) {
                .rust => try ffizz.emit_rust.emit(allocator, module),
                .c => try ffizz.emit_c.emit(allocator, module),
            };
            try writeOutput(io, path, text);
        }
    }
}

fn parseArgs(args: anytype) !Options {
    var options: Options = .{};

    while (args.next()) |arg| {
        if (std.mem.startsWith(u8, arg, "--")) {
            const flag = arg[2..];
            const output = std.meta.stringToEnum(Output, flag) orelse {
                std.log.err("unknown output flag --{s}", .{flag});
                return error.UnknownFlag;
            };
            const path = args.next() orelse {
                std.log.err("missing path after --{s}", .{flag});
                return error.MissingPath;
            };
            options.set(output, path);
        } else {
            if (options.input != null) {
                std.log.err("multiple input files", .{});
                return error.MultipleInputs;
            }
            options.input = arg;
        }
    }

    if (options.input == null) {
        std.log.err("usage: ffizz <types.zig> [--rust path] [--c path]", .{});
        return error.MissingInput;
    }
    return options;
}

fn writeOutput(io: std.Io, path: []const u8, bytes: []const u8) !void {
    if (std.mem.eql(u8, path, "-")) {
        try std.Io.File.stdout().writeStreamingAll(io, bytes);
        return;
    }

    const file = try std.Io.Dir.cwd().createFile(io, path, .{});
    defer file.close(io);
    try file.writeStreamingAll(io, bytes);
}

test "flags round trip through enum names" {
    inline for (@typeInfo(Output).@"enum".field_names) |field_name| {
        const output = @field(Output, field_name);
        try std.testing.expectEqual(@as(?Output, output), std.meta.stringToEnum(Output, field_name));
    }
}
