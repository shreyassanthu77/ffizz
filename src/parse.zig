const std = @import("std");
const ir = @import("ir.zig");

const Ast = std.zig.Ast;

pub const Error = error{
    OutOfMemory,
    ParseFailed,
    UnsupportedDecl,
    TypedConstant,
    NoInitializer,
    NotExtern,
    NotAField,
    TupleField,
    EnumNeedsExplicitTagType,
    EnumBackingMustBeInt,
    UnsupportedEnumValue,
    InvalidNaming,
    DuplicateVariantName,
    UnsupportedContainer,
    OptionalNonPointer,
    BadPtrType,
    SliceNotAbi,
    BadArrayType,
    SentinelArrayNotAbi,
    UnsupportedType,
    BadFnProto,
    FnNeedsCCallconv,
    InvalidArrayLength,
    InvalidFieldType,
    EnumBackingUnsupported,
    PackedBackingMustBeInt,
    PackedBackingMismatch,
    PackedFieldTooLarge,
    PackedFieldZeroWidth,
    PackedRecordEmpty,
    PackedRecordCycle,
    PackedTargetDependent,
    UnknownType,
    UnsupportedPackedField,
    FileStructUnnamed,
    FileStructNameConflict,
};

pub fn parse(allocator: std.mem.Allocator, source: [:0]const u8) Error!ir.Module {
    return parseNamed(allocator, source, null);
}

/// Parses `source`, using `fallback_file_name` to name the file struct when it
/// has top-level fields but no `pub const name = @This();` declaration.
pub fn parseNamed(
    allocator: std.mem.Allocator,
    source: [:0]const u8,
    fallback_file_name: ?[]const u8,
) Error!ir.Module {
    var ast = try Ast.parse(allocator, source, .{});
    defer ast.deinit(allocator);

    if (ast.errors.len != 0) return error.ParseFailed;

    var parser: Parser = .{
        .allocator = allocator,
        .ast = &ast,
        .source = source,
    };
    const options = try parser.readOptions(struct {
        c_type_macro: []const u8 = "",
        c_preamble: []const u8 = "",
        c_epilogue: []const u8 = "",
        c_macro_defaults: bool = true,
        imports: []const Import = &.{},
    }, ast.rootDecls());
    try validateIdentifier(options.c_type_macro);
    for (options.imports) |imp| {
        if (imp.zig.len == 0 or imp.c_macro.len == 0) return error.InvalidNaming;
        try validateIdentifier(imp.zig);
        try validateIdentifier(imp.c_macro);
        var parts = std.mem.splitSequence(u8, imp.rust_path, "::");
        while (parts.next()) |part| {
            if (part.len == 0) return error.InvalidNaming;
            try validateIdentifier(part);
        }
    }
    parser.imports = options.imports;

    var decls: std.ArrayList(ir.Decl) = .empty;
    errdefer decls.deinit(allocator);

    var file_fields: std.ArrayList(ir.Field) = .empty;
    errdefer file_fields.deinit(allocator);

    var file_name: ?[]const u8 = null;
    var file_docs: ir.Docs = .{};

    for (ast.rootDecls()) |decl| {
        if (ast.fullContainerField(decl)) |cf| {
            if (cf.comptime_token == null) {
                try file_fields.append(allocator, try parser.parseField(cf));
            }
            continue;
        }

        const vd = ast.fullVarDecl(decl) orelse continue;
        if (vd.visib_token == null) continue;
        if (vd.ast.type_node != .none) continue;
        const init = vd.ast.init_node.unwrap() orelse continue;
        const name = plainIdent(ast.tokenSlice(vd.ast.mut_token + 1));

        if (isThis(&ast, init)) {
            file_name = name;
            file_docs = try parser.docsBefore(vd.firstToken());
            continue;
        }

        var parsed = try parser.parseDecl(name, init);
        switch (parsed) {
            inline else => |*d| d.docs = try parser.docsBefore(vd.firstToken()),
        }
        try decls.append(allocator, parsed);
    }

    if (file_fields.items.len != 0) {
        const name = file_name orelse fallback_file_name orelse
            return error.FileStructUnnamed;

        for (decls.items) |decl| {
            if (std.mem.eql(u8, declName(decl), name)) {
                return error.FileStructNameConflict;
            }
        }

        try assignPaddingNames(allocator, file_fields.items);

        try decls.insert(allocator, 0, .{ .record = .{
            .docs = file_docs,
            .name = try parser.dupe(name),
            .kind = .struct_,
            .fields = try file_fields.toOwnedSlice(allocator),
        } });
    }

    const owned = try decls.toOwnedSlice(allocator);
    try resolvePackedRecords(allocator, owned);
    try validateTypes(allocator, owned);
    return .{
        .docs = try parser.docLines(0, .container_doc_comment),
        .decls = owned,
        .c_type_macro = options.c_type_macro,
        .c_preamble = options.c_preamble,
        .c_epilogue = options.c_epilogue,
        .c_macro_defaults = options.c_macro_defaults,
    };
}

fn validateIdentifier(name: []const u8) Error!void {
    if (name.len != 0 and std.ascii.isDigit(name[0])) return error.InvalidNaming;
    for (name) |ch| {
        if (ch != '_' and !std.ascii.isAlphanumeric(ch)) return error.InvalidNaming;
    }
}

