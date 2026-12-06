pub const item = extern struct {
    id: u64,
    flags: u32,
    slot: index,
    _: u16,
};

pub const status = enum(c_uint) {
    ok,
    failed,
};

pub const index = enum(u32) {
    _,
};

pub const permissions = packed struct(u8) {
    read: bool,
    write: bool,
    execute: bool,
    reserved: u5 = 0,
};

pub const entry = packed struct(u32) {
    id: u16,
    permissions: permissions,
    reserved: u8 = 0,
};
