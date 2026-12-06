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

/// Parses Zig FFI type declarations. Call `Parsed.deinit` when done.
pub fn parse(allocator: std.mem.Allocator, source: [:0]const u8) !Parsed {
    var arena = std.heap.ArenaAllocator.init(allocator);
    errdefer arena.deinit();

    const module = try parser.parse(arena.allocator(), source);
    return .{ .module = module, .arena = arena };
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
