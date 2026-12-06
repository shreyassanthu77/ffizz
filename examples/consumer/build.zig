const std = @import("std");
const ffizz = @import("ffizz");

pub fn build(b: *std.Build) void {
    const g = ffizz.init(b);

    const rs = g.gen(b.path("types.zig"), .rust);
    const h = g.gen(b.path("types.zig"), .c);
    const rs2 = g.gen(b.path("types2.zig"), .rust);
    const h2 = g.gen(b.path("types2.zig"), .c);

    b.getInstallStep().dependOn(&b.addInstallFile(rs, "include/types.rs").step);
    b.getInstallStep().dependOn(&b.addInstallFile(h, "include/types.h").step);
    b.getInstallStep().dependOn(&b.addInstallFile(rs2, "include/types2.rs").step);
    b.getInstallStep().dependOn(&b.addInstallFile(h2, "include/types2.h").step);
}
