//! Everything behind zzz://app/ (the app window's own address - not a network address):
//!   /...            the site's files (site/) and the app's own pages (app_pages/)
//!   /api/check/...  Check file: server-accurate checks and fixes (zon_check.zig)
//!   /api/game/...   Game save: read / pack the save with Remielle's commands (game_save.zig)
//!
//! Called by cef_app.c from CEF's threads; one request at a time (mutex).

const std = @import("std");
const zon_check = @import("zon_check.zig");
const game_save = @import("game_save.zig");
const exe_data = @import("exe_data.zig");
const ck = @import("api_check.zig");
const gm = @import("api_game.zig");
const dt = @import("api_data.zig");
const eg = @import("api_endgame.zig");

extern fn plat_open_file(filter: [*:0]const u16, out: [*]u8, out_len: c_int) c_int;
/// Ctrl + mouse wheel: one zoom step in (1) or out (-1) - cef_app.c, on the window's thread
extern fn zcef_zoom_step(dir: c_int) void;
/// The Remielle server (cef_app.c): started in its own command window, stopped with Ctrl+C
/// Starts a program in its own window, from its own folder (the game's launcher)
/// closes the game (everything running from its folder, never the server) and starts it again

pub var gpa: std.mem.Allocator = undefined;
pub var io: std.Io = undefined;
pub var mutex: std.Io.Mutex = .init;
pub var site_dir: []const u8 = "site";
pub var pages_dir: []const u8 = "app_pages";
pub var data_dir: []const u8 = ".";




pub fn init(a: std.mem.Allocator, i: std.Io, site: []const u8, pages: []const u8, data: []const u8) void {
    gpa = a;
    io = i;
    // own copies: the caller's strings may not outlive this call
    site_dir = a.dupe(u8, site) catch site;
    pages_dir = a.dupe(u8, pages) catch pages;
    data_dir = a.dupe(u8, data) catch data;
    owns_dirs = true;
}
pub var owns_dirs = false;

/// Frees the Check file session and the remembered remielle.exe path (on exit).
pub fn deinit() void {
    gpa.free(ck.c_name);
    ck.c_name = &.{};
    if (ck.c_text) |t| gpa.free(t);
    ck.c_text = null;
    if (ck.c_original) |t| gpa.free(t);
    ck.c_original = null;
    if (ck.c_report) |*r| r.deinit();
    ck.c_report = null;
    if (gm.exe_abs) |e| gpa.free(e);
    gm.exe_abs = null;
    gm.folder = "";
    gm.tried_default = false;
    dt.scanEnd();
    dt.dropData();
    gm.dropNames();
    gm.gate_bypass = false;
    if (ck.acc_arena) |*ar| ar.deinit();
    ck.acc_arena = null;
    zon_check.accepted = &.{};
    if (owns_dirs) {
        gpa.free(site_dir);
        gpa.free(pages_dir);
        gpa.free(data_dir);
        owns_dirs = false;
    }
}

// ---------------------------------------------------------------- C entry points

/// Returns the HTTP status; `out` is gpa-allocated (freed by zapi_free).
pub export fn zapi_handle(path_ptr: [*]const u8, path_len: usize, body_ptr: ?[*]const u8, body_len: usize, out: *?[*]u8, out_len: *usize, mime: *[*:0]const u8) c_int {
    mutex.lockUncancelable(io);
    defer mutex.unlock(io);
    const path = path_ptr[0..path_len];
    const body: []const u8 = if (body_ptr) |b| b[0..body_len] else "";
    var res: Response = handle(path, body) catch |e| blk: {
        var w: std.Io.Writer.Allocating = .init(gpa);
        w.writer.print("{{\"error\":\"{s}\"}}", .{@errorName(e)}) catch {};
        break :blk .{ .status = 500, .mime = "application/json", .data = w.toOwnedSlice() catch &.{} };
    };
    _ = &res;
    out.* = if (res.data.len > 0) res.data.ptr else null;
    out_len.* = res.data.len;
    mime.* = res.mime;
    return res.status;
}

pub export fn zapi_free(p: ?[*]u8, len: usize) void {
    if (p) |x| gpa.free(x[0..len]);
}

/// File pickers must run on the window's thread.
export fn zapi_needs_ui_thread(path_ptr: [*]const u8, path_len: usize) c_int {
    const p = path_ptr[0..path_len];
    return @intFromBool(std.mem.startsWith(u8, p, "/api/game/pick-") or std.mem.startsWith(u8, p, "/api/game/server-start") or std.mem.startsWith(u8, p, "/api/game/client-start") or std.mem.startsWith(u8, p, "/api/game/client-restart") or std.mem.startsWith(u8, p, "/api/zoom"));
}