fn isThis(ast: *const Ast, node: Ast.Node.Index) bool {
    return switch (ast.nodeTag(node)) {
        .builtin_call_two,
        .builtin_call_two_comma,
        .builtin_call,
        .builtin_call_comma,
        => std.mem.eql(u8, ast.tokenSlice(ast.nodeMainToken(node)), "@This"),
        else => false,
    };
}

fn declName(decl: ir.Decl) []const u8 {
    return switch (decl) {
        .alias => |alias| alias.name,
        .enumeration => |enumeration| enumeration.name,
        .packed_record => |record| record.name,
        .record => |record| record.name,
        .opaque_ => |op| op.name,
    };
}

fn validateTypes(allocator: std.mem.Allocator, decls: []const ir.Decl) Error!void {
    var table: std.StringHashMapUnmanaged(void) = .empty;
    defer table.deinit(allocator);

    for (decls) |decl| {
        try table.put(allocator, declName(decl), {});
    }

    const validator: Validator = .{ .table = &table };
    for (decls) |decl| {
        switch (decl) {
            .alias => |alias| try validator.validateType(alias.target),
            .record => |record| for (record.fields) |field| {
                try validator.validateType(field.ty);
            },
            .packed_record => |record| for (record.fields) |field| {
                try validator.validateType(field.ty);
            },
            .enumeration, .opaque_ => {},
        }
    }
}

const Validator = struct {
    table: *const std.StringHashMapUnmanaged(void),

    fn validateType(self: Validator, ty: ir.Type) Error!void {
        switch (ty) {
            .named => |name| if (!self.table.contains(name)) return error.UnknownType,
            .ptr => |ptr| try self.validateType(ptr.child.*),
            .array => |array| try self.validateType(array.child.*),
            .fn_ptr => |fn_ptr| {
                for (fn_ptr.params) |param| try self.validateType(param);
                if (fn_ptr.ret) |ret| try self.validateType(ret.*);
            },
            else => {},
        }
    }
};

fn assignPaddingNames(allocator: std.mem.Allocator, fields: anytype) Error!void {
    var next: usize = 0;
    for (fields) |*field| {
        if (!field.is_padding) continue;

        while (true) : (next += 1) {
            var buf: [64]u8 = undefined;
            const candidate = std.fmt.bufPrint(
                &buf,
                "_ffizz_padding_{d}",
                .{next},
            ) catch unreachable;
            if (fieldNameExists(fields, candidate)) continue;

            field.name = try allocator.dupe(u8, candidate);
            next += 1;
            break;
        }
    }
}

fn fieldNameExists(fields: anytype, name: []const u8) bool {
    for (fields) |field| {
        if (std.mem.eql(u8, field.name, name)) return true;
    }
    return false;
}

const Import = struct {
    zig: []const u8,
    c_macro: []const u8,
    rust_path: []const u8,
};

