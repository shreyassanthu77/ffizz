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
