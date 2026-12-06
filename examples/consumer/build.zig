const std = @import("std");
const ffizz = @import("ffizz");

pub fn build(b: *std.Build) void {
    const g = ffizz.init(b);

    const rs = g.gen(b.path("types.zig"), .rust);
    const h = g.gen(b.path("types.zig"), .c);
    const rs2 = g.gen(b.path("types2.zig"), .rust);
    const h2 = g.gen(b.path("types2.zig"), .c);
    const rs3 = g.gen(b.path("message.zig"), .rust);
    const h3 = g.gen(b.path("message.zig"), .c);
    const rs4 = g.gen(b.path("widget.zig"), .rust);
    const h4 = g.gen(b.path("widget.zig"), .c);

    b.getInstallStep().dependOn(&b.addInstallFile(rs, "include/types.rs").step);
    b.getInstallStep().dependOn(&b.addInstallFile(h, "include/types.h").step);
    b.getInstallStep().dependOn(&b.addInstallFile(rs2, "include/types2.rs").step);
    b.getInstallStep().dependOn(&b.addInstallFile(h2, "include/types2.h").step);
    b.getInstallStep().dependOn(&b.addInstallFile(rs3, "include/message.rs").step);
    b.getInstallStep().dependOn(&b.addInstallFile(h3, "include/message.h").step);
    b.getInstallStep().dependOn(&b.addInstallFile(rs4, "include/widget.rs").step);
    b.getInstallStep().dependOn(&b.addInstallFile(h4, "include/widget.h").step);
}