const Parser = struct {
    allocator: std.mem.Allocator,
    ast: *const Ast,
    source: []const u8,
    imports: []const Import = &.{},

    fn docsBefore(self: Parser, token: Ast.TokenIndex) Error!ir.Docs {
        var first = token;
        while (first > 0 and self.ast.tokenTag(first - 1) == .doc_comment) first -= 1;
        return self.docLines(first, .doc_comment);
    }

    fn docLines(self: Parser, first: Ast.TokenIndex, tag: std.zig.Token.Tag) Error!ir.Docs {
        var end = first;
        while (self.ast.tokenTag(end) == tag) end += 1;
        if (end == first) return .{};
        const lines = try self.allocator.alloc([]const u8, end - first);
        for (lines, first..) |*line, i| {
            const text = self.ast.tokenSlice(@intCast(i));
            line.* = try self.dupe(std.mem.trimEnd(u8, text, "\r"));
        }
        return .{ .lines = lines };
    }

    fn parseDecl(self: Parser, name: []const u8, node: Ast.Node.Index) Error!ir.Decl {
        var buf: [2]Ast.Node.Index = undefined;
        const cd = self.ast.fullContainerDecl(&buf, node) orelse {
            return .{ .alias = .{
                .name = try self.dupe(name),
                .target = try self.parseType(node),
            } };
        };

        const kind = self.ast.tokenSlice(cd.ast.main_token);
        const layout = if (cd.layout_token) |t| self.ast.tokenSlice(t) else "";
        if (std.mem.eql(u8, layout, "packed")) {
            if (std.mem.eql(u8, kind, "struct")) {
                return self.parsePackedRecord(name, cd);
            }
            return error.UnsupportedContainer;
        }
        if (std.mem.eql(u8, kind, "struct")) {
            return self.parseRecord(name, cd, .struct_);
        }
        if (std.mem.eql(u8, kind, "union")) {
            return self.parseRecord(name, cd, .union_);
        }
        if (std.mem.eql(u8, kind, "enum")) {
            return self.parseEnum(name, cd);
        }
        if (std.mem.eql(u8, kind, "opaque")) {
            if (cd.ast.members.len != 0) return error.UnsupportedContainer;
            return .{ .opaque_ = .{ .name = try self.dupe(name) } };
        }
        return error.UnsupportedContainer;
    }

    fn parseRecord(
        self: Parser,
        name: []const u8,
        cd: Ast.full.ContainerDecl,
        kind: ir.RecordKind,
    ) Error!ir.Decl {
        const layout = if (cd.layout_token) |t| self.ast.tokenSlice(t) else "";
        if (!std.mem.eql(u8, layout, "extern")) return error.NotExtern;

        var fields: std.ArrayList(ir.Field) = .empty;
        errdefer fields.deinit(self.allocator);

        for (cd.ast.members) |member| {
            const cf = self.ast.fullContainerField(member) orelse continue;
            if (cf.comptime_token != null) continue;
            try fields.append(self.allocator, try self.parseField(cf));
        }

        const owned = try fields.toOwnedSlice(self.allocator);
        try assignPaddingNames(self.allocator, owned);

        return .{ .record = .{
            .name = try self.dupe(name),
            .kind = kind,
            .fields = owned,
        } };
    }

    fn parseField(self: Parser, cf: Ast.full.ContainerField) Error!ir.Field {
        if (cf.ast.tuple_like) return error.TupleField;

        const field_name = plainIdent(self.ast.tokenSlice(cf.ast.main_token));
        const type_node = cf.ast.type_expr.unwrap() orelse return error.TupleField;
        const ty = try self.parseType(type_node);
        switch (ty) {
            .nothing, .opaque_ptr => return error.InvalidFieldType,
            else => {},
        }

        return .{
            .docs = try self.docsBefore(cf.firstToken()),
            .name = try self.dupe(field_name),
            .ty = ty,
            .is_padding = std.mem.eql(u8, field_name, "_"),
        };
    }

    fn parsePackedRecord(
        self: Parser,
        name: []const u8,
        cd: Ast.full.ContainerDecl,
    ) Error!ir.Decl {
        const explicit_backing = if (cd.ast.arg.unwrap()) |arg|
            try self.parseType(arg)
        else
            null;

        var fields: std.ArrayList(ir.PackedField) = .empty;
        errdefer fields.deinit(self.allocator);

        for (cd.ast.members) |member| {
            const cf = self.ast.fullContainerField(member) orelse continue;
            if (cf.comptime_token != null) continue;
            if (cf.ast.tuple_like) return error.TupleField;
            const field_name = plainIdent(self.ast.tokenSlice(cf.ast.main_token));
            const type_node = cf.ast.type_expr.unwrap() orelse return error.TupleField;
            try fields.append(self.allocator, .{
                .docs = try self.docsBefore(cf.firstToken()),
                .name = try self.dupe(field_name),
                .ty = try self.parseType(type_node),
                .is_padding = std.mem.eql(u8, field_name, "_"),
            });
        }

        const owned = try fields.toOwnedSlice(self.allocator);
        try assignPaddingNames(self.allocator, owned);

        return .{ .packed_record = .{
            .name = try self.dupe(name),
            .explicit_backing = explicit_backing,
            .fields = owned,
        } };
    }

    const EnumNaming = struct {
        const Case = enum { preserve, upper, pascal };

        c_macro: []const u8 = "",
        c_case: Case = .preserve,
        rust_case: Case = .preserve,
        rust_try_from: bool = false,
    };

    fn parseEnum(self: Parser, name: []const u8, cd: Ast.full.ContainerDecl) Error!ir.Decl {
        const arg = cd.ast.arg.unwrap() orelse return error.EnumNeedsExplicitTagType;
        const backing = try self.parseType(arg);
        switch (backing) {
            .int => {},
            .c_int => |kind| switch (kind) {
                .int, .uint => {},
                else => return error.EnumBackingUnsupported,
            },
            else => return error.EnumBackingMustBeInt,
        }

        var variants: std.ArrayList(ir.Variant) = .empty;
        errdefer variants.deinit(self.allocator);

        const naming = try self.readOptions(EnumNaming, cd.ast.members);
        try validateIdentifier(naming.c_macro);
        var c_names: std.StringHashMapUnmanaged(void) = .empty;
        defer c_names.deinit(self.allocator);
        var rust_names: std.StringHashMapUnmanaged(void) = .empty;
        defer rust_names.deinit(self.allocator);

        var value: i128 = 0;
        var non_exhaustive = false;
        for (cd.ast.members) |member| {
            const cf = self.ast.fullContainerField(member) orelse continue;
            if (cf.comptime_token != null) continue;
            const variant_name = plainIdent(self.ast.tokenSlice(cf.ast.main_token));
            if (std.mem.eql(u8, variant_name, "_")) {
                non_exhaustive = true;
                continue;
            }
            if (cf.ast.value_expr.unwrap()) |explicit| {
                value = std.fmt.parseInt(i128, self.nodeText(explicit), 0) catch
                    return error.UnsupportedEnumValue;
            }
            const zig_name = try self.dupe(variant_name);
            const c_name = try self.variantName(zig_name, naming.c_case);
            const rust_name = try self.variantName(zig_name, naming.rust_case);
            if (naming.c_case != .preserve and (try c_names.getOrPut(self.allocator, c_name)).found_existing)
                return error.DuplicateVariantName;
            if (naming.rust_case != .preserve and (try rust_names.getOrPut(self.allocator, rust_name)).found_existing)
                return error.DuplicateVariantName;
            if (naming.rust_case == .pascal and std.mem.eql(u8, rust_name, "Self"))
                return error.InvalidNaming;
            try variants.append(self.allocator, .{
                .docs = try self.docsBefore(cf.firstToken()),
                .name = zig_name,
                .c_name = c_name,
                .rust_name = rust_name,
                .value = value,
            });
            value += 1;
        }

        if (non_exhaustive and naming.rust_try_from) return error.InvalidNaming;
        return .{ .enumeration = .{
            .name = try self.dupe(name),
            .c_macro = naming.c_macro,
            .backing = backing,
            .variants = try variants.toOwnedSlice(self.allocator),
            .non_exhaustive = non_exhaustive,
            .rust_try_from = naming.rust_try_from,
        } };
    }

    /// Read `const ffizz = .{ ... };` as data, without executing Zig.
    fn readOptions(self: Parser, comptime Options: type, members: []const Ast.Node.Index) Error!Options {
        for (members) |member| {
            const vd = self.ast.fullVarDecl(member) orelse continue;
            if (!std.mem.eql(u8, self.ast.tokenSlice(vd.ast.mut_token + 1), "ffizz")) continue;
            const init = vd.ast.init_node.unwrap() orelse continue;
            // Leave unrelated declarations, e.g. `const ffizz = @import("ffizz")`, alone.
            var buf: [2]Ast.Node.Index = undefined;
            if (self.ast.fullStructInit(&buf, init) == null) continue;
            const source = try self.allocator.dupeSentinel(u8, self.nodeText(init), 0);
            defer self.allocator.free(source);
            var diagnostics: std.zon.parse.Diagnostics = undefined;
            return std.zon.parse.fromSlice(Options, .{
                .gpa = self.allocator,
                .arena = self.allocator,
                .source = source,
                .diagnostics = &diagnostics,
            }) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                error.ParseZon => return error.InvalidNaming,
            };
        }
        return .{};
    }

    fn variantName(self: Parser, name: []const u8, case: EnumNaming.Case) Error![]const u8 {
        if (case == .preserve) return name;
        const buf = try self.allocator.alloc(u8, name.len);
        var len: usize = 0;
        var first = true;
        for (name) |ch| {
            if (case == .pascal and ch == '_') {
                first = true;
                continue;
            }
            buf[len] = switch (case) {
                .preserve => unreachable,
                .upper => std.ascii.toUpper(ch),
                .pascal => if (first) std.ascii.toUpper(ch) else ch,
            };
            len += 1;
            first = false;
        }
        if (len == 0) return error.InvalidNaming;
        try validateIdentifier(buf[0..len]);
        return buf[0..len];
    }

    fn parseType(self: Parser, node: Ast.Node.Index) Error!ir.Type {
        switch (self.ast.nodeTag(node)) {
            .identifier => return self.parseNamedType(self.ast.tokenSlice(self.ast.nodeMainToken(node))),
            .field_access => {
                const lhs, const field = self.ast.nodeData(node).node_and_token;
                if (self.ast.nodeTag(lhs) != .identifier) return error.UnsupportedType;
                const namespace = self.nodeText(lhs);
                for (self.imports) |imp| {
                    if (!std.mem.eql(u8, imp.zig, namespace)) continue;
                    const name = plainIdent(self.ast.tokenSlice(field));
                    try validateIdentifier(name);
                    return .{ .external = .{
                        .name = try self.dupe(name),
                        .c_macro = imp.c_macro,
                        .rust_path = imp.rust_path,
                    } };
                }
                return error.UnknownType;
            },
            .optional_type => {
                const child = self.ast.nodeData(node).node;
                var ty = try self.parseType(child);
                switch (ty) {
                    .ptr => |*p| p.nullable = true,
                    .fn_ptr => |*f| f.nullable = true,
                    else => return error.OptionalNonPointer,
                }
                return ty;
            },
            .ptr_type_aligned, .ptr_type_sentinel, .ptr_type, .ptr_type_bit_range => {
                const info = self.ast.fullPtrType(node) orelse return error.BadPtrType;
                const size: ir.PointerSize = switch (info.size) {
                    .one => .one,
                    .many => .many,
                    .c => .c,
                    .slice => return error.SliceNotAbi,
                };

                if (size == .one) {
                    switch (self.ast.nodeTag(info.ast.child_type)) {
                        .fn_proto, .fn_proto_simple, .fn_proto_multi, .fn_proto_one => {
                            return self.parseType(info.ast.child_type);
                        },
                        else => {},
                    }
                }

                return .{ .ptr = .{
                    .child = try self.allocType(info.ast.child_type),
                    .size = size,
                    .is_const = info.const_token != null,
                    .nullable = size == .c,
                } };
            },
            .array_type, .array_type_sentinel => {
                const info = self.ast.fullArrayType(node) orelse return error.BadArrayType;
                if (info.ast.sentinel != .none) return error.SentinelArrayNotAbi;
                const len = std.fmt.parseInt(usize, self.nodeText(info.ast.elem_count), 0) catch
                    return error.InvalidArrayLength;
                return .{ .array = .{
                    .child = try self.allocType(info.ast.elem_type),
                    .len = len,
                } };
            },
            .fn_proto, .fn_proto_simple, .fn_proto_multi, .fn_proto_one => {
                return .{ .fn_ptr = try self.parseFn(node) };
            },
            else => return error.UnsupportedType,
        }
    }

    fn parseNamedType(self: Parser, name: []const u8) Error!ir.Type {
        const primitives = [_]struct { []const u8, ir.Type }{
            .{ "i8", .{ .int = .{ .bits = 8, .signed = true } } },
            .{ "i16", .{ .int = .{ .bits = 16, .signed = true } } },
            .{ "i32", .{ .int = .{ .bits = 32, .signed = true } } },
            .{ "i64", .{ .int = .{ .bits = 64, .signed = true } } },
            .{ "i128", .{ .int = .{ .bits = 128, .signed = true } } },
            .{ "u8", .{ .int = .{ .bits = 8, .signed = false } } },
            .{ "u16", .{ .int = .{ .bits = 16, .signed = false } } },
            .{ "u32", .{ .int = .{ .bits = 32, .signed = false } } },
            .{ "u64", .{ .int = .{ .bits = 64, .signed = false } } },
            .{ "u128", .{ .int = .{ .bits = 128, .signed = false } } },
            .{ "isize", .{ .int = .{ .bits = 0, .signed = true } } },
            .{ "usize", .{ .int = .{ .bits = 0, .signed = false } } },
            .{ "f32", .{ .float = .{ .bits = 32 } } },
            .{ "f64", .{ .float = .{ .bits = 64 } } },
            .{ "bool", .boolean },
            .{ "void", .nothing },
            .{ "anyopaque", .opaque_ptr },
            .{ "c_char", .{ .c_int = .char } },
            .{ "c_short", .{ .c_int = .short } },
            .{ "c_ushort", .{ .c_int = .ushort } },
            .{ "c_int", .{ .c_int = .int } },
            .{ "c_uint", .{ .c_int = .uint } },
            .{ "c_long", .{ .c_int = .long } },
            .{ "c_ulong", .{ .c_int = .ulong } },
            .{ "c_longlong", .{ .c_int = .longlong } },
            .{ "c_ulonglong", .{ .c_int = .ulonglong } },
        };

        inline for (primitives) |entry| {
            if (std.mem.eql(u8, name, entry[0])) return entry[1];
        }

        if (name.len >= 2 and (name[0] == 'u' or name[0] == 'i')) {
            if (std.fmt.parseInt(u16, name[1..], 10) catch null) |bits| {
                if (bits == 0) return error.UnsupportedType;
                return .{ .int = .{ .bits = bits, .signed = name[0] == 'i' } };
            }
        }

        if (std.mem.eql(u8, name, "noreturn") or
            std.mem.eql(u8, name, "anytype") or
            std.mem.eql(u8, name, "comptime_int") or
            std.mem.eql(u8, name, "comptime_float") or
            std.mem.eql(u8, name, "anyerror") or
            std.mem.eql(u8, name, "c_longdouble") or
            std.mem.eql(u8, name, "f16") or
            std.mem.eql(u8, name, "f80") or
            std.mem.eql(u8, name, "f128"))
        {
            return error.UnsupportedType;
        }

        return .{ .named = try self.dupe(name) };
    }

    fn parseFn(self: Parser, node: Ast.Node.Index) Error!ir.Fn {
        var buf: [1]Ast.Node.Index = undefined;
        const fp = self.ast.fullFnProto(&buf, node) orelse return error.BadFnProto;

        const cc = fp.ast.callconv_expr.unwrap() orelse return error.FnNeedsCCallconv;
        const cc_text = self.nodeText(cc);
        if (!std.mem.eql(u8, cc_text, ".c") and !std.mem.eql(u8, cc_text, ".C")) {
            return error.FnNeedsCCallconv;
        }

        var params: std.ArrayList(ir.Type) = .empty;
        errdefer params.deinit(self.allocator);
        for (fp.ast.params) |param| {
            try params.append(self.allocator, try self.parseType(param));
        }

        var ret: ?*const ir.Type = null;
        if (fp.ast.return_type.unwrap()) |ret_node| {
            const ret_ty = try self.parseType(ret_node);
            switch (ret_ty) {
                .nothing => {},
                else => ret = try self.allocTypeValue(ret_ty),
            }
        }

        return .{
            .params = try params.toOwnedSlice(self.allocator),
            .ret = ret,
        };
    }

    fn allocType(self: Parser, node: Ast.Node.Index) Error!*const ir.Type {
        return self.allocTypeValue(try self.parseType(node));
    }

    fn allocTypeValue(self: Parser, ty: ir.Type) Error!*const ir.Type {
        const result = try self.allocator.create(ir.Type);
        result.* = ty;
        return result;
    }

    fn dupe(self: Parser, s: []const u8) Error![]const u8 {
        return self.allocator.dupe(u8, s);
    }

    fn nodeText(self: Parser, node: Ast.Node.Index) []const u8 {
        const first = self.ast.firstToken(node);
        const last = self.ast.lastToken(node);
        const start = self.ast.tokenStart(first);
        const end = self.ast.tokenStart(last) + self.ast.tokenSlice(last).len;
        return self.source[start..end];
    }
};

