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

test "doc comments follow declarations and members in both outputs" {
    const gpa = std.testing.allocator;
    var parsed = try parse(gpa,
        \\//! A file-level note.
        \\// Internal implementation note.
        \\/// Shared payload.
        \\///
        \\/// Check the tag first.
        \\pub const Data = extern union {
        \\    /// A flag.
        \\    flag: bool,
        \\    number: u8,
        \\};
        \\/// Syntax kind.
        \\pub const Tag = enum(u8) {
        \\    /// Numeric payload.
        \\    number,
        \\    const ffizz = .{ .rust_case = .pascal };
        \\};
        \\pub const Flags = packed struct(u8) {
        \\    /// First bit.
        \\    first: bool,
        \\    _: u7,
        \\};
        \\/// An index.
        \\pub const Index = u32;
        \\/// A handle.
        \\pub const Handle = opaque {};
    );
    defer parsed.deinit();
    inline for ([_]Output{ .rust, .c }) |output| {
        const text = try parsed.emit(gpa, output);
        defer gpa.free(text);
        for ([_][]const u8{
            "//! A file-level note.",
            "/// Shared payload.\n///\n/// Check the tag first.",
            "/// Syntax kind.",
            "/// An index.",
            "/// A handle.",
            if (output == .rust) "/// A flag.\n    pub flag: bool" else "/// A flag.\n    bool flag;",
            if (output == .rust) "/// Numeric payload.\n    Number = 0" else "/// Numeric payload.\n    number = 0",
            if (output == .rust) "/// First bit.\n    #[inline]\n    pub const fn first" else "/// First bit.\n    uint8_t first : 1;",
        }) |expected| try std.testing.expect(std.mem.indexOf(u8, text, expected) != null);
        try std.testing.expect(std.mem.indexOf(u8, text, "Internal implementation note") == null);
    }
}

test "reserved member names stay usable across languages" {
    const gpa = std.testing.allocator;
    var parsed = try parse(gpa,
        \\pub const Data = extern union { super: u8, class: u8, @"type": u8 };
    );
    defer parsed.deinit();
    const rust = try parsed.emit(gpa, .rust);
    defer gpa.free(rust);
    const c = try parsed.emit(gpa, .c);
    defer gpa.free(c);
    try std.testing.expect(std.mem.indexOf(u8, rust, "pub super_: u8,") != null);
    try std.testing.expect(std.mem.indexOf(u8, rust, "pub r#type: u8,") != null);
    try std.testing.expect(std.mem.indexOf(u8, c, "#ifdef __cplusplus\n    uint8_t class_;\n#else\n    uint8_t class;\n#endif") != null);
}

test "imported payload types use their own namespace" {
    const gpa = std.testing.allocator;
    var parsed = try parse(gpa,
        \\const ffizz = .{
        \\    .c_type_macro = "LOCAL",
        \\    .imports = .{.{ .zig = "ast", .rust_path = "other::ast", .c_macro = "AST" }},
        \\};
        \\pub const Data = extern union { op: ast.Operator, raw: u8 };
    );
    defer parsed.deinit();
    const c = try parsed.emit(gpa, .c);
    defer gpa.free(c);
    const rust = try parsed.emit(gpa, .rust);
    defer gpa.free(rust);
    try std.testing.expect(std.mem.indexOf(u8, c, "union LOCAL(Data) {\n    AST(Operator) op;") != null);
    try std.testing.expect(std.mem.indexOf(u8, rust, "pub op: other::ast::Operator") != null);
    try std.testing.expectError(error.UnknownType, parse(gpa,
        \\pub const Data = extern union { op: unknown.Operator };
    ));
}

test "C preamble and epilogue surround the types without changing Rust" {
    const gpa = std.testing.allocator;
    var parsed = try parse(gpa,
        \\const ffizz = .{
        \\    .c_type_macro = "API",
        \\    .c_macro_defaults = false,
        \\    .c_preamble =
        \\        \\#include "base.h"
        \\        \\#define API(name) My##name
        \\    ,
        \\    .c_epilogue = "void consume(API(Item) item);\n",
        \\};
        \\pub const Item = extern struct { id: u32 };
    );
    defer parsed.deinit();
    const c = try parsed.emit(gpa, .c);
    defer gpa.free(c);
    try std.testing.expect(std.mem.indexOf(u8, c, "#include \"base.h\"\n#define API(name) My##name\n\ntypedef struct API(Item)") != null);
    try std.testing.expect(std.mem.endsWith(u8, c, "};\n\nvoid consume(API(Item) item);\n"));
    const rust = try parsed.emit(gpa, .rust);
    defer gpa.free(rust);
    try std.testing.expect(std.mem.indexOf(u8, rust, "pub struct Item") != null);
    try std.testing.expect(std.mem.indexOf(u8, rust, "base.h") == null);
    try std.testing.expect(std.mem.indexOf(u8, rust, "consume") == null);
}