pub const Response = struct { status: c_int = 200, mime: [*:0]const u8 = "application/json", data: []u8 };

pub fn handle(full: []const u8, body: []const u8) !Response {
    const path = if (std.mem.indexOfScalar(u8, full, '?')) |q| full[0..q] else full;
    if (std.mem.startsWith(u8, path, "/api/")) return api(path[4..], body);
    return file(path);
}

// ---------------------------------------------------------------- files

pub fn file(raw: []const u8) !Response {
    var buf: [1024]u8 = undefined;
    var path = try urlDecode(&buf, raw);
    if (path.len == 0 or std.mem.eql(u8, path, "/")) path = "/index.html";
    if (std.mem.indexOf(u8, path, "..") != null) return notFound();
    const rel = path[1..];
    // the app's own pages first, then the site
    for ([_][]const u8{ pages_dir, site_dir }) |dir| {
        const full = try std.fs.path.join(gpa, &.{ dir, rel });
        defer gpa.free(full);
        const data = std.Io.Dir.cwd().readFileAlloc(io, full, gpa, .limited(256 << 20)) catch continue;
        return .{ .mime = mimeOf(rel), .data = data };
    }
    return notFound();
}

pub fn notFound() !Response {
    return .{ .status = 404, .mime = "text/plain", .data = try gpa.dupe(u8, "Not found") };
}

pub fn urlDecode(buf: []u8, s: []const u8) ![]const u8 {
    var o: usize = 0;
    var i: usize = 0;
    while (i < s.len) : (i += 1) {
        if (o >= buf.len) return error.NameTooLong;
        if (s[i] == '%' and i + 2 < s.len) {
            buf[o] = std.fmt.parseInt(u8, s[i + 1 .. i + 3], 16) catch '%';
            i += 2;
        } else buf[o] = s[i];
        o += 1;
    }
    return buf[0..o];
}

pub fn mimeOf(p: []const u8) [*:0]const u8 {
    const ext = std.fs.path.extension(p);
    const map = [_]struct { e: []const u8, m: [*:0]const u8 }{
        .{ .e = ".html", .m = "text/html; charset=utf-8" },  .{ .e = ".js", .m = "text/javascript; charset=utf-8" },
        .{ .e = ".css", .m = "text/css; charset=utf-8" },    .{ .e = ".json", .m = "application/json" },
        .{ .e = ".webp", .m = "image/webp" },                .{ .e = ".png", .m = "image/png" },
        .{ .e = ".jpg", .m = "image/jpeg" },                 .{ .e = ".svg", .m = "image/svg+xml" },
        .{ .e = ".zon", .m = "text/plain; charset=utf-8" }, .{ .e = ".txt", .m = "text/plain; charset=utf-8" },
    };
    for (map) |x| if (std.ascii.eqlIgnoreCase(ext, x.e)) return x.m;
    return "application/octet-stream";
}

// ---------------------------------------------------------------- API

pub fn json(v: anytype) !Response {
    const data = try std.json.Stringify.valueAlloc(gpa, v, .{});
    return .{ .data = data };
}

pub fn parse(body: []const u8) !std.json.Parsed(std.json.Value) {
    return std.json.parseFromSlice(std.json.Value, gpa, if (body.len == 0) "{}" else body, .{});
}
pub fn getStr(v: std.json.Value, k: []const u8) []const u8 {
    if (v != .object) return "";
    const x = v.object.get(k) orelse return "";
    return if (x == .string) x.string else "";
}
pub fn getInt(v: std.json.Value, k: []const u8) ?i64 {
    if (v != .object) return null;
    const x = v.object.get(k) orelse return null;
    return switch (x) {
        .integer => |i| i,
        .float => |f| @intFromFloat(f),
        else => null,
    };
}

pub fn api(path: []const u8, body: []const u8) !Response {
    if (std.mem.eql(u8, path, "/ping")) return json(.{ .app = true });
    if (std.mem.startsWith(u8, path, "/check/")) return ck.check(path[6..], body);
    if (std.mem.startsWith(u8, path, "/game/")) return gm.gameApi(path[5..], body);
    if (std.mem.eql(u8, path, "/data")) return dt.dataApi();
    if (std.mem.eql(u8, path, "/lookup")) return dt.lookupApi();
    if (std.mem.eql(u8, path, "/scan")) return dt.scanApi();
    if (std.mem.startsWith(u8, path, "/endgame")) return eg.endgameApi(path[8..], body);
    if (std.mem.eql(u8, path, "/zoom")) {
        const p = try parse(body);
        defer p.deinit();
        const d = getInt(p.value, "d") orelse 0;
        if (d != 0) zcef_zoom_step(if (d > 0) 1 else -1);
        return json(.{ .ok = true });
    }
    return notFound();
}

// ---------------------------------------------------------------- Check file