fn resolvePackedRecords(allocator: std.mem.Allocator, decls: []ir.Decl) Error!void {
    var table: std.StringHashMapUnmanaged(usize) = .empty;
    defer table.deinit(allocator);

    for (decls, 0..) |decl, index| {
        try table.put(allocator, declName(decl), index);
    }

    var resolved: std.StringHashMapUnmanaged(void) = .empty;
    defer resolved.deinit(allocator);
    var resolving: std.StringHashMapUnmanaged(void) = .empty;
    defer resolving.deinit(allocator);

    const resolver: Resolver = .{
        .allocator = allocator,
        .decls = decls,
        .table = &table,
        .resolved = &resolved,
        .resolving = &resolving,
    };

    for (decls) |*decl| {
        if (decl.* == .packed_record) {
            try resolver.resolvePackedRecord(&decl.packed_record);
        }
    }
}

const Resolver = struct {
    allocator: std.mem.Allocator,
    decls: []ir.Decl,
    table: *const std.StringHashMapUnmanaged(usize),
    resolved: *std.StringHashMapUnmanaged(void),
    resolving: *std.StringHashMapUnmanaged(void),

    fn resolvePackedRecord(self: Resolver, record: *ir.PackedRecord) Error!void {
        if (self.resolved.contains(record.name)) return;
        if (self.resolving.contains(record.name)) return error.PackedRecordCycle;

        try self.resolving.put(self.allocator, record.name, {});
        defer _ = self.resolving.remove(record.name);

        var total: u16 = 0;

        for (record.fields) |*field| {
            const kind = try self.resolveKind(field.ty);
            const width: u16 = switch (kind) {
                .int => |int| int.bits,
                .boolean => 1,
                .enumeration => |enumeration| enumeration.backing.bits,
                .packed_record => |nested| nested.bit_size,
                .unresolved => unreachable,
            };
            if (width == 0) return error.PackedFieldZeroWidth;

            field.kind = kind;
            field.bit_offset = total;
            field.bit_width = width;

            total = std.math.add(u16, total, width) catch
                return error.PackedFieldTooLarge;
            if (total > 128) return error.PackedFieldTooLarge;
        }

        if (total == 0) return error.PackedRecordEmpty;

        const backing: ir.Int = if (record.explicit_backing) |explicit| blk: {
            const kind = try self.resolveKind(explicit);
            const int = switch (kind) {
                .int => |int| int,
                else => return error.PackedBackingMustBeInt,
            };
            if (int.bits != total) return error.PackedBackingMismatch;
            break :blk int;
        } else .{ .bits = total, .signed = false };

        record.backing = backing;
        record.bit_size = total;
        try self.resolved.put(self.allocator, record.name, {});
    }

    fn resolveKind(self: Resolver, ty: ir.Type) Error!ir.PackedFieldKind {
        switch (ty) {
            .int => |int| {
                if (int.bits == 0) return error.PackedTargetDependent;
                if (int.bits > 128) return error.PackedFieldTooLarge;
                return .{ .int = int };
            },
            .boolean => return .boolean,
            .c_int => return error.PackedTargetDependent,
            .named => |name| {
                const index = self.table.get(name) orelse return error.UnknownType;
                return switch (self.decls[index]) {
                    .alias => |alias| self.resolveKind(alias.target),
                    .enumeration => |enumeration| blk: {
                        const backing = switch (enumeration.backing) {
                            .int => |int| int,
                            .c_int => return error.PackedTargetDependent,
                            else => return error.EnumBackingMustBeInt,
                        };
                        if (backing.bits == 0) return error.PackedTargetDependent;
                        if (backing.bits > 128) return error.PackedFieldTooLarge;
                        break :blk .{ .enumeration = .{
                            .name = enumeration.name,
                            .backing = backing,
                            .non_exhaustive = enumeration.non_exhaustive,
                        } };
                    },
                    .packed_record => {
                        const nested = &self.decls[index].packed_record;
                        try self.resolvePackedRecord(nested);
                        return .{ .packed_record = .{
                            .name = name,
                            .backing = nested.backing,
                            .bit_size = nested.bit_size,
                            .record = nested,
                        } };
                    },
                    .record, .opaque_ => return error.UnsupportedPackedField,
                };
            },
            else => return error.UnsupportedPackedField,
        }
    }
};

