# ffizz

Parse a small subset of Zig FFI type declarations into a type IR, then emit Rust and C.

## Installation

```sh
zig fetch --save git+https://github.com/shreyassanthu77/ffizz
```

This adds `ffizz` to `build.zig.zon`.

## build.zig

```zig
const std = @import("std");
const ffizz = @import("ffizz");

pub fn build(b: *std.Build) void {
    const g = ffizz.init(b);

    const rs = g.gen(b.path("src/types.zig"), .rust);
    const h = g.gen(b.path("src/types.zig"), .c);

    b.getInstallStep().dependOn(&b.addInstallFile(rs, "include/types.rs").step);
    b.getInstallStep().dependOn(&b.addInstallFile(h, "include/types.h").step);
}
```

`init` resolves the dependency once. `gen` caches one run step per source, so `.rust` and `.c` for the same file run the generator once and emit both. A full consumer is in `examples/consumer`.

## Example

Input `src/types.zig`:

```zig
pub const point = extern struct {
    x: i32,
    y: i32,
    next: ?*point,
    name: [*]const u8,
};

pub const color = enum(c_int) {
    red,
    green = 5,
    blue,
};

pub const value = extern union {
    i: c_int,
    f: f32,
};

pub const Handle = opaque {};
pub const Callback = ?*const fn (c_int) callconv(.c) void;
```

Generated `include/types.rs`:

```rust
#[repr(C)]
#[derive(Copy, Clone)]
pub struct point {
    pub x: i32,
    pub y: i32,
    pub next: Option<NonNull<point>>,
    pub name: NonNull<u8>,
}

#[repr(C)]
#[derive(Debug, Copy, Clone, PartialEq, Eq)]
pub enum color {
    red = 0,
    green = 5,
    blue = 6,
}

#[repr(C)]
#[derive(Copy, Clone)]
pub union value {
    pub i: c_int,
    pub f: f32,
}

#[repr(C)]
#[derive(Copy, Clone)]
pub struct Handle {
    _private: [u8; 0],
}

pub type Callback = Option<unsafe extern "C" fn(c_int)>;
```

Generated `include/types.h`:

```c
#pragma once
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

typedef struct point point;
enum color : int;
typedef enum color color;
typedef union value value;
typedef struct Handle Handle;

typedef void (*Callback)(int);

struct point {
    int32_t x;
    int32_t y;
    point *next;
    const uint8_t *name;
};

enum color : int {
    red = 0,
    green = 5,
    blue = 6,
};

union value {
    int i;
    float f;
};
```

## Supported

- `extern struct`, `extern union`
- unnamed `_: T` fields as padding (doc-hidden `pub` in Rust, named `_ffizz_padding_N` in C)
- file structs (top-level fields), named with `@This()` or the file stem
- `packed struct` with integer, `bool`, integer-backed enum, and nested packed struct fields
- `enum(c_int)`, `enum(u8)`, and other integer-backed enums
- non-exhaustive enums as transparent Rust newtypes (`typedef` integer aliases in C)
- `opaque {}`
- type aliases
- `i8`..`i128`, `u8`..`u128`, `isize`, `usize`, `f32`, `f64`, `bool`
- `c_char`, `c_short`, `c_ushort`, `c_int`, `c_uint`, `c_long`, `c_ulong`, `c_longlong`, `c_ulonglong`
- `*T`, `*const T`, `?*T`, `[*]T`, `[*c]T`
- `[N]T`
- `fn (...) callconv(.c) T` function pointers

Non-null pointers use `NonNull<T>`:

| Zig | Rust |
|---|---|
| `*T` | `NonNull<T>` |
| `[*]T` | `NonNull<T>` |
| `?*T` | `Option<NonNull<T>>` |
| `?[*]T` | `Option<NonNull<T>>` |
| `[*c]T` | `Option<NonNull<T>>` |

`NonNull<T>` does not encode `const`; both `*T` and `*const T` become `NonNull<T>`.

C output targets C23. It uses fixed underlying enum types and forward typedefs so self-referential structs work.

Only `pub` root declarations are emitted. Inside containers, ffizz reads fields, enum variants and the optional configuration below. File-level `//!` and attached `///` doc comments are copied into Rust and C, including comments on fields and enum variants. Rust packed-field docs appear on the generated getter. Ordinary `//` comments are skipped.

