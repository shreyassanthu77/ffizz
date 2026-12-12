const std = @import("std");

/// Doc tokens owned by the parse arena, including the `///` or `//!` marker.
pub const Docs = struct {
    lines: []const []const u8 = &.{},

    pub fn write(self: Docs, w: *std.Io.Writer, indent: []const u8) !void {
        for (self.lines) |line| {
            try w.writeAll(indent);
            try w.writeAll(line);
            try w.writeByte('\n');
        }
    }
};

pub const Module = struct {
    docs: Docs = .{},
    decls: []const Decl,
    c_type_macro: []const u8 = "",
    c_preamble: []const u8 = "",
    c_epilogue: []const u8 = "",
    c_macro_defaults: bool = true,
};

pub const Decl = union(enum) {
    alias: Alias,
    record: Record,
    packed_record: PackedRecord,
    enumeration: Enumeration,
    opaque_: Opaque,
};

pub const Alias = struct {
    docs: Docs = .{},
    name: []const u8,
    target: Type,
};

pub const Record = struct {
    docs: Docs = .{},
    name: []const u8,
    kind: RecordKind,
    fields: []const Field,
};

pub const RecordKind = enum {
    struct_,
    union_,
};

pub const Field = struct {
    docs: Docs = .{},
    name: []const u8,
    ty: Type,
    is_padding: bool = false,
};

pub const PackedRecord = struct {
    docs: Docs = .{},
    name: []const u8,
    explicit_backing: ?Type,
    fields: []PackedField,
    backing: Int = .{ .bits = 0, .signed = false },
    bit_size: u16 = 0,
};

pub const PackedField = struct {
    docs: Docs = .{},
    name: []const u8,
    ty: Type,
    is_padding: bool = false,
    kind: PackedFieldKind = .unresolved,
    bit_offset: u16 = 0,
    bit_width: u16 = 0,
};

pub const PackedFieldKind = union(enum) {
    unresolved,
    int: Int,
    boolean,
    enumeration: PackedEnum,
    packed_record: PackedNested,
};

pub const PackedEnum = struct {
    name: []const u8,
    backing: Int,
    non_exhaustive: bool,
};

pub const PackedNested = struct {
    name: []const u8,
    backing: Int,
    bit_size: u16,
    record: *const PackedRecord,
};

pub const Enumeration = struct {
    docs: Docs = .{},
    name: []const u8,
    c_macro: []const u8 = "",
    backing: Type,
    variants: []const Variant,
    non_exhaustive: bool = false,
    rust_try_from: bool = false,
};

pub const Variant = struct {
    docs: Docs = .{},
    /// Original Zig spelling, independent of the output language.
    name: []const u8,
    c_name: []const u8,
    rust_name: []const u8,
    value: i128,
};

pub const Opaque = struct {
    docs: Docs = .{},
    name: []const u8,
};

pub const Type = union(enum) {
    int: Int,
    float: Float,
    boolean,
    nothing,
    opaque_ptr,
    c_int: CInt,
    ptr: Ptr,
    array: Array,
    named: []const u8,
    external: struct { name: []const u8, c_macro: []const u8, rust_path: []const u8 },
    fn_ptr: Fn,
};

pub const Int = struct {
    /// `0` means pointer-sized (`isize` / `usize`).
    bits: u16,
    signed: bool,
};

pub const Float = struct {
    bits: u16,
};

pub const CInt = enum {
    char,
    schar,
    uchar,
    short,
    ushort,
    int,
    uint,
    long,
    ulong,
    longlong,
    ulonglong,
};

pub const Ptr = struct {
    child: *const Type,
    size: PointerSize = .one,
    is_const: bool = false,
    nullable: bool = false,
};

pub const PointerSize = enum {
    one,
    many,
    c,
};

pub const Array = struct {
    child: *const Type,
    len: usize,
};

pub const Fn = struct {
    params: []const Type,
    ret: ?*const Type,
    nullable: bool = false,
};
