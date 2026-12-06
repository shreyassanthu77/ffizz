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
- `enum(c_int)`, `enum(u8)`, and other integer-backed enums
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

Not supported: slices (`[]T`), sentinel arrays, packed structs/bitfields, tagged unions, error unions, inline anonymous containers, non-`extern` structs/unions.

## Library

```zig
const parse = @import("parse");
const emit_rust = @import("emit_rust");
const emit_c = @import("emit_c");

var arena = std.heap.ArenaAllocator.init(gpa);
defer arena.deinit();

const module = try parse.parse(arena.allocator(), source); // source: [:0]const u8
const rust = try emit_rust.emit(arena.allocator(), module);
const c = try emit_c.emit(arena.allocator(), module);
```

The build exposes `ir`, `parse`, `emit_rust`, and `emit_c` modules, plus the `ffizz` module re-exporting them.

## License

MIT. See [LICENSE](LICENSE).