### Referencing types from other bindings

Map a Zig namespace to an existing Rust path and a C naming macro to reuse types instead of defining them twice:

```zig
const ast = @import("ast.zig");
const ffizz = .{
    .imports = .{.{ .zig = "ast", .rust_path = "other::ast", .c_macro = "AST_TYPE" }},
};

pub const Data = extern union {
    op: ast.Operator,
    raw: u8,
};
```

The Rust field uses `other::ast::Operator` and C uses `AST_TYPE(Operator)`. Include the external C definitions and define `AST_TYPE` before including the generated header. ffizz does not load the imported file or verify its ABI. Unknown namespaces and undeclared local type names are rejected.

### Generating a single C header

Use `c_preamble` for includes and macros, and `c_epilogue` for functions that use the generated types. Both are file-level string literals, copied only into the C header.

```zig
const ffizz = .{
    .c_type_macro = "API_TYPE",
    .c_macro_defaults = false,
    .c_preamble =
        \\#include "base.h"
        \\#ifndef API_TYPE
        \\#define API_TYPE(name) My##name
        \\#endif
    ,
    .c_epilogue = "void consume(API_TYPE(Item) item);",
};

pub const Item = extern struct { id: u32 };
```

The preamble follows the standard includes and precedes all forward declarations. Set `c_macro_defaults = false` when the preamble supplies its own type and enumerator macros. This skips the default identity definitions and keeps the macro calls in the generated types.

### Type and enum naming

Set `c_type_macro` at file scope to wrap C type declarations and references, including aliases, pointers and callbacks. Use `c_macro` inside an enum to wrap its enumerators. C users can then choose their own prefixes at include time.

```zig
const ffizz = .{ .c_type_macro = "AST_TYPE" };

pub const NodeTag = enum(u16) {
    binary_expression,
    call_expression,

    const ffizz = .{
        .c_macro = "AST_TAG",
        .c_case = .upper,
        .rust_case = .pascal,
    };
};
```

```c
#define AST_TYPE(name) Ast##name
#define AST_TAG(name) AST_##name
#include "types.h"
```

This gives C `AstNodeTag` and `AST_BINARY_EXPRESSION`, Rust `NodeTag::BinaryExpression`, and Zig `NodeTag.binary_expression`. If the consumer omits a configured macro, the header defines it as the identity function. Fields are never prefixed. Rust path keywords such as `super` and C++ keywords such as `class` get a trailing underscore in those languages. C keeps the original member names.

All fields are optional. Both case settings accept `.preserve` (default), `.upper` (uppercase in place), or `.pascal` (capitalize underscore-separated words and remove underscores). Case conversion runs before the C macro. The initializer must be a ZON literal. Names that collide after conversion within an enum are rejected.

For exhaustive enums, set `.rust_try_from = true` in the enum's `ffizz` options to generate `TryFrom` for the backing integer. For example, `NodeTag::try_from(0u16)` returns `Ok(NodeTag::BinaryExpression)` and unrecognized integers are returned as `Err(value)`.

A non-exhaustive enum is a transparent Rust newtype:

```zig
pub const index = enum(u32) {
    _,
};
```

```rust
#[repr(transparent)]
#[derive(Copy, Clone, Default, Debug, PartialEq, Eq, Hash, PartialOrd, Ord)]
pub struct index(pub u32);

impl index {
    pub const fn new(value: u32) -> Self {
        Self(value)
    }

    pub const fn get(self) -> u32 {
        self.0
    }
}
```

```c
typedef uint32_t index;
```

Non-exhaustive enums with variants get the same newtype with associated constants (`state::off`), not free constants.

### File structs

A Zig file with top-level fields is treated as a struct. Use `@This()` to name it:

```zig
// message.zig
pub const message = @This();

id: u32,
payload: body,

pub const body = extern struct {
    len: u64,
};
```

Top-level fields use container syntax, so they are comma-separated. The `@This()` declaration only provides the name; it is not emitted.

Without `@This()`, the file stem names the struct: `message.zig` becomes `message`. That fallback is used by the CLI, the build helper, and `ffizz.parseFile`; `ffizz.parse` takes in-memory source, so file structs passed to it need `@This()`.

C definitions are emitted in dependency order, so a file struct can reference types declared after its fields.

### Packed structs