test "C naming macros cover named references without changing Rust or field names" {
    const gpa = std.testing.allocator;
    var parsed = try parse(gpa,
        \\const ffizz = .{ .c_type_macro = "API_TYPE" };
        \\pub const Node = extern struct {
        \\    next: ?*Node,
        \\    items: [3]Tag,
        \\    cb: Callback,
        \\    flags: Flags,
        \\};
        \\pub const Tag = enum(u8) {
        \\    item,
        \\    const ffizz = .{ .c_macro = "API_TAG" };
        \\};
        \\pub const Handle = opaque {};
        \\pub const Callback = *const fn (*const Handle) callconv(.c) Tag;
        \\pub const Flags = packed struct(u8) { kind: Tag };
    );
    defer parsed.deinit();
    const c = try parsed.emit(gpa, .c);
    defer gpa.free(c);
    for ([_][]const u8{
        "#ifndef API_TYPE\n#define API_TYPE(name) name\n#endif",
        "#ifndef API_TAG\n#define API_TAG(name) name\n#endif",
        "typedef struct API_TYPE(Node) API_TYPE(Node);",
        "API_TYPE(Node) *next;",
        "API_TYPE(Tag) items[3];",
        "API_TYPE(Callback) cb;",
        "API_TYPE(Flags) flags;",
        "API_TYPE(Tag) kind;",
        "API_TAG(item) = 0,",
        "typedef API_TYPE(Tag) (*API_TYPE(Callback))(const API_TYPE(Handle) *);",
    }) |expected| try std.testing.expect(std.mem.indexOf(u8, c, expected) != null);
    const rust = try parsed.emit(gpa, .rust);
    defer gpa.free(rust);
    try std.testing.expect(std.mem.indexOf(u8, rust, "API_") == null);
    try std.testing.expect(std.mem.indexOf(u8, rust, "pub struct Node") != null);
}

test "per-enum naming keeps Zig names, values and Rust newtype helpers" {
    const gpa = std.testing.allocator;
    var parsed = try parse(gpa,
        \\pub const Tag = enum(u16) {
        \\    binary_expression = 7, new, get, _,
        \\    const ffizz = .{ .c_macro = "AST_TAG", .c_case = .upper, .rust_case = .pascal };
        \\};
        \\pub const Other = enum(u8) {
        \\    binary_expression,
        \\    const ffizz = .{ .c_macro = "OTHER", .rust_case = .pascal };
        \\};
        \\pub const Plain = enum(u8) { as_written };
    );
    defer parsed.deinit();
    try std.testing.expectEqualStrings("binary_expression", parsed.module.decls[0].enumeration.variants[0].name);

    const c = try parsed.emit(gpa, .c);
    defer gpa.free(c);
    try std.testing.expect(std.mem.indexOf(u8, c, "AST_TAG(BINARY_EXPRESSION) = 7,") != null);
    try std.testing.expect(std.mem.indexOf(u8, c, "OTHER(binary_expression) = 0,") != null);
    try std.testing.expect(std.mem.indexOf(u8, c, "as_written = 0,") != null);

    const rust = try parsed.emit(gpa, .rust);
    defer gpa.free(rust);
    try std.testing.expect(std.mem.indexOf(u8, rust, "pub const BinaryExpression: Self = Self(7);") != null);
    try std.testing.expect(std.mem.indexOf(u8, rust, "pub const fn new(") != null);
    try std.testing.expect(std.mem.indexOf(u8, rust, "pub const fn get(") != null);
    try std.testing.expect(std.mem.indexOf(u8, rust, "BinaryExpression = 0,") != null);
    try std.testing.expect(std.mem.indexOf(u8, rust, "as_written = 0,") != null);
}

test "checked Rust enum conversion uses explicit values and renamed variants" {
    const gpa = std.testing.allocator;
    var parsed = try parse(gpa,
        \\pub const Tag = enum(i16) {
        \\    @"error" = -1, binary_expression = 24,
        \\    const ffizz = .{ .rust_case = .pascal, .rust_try_from = true };
        \\};
    );
    defer parsed.deinit();
    const rust = try parsed.emit(gpa, .rust);
    defer gpa.free(rust);
    for ([_][]const u8{
        "pub enum Tag {",
        "impl core::convert::TryFrom<i16> for Tag",
        "-1 => Ok(Self::Error),",
        "24 => Ok(Self::BinaryExpression),",
        "_ => Err(value),",
    }) |expected| try std.testing.expect(std.mem.indexOf(u8, rust, expected) != null);
}

test "reject invalid enum options and ambiguous output names" {
    const gpa = std.testing.allocator;
    try std.testing.expectError(error.InvalidNaming, parse(gpa,
        \\pub const Tag = enum(u8) { x, _, const ffizz = .{ .rust_try_from = true }; };
    ));
    try std.testing.expectError(error.InvalidNaming, parse(gpa,
        \\pub const Tag = enum(u8) { x, const ffizz = .{ .c_macro = "bad-" }; };
    ));
    try std.testing.expectError(error.InvalidNaming, parse(gpa,
        \\pub const Tag = enum(u8) { x, const ffizz = .{ .typo = true }; };
    ));
    try std.testing.expectError(error.DuplicateVariantName, parse(gpa,
        \\pub const Tag = enum(u8) { a, A, const ffizz = .{ .c_case = .upper }; };
    ));
    try std.testing.expectError(error.DuplicateVariantName, parse(gpa,
        \\pub const Tag = enum(u8) { a_b, a__b, const ffizz = .{ .rust_case = .pascal }; };
    ));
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
