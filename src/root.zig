pub const ir = @import("ir");
pub const parse = @import("parse");
pub const emit_rust = @import("emit_rust");
pub const emit_c = @import("emit_c");

test {
    _ = parse;
    _ = emit_rust;
    _ = emit_c;
}
