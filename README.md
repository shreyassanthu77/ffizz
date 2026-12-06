# ffizz

Parse a small subset of Zig FFI type declarations into a type IR, then emit Rust and C.

## Usage

```sh
zig build run -- types.zig
zig build run -- types.zig --rust types.rs --c types.h
```

With no output flags, Rust is written to stdout. C output is C23.

Input is a Zig file containing only `pub const` type declarations:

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

## Build integration

`ffizz.init` resolves the dependency once with `dependencyFromBuildZig`, so the consumer does not call `b.dependency`. `gen` caches one run step per source: requesting `.rust` and `.c` for the same file runs the CLI once and emits both. Different source files get separate run steps.

```zig
// build.zig
const ffizz = @import("ffizz");

pub fn build(b: *std.Build) void {
    const g = ffizz.init(b);

    const rs = g.gen(b.path("src/types.zig"), .rust);
    const h = g.gen(b.path("src/types.zig"), .c);

    b.getInstallStep().dependOn(&b.addInstallFile(rs, "include/types.rs").step);
    b.getInstallStep().dependOn(&b.addInstallFile(h, "include/types.h").step);
}
```

`build.zig.zon` must declare the dependency:

```zig
.dependencies = .{
    .ffizz = .{ .path = "../ffizz" },
},
```

Or wire it manually:

```zig
const dep = b.dependency("ffizz", .{
    .target = b.graph.host,
    .optimize = .Debug,
});
const run = b.addRunArtifact(dep.artifact("ffizz"));
run.addFileArg(b.path("src/types.zig"));
run.addArg("--c");
const header = run.addOutputFileArg2("types.h", .{});
run.addArg("--rust");
const rust = run.addOutputFileArg2("types.rs", .{});
b.getInstallStep().dependOn(&b.addInstallFile(header, "include/types.h").step);
b.getInstallStep().dependOn(&b.addInstallFile(rust, "include/types.rs").step);
```

See `examples/consumer` for a working build.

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
const emit_c = @import("emit_c");

var arena = std.heap.ArenaAllocator.init(gpa);
defer arena.deinit();

const module = try parse.parse(arena.allocator(), source);
const rust = try emit_rust.emit(arena.allocator(), module);
const c = try emit_c.emit(arena.allocator(), module);
```

The build exposes `ir`, `parse`, `emit_rust`, and `emit_c` modules, plus the `ffizz` module re-exporting them.

## Test

```sh
zig build test
```
