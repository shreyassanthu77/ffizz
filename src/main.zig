const std = @import("std");
const ffizz = @import("ffizz");

pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;
    const io = init.io;

    var args = try init.minimal.args.iterateAllocator(gpa);
    defer args.deinit();
    _ = args.skip();

    const path = args.next() orelse {
        std.log.err("usage: ffizz <types.zig>", .{});
        return error.MissingInput;
    };

    const source = try std.Io.Dir.cwd().readFileAlloc(io, path, gpa, .unlimited);
    defer gpa.free(source);

    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const allocator = arena.allocator();

    const module = try ffizz.parse.parse(allocator, source);
    const rust = try ffizz.emit_rust.emit(allocator, module);

    try std.Io.File.stdout().writeStreamingAll(io, rust);
}
