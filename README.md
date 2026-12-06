# ffizz

Parse a small subset of Zig FFI type declarations into a type IR, then emit Rust.

## Usage

```sh
zig build run -- types.zig
```

`types.zig` must only contain `pub const` type declarations:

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
pub const BytePtr = [*c]u8;
pub const Callback = ?*const fn (c_int) callconv(.c) void;
```

Output:

```sh
zig build run -- types.zig > types.rs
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

Not supported: slices (`[]T`), sentinel arrays, packed structs/bitfields, tagged unions, error unions, inline anonymous containers, non-`extern` structs/unions.

Non-null pointers use `NonNull<T>`:

| Zig | Rust |
|---|---|
| `*T` | `NonNull<T>` |
| `[*]T` | `NonNull<T>` |
| `?*T` | `Option<NonNull<T>>` |
| `?[*]T` | `Option<NonNull<T>>` |
| `[*c]T` | `Option<NonNull<T>>` |

`NonNull<T>` does not encode `const`; both `*T` and `*const T` become `NonNull<T>`. Optional C function pointers become `Option<unsafe extern "C" fn(...)>`.

## Library

```zig
const ir = @import("ir");
const parse = @import("parse");
const emit_rust = @import("emit_rust");

var arena = std.heap.ArenaAllocator.init(gpa);
defer arena.deinit();

const module = try parse.parse(arena.allocator(), source);
const rust = try emit_rust.emit(arena.allocator(), module);
```

The build exposes `ir`, `parse`, and `emit_rust` modules, plus the `ffizz` module re-exporting them.

## Test

```sh
zig build test
```
