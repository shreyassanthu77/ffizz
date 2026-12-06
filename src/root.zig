pub const ir = @import("ir");
pub const parse = @import("parse");
pub const emit_rust = @import("emit_rust");

test {
    _ = parse;
    _ = emit_rust;
}
