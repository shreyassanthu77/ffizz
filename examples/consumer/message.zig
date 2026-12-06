pub const message = @This();

id: u32,
tag: kind,
payload: body,

pub const kind = enum(u8) {
    ping,
    pong,
};

pub const body = extern struct {
    len: u64,
    bytes: [*]const u8,
};