fn plainIdent(name: []const u8) []const u8 {
    if (name.len >= 3 and name[0] == '@' and name[1] == '"' and name[name.len - 1] == '"') {
        return name[2 .. name.len - 1];
    }
    return name;
}

test "parses structs, unions, enums, aliases and [*]T" {
    const source =
        \\pub const point = extern struct {
        \\    x: i32,
        \\    y: i32,
        \\    name: [*]const u8,
        \\};
        \\
        \\pub const value = extern union {
        \\    i: c_int,
        \\    f: f32,
        \\};
        \\
        \\pub const color = enum(c_int) {
        \\    red,
        \\    green = 5,
        \\    blue,
        \\};
        \\
        \\pub const Handle = opaque {};
        \\pub const BytePtr = [*c]u8;
        \\pub const Callback = ?*const fn (c_int) callconv(.c) void;
    ;

    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    const module = try parse(arena.allocator(), source);
    try std.testing.expectEqual(@as(usize, 6), module.decls.len);

    const point = module.decls[0].record;
    try std.testing.expectEqual(ir.RecordKind.struct_, point.kind);
    try std.testing.expectEqual(@as(usize, 3), point.fields.len);
    try std.testing.expectEqual(ir.PointerSize.many, point.fields[2].ty.ptr.size);
    try std.testing.expect(point.fields[2].ty.ptr.is_const);

    const color = module.decls[2].enumeration;
    try std.testing.expectEqual(@as(usize, 3), color.variants.len);
    try std.testing.expectEqual(@as(i128, 5), color.variants[1].value);
    try std.testing.expectEqual(@as(i128, 6), color.variants[2].value);
    try std.testing.expect(!color.non_exhaustive);

    const byte_ptr = module.decls[4].alias.target.ptr;
    try std.testing.expectEqual(ir.PointerSize.c, byte_ptr.size);
    try std.testing.expect(byte_ptr.nullable);

    const callback = module.decls[5].alias.target.fn_ptr;
    try std.testing.expect(callback.nullable);
    try std.testing.expect(callback.ret == null);
}

