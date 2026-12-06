const std = @import("std");
const ir = @import("ir.zig");
const parser = @import("parse.zig");
const emit_rust = @import("emit_rust.zig");
const emit_c = @import("emit_c.zig");

pub const Output = @import("output.zig").Output;
pub const Module = ir.Module;

pub const Parsed = struct {
    /// The parsed type declarations.
    module: Module,
    /// Internal parse arena; freed by `deinit`.
    arena: std.heap.ArenaAllocator,

    /// Frees all memory allocated while parsing.
    pub fn deinit(self: *Parsed) void {
        self.arena.deinit();
    }

    /// Emits the parsed module. The returned slice is owned by the caller.
    pub fn emit(
        self: *const Parsed,
        allocator: std.mem.Allocator,
        output: Output,
    ) ![]u8 {
        return switch (output) {
            .rust => emit_rust.emit(allocator, self.module),
            .c => emit_c.emit(allocator, self.module),
        };
    }
};

/// Parses Zig FFI type declarations from `source`. Call `Parsed.deinit` when done.
///
/// A file with top-level fields is emitted as a struct named by its
/// `pub const name = @This();` declaration. Use `parseFile` when there is no
/// such declaration and the file stem should name it.
pub fn parse(allocator: std.mem.Allocator, source: [:0]const u8) !Parsed {
    return parseName(allocator, source, null);
}

/// Reads and parses a Zig source file. If the file has top-level fields and no
/// `@This()` declaration, the file stem names the struct.
pub fn parseFile(
    allocator: std.mem.Allocator,
    io: std.Io,
    path: []const u8,
) !Parsed {
    const source = try std.Io.Dir.cwd().readFileAllocOptions(
        io,
        path,
        allocator,
        .unlimited,
        .of(u8),
        0,
    );
    defer allocator.free(source);

    const name = try fileStem(allocator, path);
    defer allocator.free(name);

    return parseName(allocator, source, name);
}

fn parseName(
    allocator: std.mem.Allocator,
    source: [:0]const u8,
    name: ?[]const u8,
) !Parsed {
    var arena = std.heap.ArenaAllocator.init(allocator);
    errdefer arena.deinit();

    const module = try parser.parseNamed(arena.allocator(), source, name);
    return .{ .module = module, .arena = arena };
}

fn fileStem(allocator: std.mem.Allocator, path: []const u8) ![]u8 {
    const base = std.fs.path.basename(path);
    const extension = std.fs.path.extension(base);
    const stem = base[0 .. base.len - extension.len];

    var name: std.ArrayList(u8) = .empty;
    defer name.deinit(allocator);

    if (stem.len == 0 or std.ascii.isDigit(stem[0])) {
        try name.append(allocator, '_');
    }
    for (stem) |c| {
        try name.append(allocator, if (std.ascii.isAlphanumeric(c) or c == '_') c else '_');
    }

    return name.toOwnedSlice(allocator);
}

test {
    _ = parser;
    _ = emit_rust;
    _ = emit_c;
}

test "parse and emit" {
    const source =
        \\pub const flags = packed struct(u8) {
        \\    a: bool,
        \\    b: u7,
        \\};
    ;

    var parsed = try parse(std.testing.allocator, source);
    defer parsed.deinit();

    const rust = try parsed.emit(std.testing.allocator, .rust);
    defer std.testing.allocator.free(rust);
    try std.testing.expect(std.mem.indexOf(u8, rust, "pub struct flags") != null);

    const c = try parsed.emit(std.testing.allocator, .c);
    defer std.testing.allocator.free(c);
    try std.testing.expect(std.mem.indexOf(u8, c, "struct flags") != null);
    _ = parsed.module;
}

test "parseFile falls back to the file stem" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    try tmp.dir.writeFile(std.testing.io, .{
        .sub_path = "widget.zig",
        .data = "value: u8,\n",
    });
    const path = try tmp.dir.realPathFileAlloc(
        std.testing.io,
        "widget.zig",
        std.testing.allocator,
    );
    defer std.testing.allocator.free(path);

    var parsed = try parseFile(std.testing.allocator, std.testing.io, path);
    defer parsed.deinit();

    const rust = try parsed.emit(std.testing.allocator, .rust);
    defer std.testing.allocator.free(rust);
    try std.testing.expect(std.mem.indexOf(u8, rust, "pub struct widget") != null);

    const c = try parsed.emit(std.testing.allocator, .c);
    defer std.testing.allocator.free(c);
    try std.testing.expect(std.mem.indexOf(u8, c, "struct widget") != null);
}

test "file stem sanitizes to an identifier" {
    const name = try fileStem(std.testing.allocator, "src/my-types.2.zig");
    defer std.testing.allocator.free(name);
    try std.testing.expectEqualStrings("my_types_2", name);
}
