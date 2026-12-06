pub const item = extern struct {
    id: u64,
    flags: u32,
};

pub const status = enum(c_uint) {
    ok,
    failed,
};