test "parses packed structs" {
    const source =
        \\pub const state = enum(u8) { off, on, automatic };
        \\pub const flags = packed struct(u8) {
        \\    enabled: bool,
        \\    mode: u3,
        \\    level: i4 = 0,
        \\};
        \\pub const wide = packed struct {
        \\    a: u3,
        \\    b: u5,
        \\    c: u8,
        \\};
        \\pub const with_enum = packed struct(u16) {
        \\    s: state,
        \\    x: u8,
        \\};
    ;

    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();

    const module = try parse(allocator, source);
    try std.testing.expectEqual(@as(usize, 4), module.decls.len);

    const flags = module.decls[1].packed_record;
    try std.testing.expectEqual(@as(u16, 8), flags.backing.bits);
    try std.testing.expect(!flags.backing.signed);
    try std.testing.expectEqual(@as(u16, 8), flags.bit_size);
    try std.testing.expectEqual(@as(usize, 3), flags.fields.len);
    try std.testing.expectEqual(std.meta.activeTag(flags.fields[0].kind), .boolean);
    try std.testing.expectEqual(@as(u16, 0), flags.fields[0].bit_offset);
    try std.testing.expectEqual(@as(u16, 1), flags.fields[1].bit_offset);
    try std.testing.expectEqual(@as(u16, 3), flags.fields[1].bit_width);
    try std.testing.expectEqual(@as(u16, 4), flags.fields[2].bit_offset);
    try std.testing.expectEqual(@as(u16, 4), flags.fields[2].bit_width);
    try std.testing.expect(flags.fields[2].kind.int.signed);

    const wide = module.decls[2].packed_record;
    try std.testing.expectEqual(@as(u16, 16), wide.backing.bits);
    try std.testing.expect(!wide.backing.signed);
    try std.testing.expectEqual(@as(u16, 16), wide.bit_size);
    try std.testing.expectEqual(@as(u16, 0), wide.fields[0].bit_offset);
    try std.testing.expectEqual(@as(u16, 3), wide.fields[1].bit_offset);
    try std.testing.expectEqual(@as(u16, 8), wide.fields[2].bit_offset);

    const with_enum = module.decls[3].packed_record;
    const field_enum = with_enum.fields[0].kind.enumeration;
    try std.testing.expectEqual(@as(u16, 8), field_enum.backing.bits);
    try std.testing.expect(!field_enum.non_exhaustive);
    try std.testing.expectEqual(@as(u16, 0), with_enum.fields[0].bit_offset);
    try std.testing.expectEqual(@as(u16, 8), with_enum.fields[1].bit_offset);
}

