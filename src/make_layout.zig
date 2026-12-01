//! Makes src/layout_builtin.json (the layout built into the app) from a source folder:
//!   zig run src/make_layout.zig -- <source folder> src/layout_builtin.json

const std = @import("std");
const tables = @import("tables.zig");
pub fn main(init: std.process.Init) !void {
    const a = init.arena.allocator();
    const args = try init.minimal.args.toSlice(a);
    var l = try tables.fromFolder(a, init.io, args[1]);
    l.from = "built in";
    try std.Io.Dir.cwd().writeFile(init.io, .{ .sub_path = args[2], .data = try tables.toJson(a, l) });
}