```zig
pub const flags = packed struct(u8) {
    enabled: bool,
    mode: u3,
    level: i4,
};
```

Rust gets a backing integer, field accessors, and a builder-style `with_*` API:

```rust
#[repr(C)]
#[derive(Copy, Clone, Default)]
pub struct flags {
    pub bits: u8,
}

impl flags {
    pub const fn new() -> Self { /* ... */ }
    pub const fn from_bits(bits: u8) -> Self { /* ... */ }
    pub const fn into_bits(self) -> u8 { /* ... */ }

    #[inline]
    pub const fn enabled(&self) -> bool { /* ... */ }

    #[inline]
    pub const fn set_enabled(&mut self, value: bool) { /* ... */ }

    #[must_use]
    #[inline]
    pub const fn with_enabled(mut self, value: bool) -> Self { /* ... */ }

    #[inline]
    pub const fn mode(&self) -> u8 { /* ... */ }

    #[inline]
    pub const fn set_mode(&mut self, value: u8) { /* ... */ }

    #[must_use]
    #[inline]
    pub const fn with_mode(mut self, value: u8) -> Self { /* ... */ }

    #[inline]
    pub const fn level(&self) -> i8 { /* ... */ }

    #[inline]
    pub const fn set_level(&mut self, value: i8) { /* ... */ }

    #[must_use]
    #[inline]
    pub const fn with_level(mut self, value: i8) -> Self { /* ... */ }
}
```

```rust
let flags = flags::new()
    .with_enabled(true)
    .with_mode(5)
    .with_level(-2);

assert!(flags.enabled());
flags.set_mode(2);
```

C gets bitfields whose storage type matches the packed struct's backing integer:

```c
struct flags {
    uint8_t enabled : 1;
    uint8_t mode : 3;
    int8_t level : 4;
};
```

Nested packed structs work in Rust:

```zig
pub const inner = packed struct(u8) {
    a: bool,
    b: u3,
    c: u4,
};

pub const outer = packed struct(u32) {
    x: u16,
    inner: inner,
    y: u8,
};
```

```rust
let outer = outer::new()
    .with_x(0x1234)
    .with_inner(inner::new().with_a(true).with_b(5).with_c(9))
    .with_y(0xab);

assert!(outer.inner().a());
```

In C, when the whole packed struct fills its backing integer with byte-aligned, naturally aligned, whole-byte fields, nested structs are embedded normally, so `outer.inner.a` works:

```c
struct outer {
    union {
        struct {
            uint16_t x;
            inner inner;
            uint8_t y;
        };
        uint32_t _ffizz_bits;
    };
};
```

The anonymous union forces the alignment of the backing integer. Otherwise, C uses bitfields and flattens nested fields with a `_` prefix, e.g. `inner_a`, `inner_b`, `inner_c`; in that case the nested struct is not exposed as a single C field.

The raw backing integer is exposed as the public `bits` field in Rust. Enum fields are emitted as their backing integer in C because bitfield base types are implementation-defined; the Rust accessors return the enum type.

Zig defines packed struct bits from least significant to most significant, with the ABI of the backing integer. C field order follows target endianness, so the generated header chooses the field order with `#if __BYTE_ORDER__ == __ORDER_BIG_ENDIAN__` to match Zig on both little- and big-endian GCC/Clang targets.

Target-dependent field widths (`c_int`, `isize`, `usize`) and packed unions are rejected.

Not supported: slices (`[]T`), sentinel arrays, tagged unions, error unions, inline anonymous containers, non-`extern` structs/unions.

## Library

```zig
const ffizz = @import("ffizz");

pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;

    var parsed = try ffizz.parse(gpa, source); // source: [:0]const u8
    defer parsed.deinit();

    const rust = try parsed.emit(gpa, .rust);
    defer gpa.free(rust);

    const c = try parsed.emit(gpa, .c);
    defer gpa.free(c);
}
```

`Parsed` owns its parse arena; `deinit` frees it. `parsed.module` exposes the raw type IR if you need it.

With source from disk, use `parseFile`, which also names file structs from the file stem:

```zig
var parsed = try ffizz.parseFile(gpa, init.io, "src/types.zig");
defer parsed.deinit();
```

The build exposes only the `ffizz` module.

## License

MIT. See [LICENSE](LICENSE).