test "rejects mismatched packed backing" {
    const source =
        \\pub const bad = packed struct(u16) {
        \\    a: u8,
        \\};
    ;

    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    try std.testing.expectError(
        error.PackedBackingMismatch,
        parse(arena.allocator(), source),
    );
}

test "parses nested packed structs" {
    const source =
        \\pub const inner = packed struct(u8) {
        \\    a: bool,
        \\    b: u3,
        \\    c: u4,
        \\};
        \\pub const outer = packed struct(u16) {
        \\    x: u8,
        \\    inner: inner,
        \\};
    ;

    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();

    const module = try parse(allocator, source);
    try std.testing.expectEqual(@as(usize, 2), module.decls.len);

    const outer = module.decls[1].packed_record;
    try std.testing.expectEqual(@as(u16, 16), outer.bit_size);
    try std.testing.expectEqual(@as(usize, 2), outer.fields.len);
    try std.testing.expectEqual(@as(u16, 8), outer.fields[1].bit_offset);
    try std.testing.expectEqual(@as(u16, 8), outer.fields[1].bit_width);

    const nested = outer.fields[1].kind.packed_record;
    try std.testing.expectEqualStrings("inner", nested.name);
    try std.testing.expectEqual(@as(u16, 8), nested.bit_size);
    try std.testing.expect(nested.record == &module.decls[0].packed_record);
}

test "rejects recursive packed structs" {
    const source =
        \\pub const a = packed struct(u8) {
        \\    b: b,
        \\};
        \\pub const b = packed struct(u8) {
        \\    a: a,
        \\};
    ;

    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    try std.testing.expectError(
        error.PackedRecordCycle,
        parse(arena.allocator(), source),
    );
}

