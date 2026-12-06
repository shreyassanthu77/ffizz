const std = @import("std");

pub const Module = struct {
    decls: []const Decl,
};

pub const Decl = union(enum) {
    alias: Alias,
    record: Record,
    packed_record: PackedRecord,
    enumeration: Enumeration,
    opaque_: Opaque,
};

pub const Alias = struct {
    name: []const u8,
    target: Type,
};

pub const Record = struct {
    name: []const u8,
    kind: RecordKind,
    fields: []const Field,
};

pub const RecordKind = enum {
    struct_,
    union_,
};

pub const Field = struct {
    name: []const u8,
    ty: Type,
    is_padding: bool = false,
};

pub const PackedRecord = struct {
    name: []const u8,
    explicit_backing: ?Type,
    fields: []PackedField,
    backing: Int = .{ .bits = 0, .signed = false },
    bit_size: u16 = 0,
};

pub const PackedField = struct {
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
    name: []const u8,
    backing: Type,
    variants: []const Variant,
    non_exhaustive: bool = false,
};

pub const Variant = struct {
    name: []const u8,
    value: i128,
};

pub const Opaque = struct {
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