test "parses file struct fields" {
    const source =
        \\pub const message = @This();
        \\
        \\id: u32,
        \\body: payload,
        \\
        \\pub const payload = extern struct {
        \\    len: u64,
        \\};
    ;

    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();

    const module = try parse(allocator, source);
    try std.testing.expectEqual(@as(usize, 2), module.decls.len);

    const message = module.decls[0].record;
    try std.testing.expectEqualStrings("message", message.name);
    try std.testing.expectEqual(ir.RecordKind.struct_, message.kind);
    try std.testing.expectEqual(@as(usize, 2), message.fields.len);
    try std.testing.expectEqualStrings("id", message.fields[0].name);
    try std.testing.expectEqualStrings("body", message.fields[1].name);
    try std.testing.expectEqualStrings("payload", message.fields[1].ty.named);

    try std.testing.expectEqualStrings("payload", module.decls[1].record.name);
}

test "names file struct from fallback" {
    const source = "value: u8,\n";

    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();

    const module = try parseNamed(allocator, source, "widget");
    try std.testing.expectEqual(@as(usize, 1), module.decls.len);
    try std.testing.expectEqualStrings("widget", module.decls[0].record.name);
}

test "rejects unnamed file struct" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    try std.testing.expectError(
        error.FileStructUnnamed,
        parse(arena.allocator(), "value: u8,\n"),
    );
}

test "rejects file struct name conflict" {
    const source =
        \\pub const widget = extern struct {
        \\    value: u8,
        \\};
        \\
        \\value: u8,
    ;

    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    try std.testing.expectError(
        error.FileStructNameConflict,
        parseNamed(arena.allocator(), source, "widget"),
    );
}

test "parses non-exhaustive enum wrappers" {
    const source =
        \\pub const index = enum(u32) {
        \\    _,
        \\};
    ;

    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();

    const module = try parse(allocator, source);
    try std.testing.expectEqual(@as(usize, 1), module.decls.len);

    const index = module.decls[0].enumeration;
    try std.testing.expect(index.non_exhaustive);
    try std.testing.expectEqual(@as(usize, 0), index.variants.len);
    try std.testing.expectEqual(@as(u16, 32), index.backing.int.bits);
    try std.testing.expect(!index.backing.int.signed);
}

test "skips private root declarations" {
    const source =
        \\const std = @import("std");
        \\
        \\const hidden = extern struct {
        \\    x: u8,
        \\};
        \\
        \\pub const shown = extern struct {
        \\    y: u8,
        \\};
    ;

    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();

    const module = try parse(allocator, source);
    try std.testing.expectEqual(@as(usize, 1), module.decls.len);
    try std.testing.expectEqualStrings("shown", module.decls[0].record.name);
}

test "skips declarations inside containers" {
    const source =
        \\pub const point = extern struct {
        \\    x: i32,
        \\
        \\    pub fn origin() point {
        \\        return .{ .x = 0 };
        \\    }
        \\};
        \\
        \\pub const flags = packed struct(u8) {
        \\    a: bool,
        \\    b: u7,
        \\
        \\    pub fn empty() flags {
        \\        return .{ .a = false, .b = 0 };
        \\    }
        \\};
        \\
        \\pub const state = enum(u8) {
        \\    off,
        \\    on,
        \\
        \\    pub fn invert(s: state) state {
        \\        return if (s == .off) .on else .off;
        \\    }
        \\};
    ;

    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();

    const module = try parse(allocator, source);
    try std.testing.expectEqual(@as(usize, 3), module.decls.len);
    try std.testing.expectEqual(@as(usize, 1), module.decls[0].record.fields.len);
    try std.testing.expectEqual(@as(usize, 2), module.decls[1].packed_record.fields.len);
    try std.testing.expectEqual(@as(usize, 2), module.decls[2].enumeration.variants.len);
}

test "rejects unknown types" {
    const sources = [_][:0]const u8{
        "pub const point = extern struct { x: missing };",
        "pub const point = extern struct { next: ?*missing };",
        "pub const ptr = *missing;",
        "pub const Callback = ?*const fn (missing) callconv(.c) void;",
    };

    for (sources) |source| {
        var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        defer arena.deinit();

        try std.testing.expectError(
            error.UnknownType,
            parse(arena.allocator(), source),
        );
    }
}

test "rejects references to private declarations" {
    const source =
        \\const hidden = extern struct {
        \\    x: u8,
        \\};
        \\
        \\pub const shown = extern struct {
        \\    h: hidden,
        \\};
    ;

    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    try std.testing.expectError(
        error.UnknownType,
        parse(arena.allocator(), source),
    );
}

test "names unnamed fields as padding" {
    const source =
        \\pub const padded = extern struct {
        \\    _: u8,
        \\    _ffizz_padding_0: u32,
        \\};
        \\pub const packed_padded = packed struct(u8) {
        \\    a: bool,
        \\    _: u3,
        \\    b: u4,
        \\};
    ;

    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();

    const module = try parse(allocator, source);
    try std.testing.expectEqual(@as(usize, 2), module.decls.len);

    const padded = module.decls[0].record;
    try std.testing.expect(padded.fields[0].is_padding);
    try std.testing.expectEqualStrings("_ffizz_padding_1", padded.fields[0].name);
    try std.testing.expect(!padded.fields[1].is_padding);
    try std.testing.expectEqualStrings("_ffizz_padding_0", padded.fields[1].name);

    const packed_padded = module.decls[1].packed_record;
    try std.testing.expect(packed_padded.fields[1].is_padding);
    try std.testing.expectEqualStrings("_ffizz_padding_0", packed_padded.fields[1].name);
}
