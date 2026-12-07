//! /api/game/...: the server exe and bootstrap, the server, reading / packing player saves.

const std = @import("std");
const zon_check = @import("zon_check.zig");
const game_save = @import("game_save.zig");
const exe_data = @import("exe_data.zig");
const api = @import("api.zig");
const ck = @import("api_check.zig");
const gm = @import("api_game.zig");
const dt = @import("api_data.zig");
const eg = @import("api_endgame.zig");
extern fn plat_open_file(filter: [*:0]const u16, out: [*]u8, out_len: c_int) c_int;
extern fn zcef_zoom_step(dir: c_int) void;
extern fn plat_server_start(exe: [*:0]const u8, dir: [*:0]const u8) c_int;
extern fn plat_server_running() c_int;
extern fn plat_server_stop() c_int;
/// a server already running from this exe: 1 taken over, 2 running as administrator, 0 none
extern fn plat_server_find(exe: [*:0]const u8) c_int;
/// exit code of a server that closed by itself since last asked (-1: none)
extern fn plat_server_last_exit() c_longlong;
extern fn plat_launch(exe: [*:0]const u8, dir: [*:0]const u8) c_int;
extern fn plat_game_restart(exe: [*:0]const u8, dir: [*:0]const u8) c_int;

// Game save
pub var exe_abs: ?[:0]u8 = null;
pub var folder: []const u8 = "";
pub var player: u32 = 1;
pub var tried_default = false;
/// "Open anyway" on the start screen (no server exe / source folder): until the app closes
pub var gate_bypass = false;

pub fn game() ?game_save.Game {
    const e = exe_abs orelse return null;
    return .{ .exe = e, .folder = folder, .storage = storageName() };
}

// ---- The source folder (the server's source code, optional): where the app learns the exact
// layout of the exe's game tables and the .zon fields (tables.zig). Remembered in source-path.txt.
pub fn sourcePath(a: std.mem.Allocator) ?[]const u8 {
    const keep = std.fs.path.join(a, &.{ api.data_dir, "source-path.txt" }) catch return null;
    const p = std.Io.Dir.cwd().readFileAlloc(api.io, keep, a, .limited(4096)) catch return null;
    const t = std.mem.trim(u8, p, " \r\n");
    return if (t.len > 0) t else null;
}

fn isSourceFolder(a: std.mem.Allocator, dir: []const u8) bool {
    for ([_][]const []const u8{ &.{ "src", "templates.zig" }, &.{ "src", "Player", "Zon.zig" } }) |parts| {
        var all: std.ArrayList([]const u8) = .empty;
        all.append(a, dir) catch return false;
        all.appendSlice(a, parts) catch return false;
        const p = std.fs.path.join(a, all.items) catch return false;
        std.Io.Dir.cwd().access(api.io, p, .{}) catch return false;
    }
    return true;
}

// ---- The server's own names for its storage folder and config file. The server was renamed
// before (remielle -> cecilia) and its files with it, so they're read from the server exe
// (its built-in defaults), never assumed. Re-read when the exe changes.
var names_for: []u8 = &.{};
var names_size: u64 = 0;
var names_mtime: i128 = 0;
var storage_buf: [48]u8 = undefined;
var storage_default: []const u8 = "";
var config_buf: [48]u8 = undefined;
var config_default: []const u8 = "";
var storage_buf2: [256]u8 = undefined;

pub fn dropNames() void {
    api.gpa.free(names_for);
    names_for = &.{};
    storage_default = "";
    config_default = "";
}

/// The exe's name without ".exe" ("remielle" for remielle.exe).
fn exeStem() []const u8 {
    const e = exe_abs orelse return "server";
    const b = std.fs.path.basename(e);
    return if (std.ascii.endsWithIgnoreCase(b, ".exe")) b[0 .. b.len - 4] else b;
}

fn readNames() void {
    const e = exe_abs orelse return;
    const st = std.Io.Dir.cwd().statFile(api.io, e, .{}) catch null;
    const size: u64 = if (st) |x| x.size else 0;
    const mtime: i128 = if (st) |x| x.mtime.nanoseconds else 0;
    if (std.mem.eql(u8, names_for, e) and size == names_size and mtime == names_mtime) return;
    dropNames();
    names_for = api.gpa.dupe(u8, e) catch return;
    names_size = size;
    names_mtime = mtime;
    const bytes = std.Io.Dir.cwd().readFileAlloc(api.io, e, api.gpa, .limited(256 << 20)) catch return;
    defer api.gpa.free(bytes);
    if (exe_data.defaultName(bytes, "-storage")) |n| if (n.len <= storage_buf.len) {
        @memcpy(storage_buf[0..n.len], n);
        storage_default = storage_buf[0..n.len];
    };
    if (exe_data.defaultName(bytes, ".zon")) |n| if (n.len <= config_buf.len) {
        @memcpy(config_buf[0..n.len], n);
        config_default = config_buf[0..n.len];
    };
}

/// The server's config file name (next to the exe): the exe's own default, else <exe name>.zon.
pub fn configName() []const u8 {
    readNames();
    if (config_default.len > 0) return config_default;
    return std.fmt.bufPrint(&config_buf, "{s}.zon", .{exeStem()}) catch "server.zon";
}

fn hasPlayers(name: []const u8) bool {
    var buf: [1024]u8 = undefined;
    const p = std.fmt.bufPrint(&buf, "{s}{s}{s}{s}players", .{ folder, std.fs.path.sep_str, name, std.fs.path.sep_str }) catch return false;
    std.Io.Dir.cwd().access(api.io, p, .{}) catch return false;
    return true;
}

/// The server's storage folder (next to the exe): the exe's own default name, else
/// <exe name>-storage; if that one has no players folder but exactly one other *-storage
/// folder there does, that one.
pub fn storageName() []const u8 {
    readNames();
    const want = if (storage_default.len > 0) storage_default else (std.fmt.bufPrint(&storage_buf, "{s}-storage", .{exeStem()}) catch "remielle-storage");
    if (hasPlayers(want)) return want;
    var d = std.Io.Dir.cwd().openDir(api.io, folder, .{ .iterate = true }) catch return want;
    defer d.close(api.io);
    var it = d.iterate();
    var found: ?[]const u8 = null;
    var count: usize = 0;
    while (it.next(api.io) catch null) |en| {
        if (en.kind != .directory or !std.mem.endsWith(u8, en.name, "-storage") or en.name.len > storage_buf2.len) continue;
        if (!hasPlayers(en.name)) continue;
        count += 1;
        @memcpy(storage_buf2[0..en.name.len], en.name);
        found = storage_buf2[0..en.name.len];
    }
    return if (count == 1) found.? else want;
}

pub fn setExe(path: []const u8) !void {
    const abs = try std.Io.Dir.cwd().realPathFileAlloc(api.io, path, api.gpa);
    if (exe_abs) |old| api.gpa.free(old);
    exe_abs = abs;
    folder = std.fs.path.dirname(abs) orelse ".";
    // remembered for next time (if that fails, the pick still works now and the app says so)
    const keep = try std.fs.path.join(api.gpa, &.{ api.data_dir, "remielle-path.txt" });
    defer api.gpa.free(keep);
    remember_failed = false;
    std.Io.Dir.cwd().writeFile(api.io, .{ .sub_path = keep, .data = abs }) catch {
        remember_failed = true;
    };
}
/// the last picked server exe couldn't be saved for next time
var remember_failed = false;

/// remielle.exe: the one picked last time, else one in the current folder.
pub fn findExe() void {
    if (tried_default or exe_abs != null) return;
    tried_default = true;
    const keep = std.fs.path.join(api.gpa, &.{ api.data_dir, "remielle-path.txt" }) catch return;
    defer api.gpa.free(keep);
    if (std.Io.Dir.cwd().readFileAlloc(api.io, keep, api.gpa, .limited(4096))) |p| {
        defer api.gpa.free(p);
        const t = std.mem.trim(u8, p, " \r\n");
        if (setExe(t)) |_| return else |_| {}
    } else |_| {}
    // one next to the app, by the names the server has had
    setExe("remielle.exe") catch setExe("cecilia.exe") catch {};
}

pub fn winErr(rc: c_int) []const u8 {
    return switch (rc) {
        1223 => "you clicked No on Windows' prompt",
        2, 3 => "the file isn't there any more - pick it again",
        5 => "Windows denied access",
        740 => "it needs to run as administrator",
        else => "unexpected",
    };
}

/// The game's launcher: remielle-bootstrap in the CNBetaWin client folder (it starts the beta
/// with thaumiel.dll and needs admin rights), remembered in client-path.txt.
pub fn clientPath(a: std.mem.Allocator) []const u8 {
    const keep = std.fs.path.join(a, &.{ api.data_dir, "client-path.txt" }) catch return "";
    const p = std.Io.Dir.cwd().readFileAlloc(api.io, keep, a, .limited(4096)) catch return "";
    return std.mem.trim(u8, p, " \r\n");
}

/// Is the server running? 1 yes (from here, or found and taken over), 2 yes but as
/// administrator (can't be stopped from here), 0 no.
pub fn serverState() c_int {
    if (plat_server_running() != 0) return 1;
    const e = exe_abs orelse return 0;
    return plat_server_find(e.ptr);
}

/// "the server closed by itself (exit code 3)" - remembered until it's shown once
var server_exit: i64 = -1;

pub fn gameState(a: std.mem.Allocator, msg: []const u8, ok: bool) !api.Response {
    findExe();
    const srv = serverState();
    const ex = plat_server_last_exit();
    if (ex >= 0) server_exit = ex;
    defer server_exit = -1;
    const g = game();
    const players = if (g) |x| game_save.listPlayers(a, api.io, x) catch &.{} else &.{};
    if (players.len > 0 and std.mem.indexOfScalar(u32, players, player) == null) player = players[0];
    const backups = if (g) |x| game_save.listBackups(a, api.io, x, player) catch &.{} else &.{};
    var errors: usize = 0;
    if (ck.c_report) |r| errors = r.errorCount();
    return api.json(.{
        .exe = if (exe_abs) |e| @as([]const u8, e) else "",
        .folder = folder,
        .players = players,
        .player = player,
        .backups = backups,
        .file_open = ck.c_text != null,
        .file_name = ck.c_name,
        .file_errors = errors,
        .server = srv == 1,
        .server_admin = srv == 2,
        .server_exit = server_exit,
        .client = clientPath(a),
        .config_name = if (exe_abs != null) configName() else "",
        .source = sourcePath(a) orelse "",
        .gate_bypass = gate_bypass,
        .source_ok = if (sourcePath(a)) |sp| isSourceFolder(a, sp) else false,
        .storage_name = if (exe_abs != null) storageName() else "",
        .message = msg,
        .ok = ok,
    });
}

pub fn gameApi(path: []const u8, body: []const u8) !api.Response {
    var arena = std.heap.ArenaAllocator.init(api.gpa);
    defer arena.deinit();
    const a = arena.allocator();
    if (std.mem.eql(u8, path, "/state")) return gameState(a, "", true);
    if (std.mem.eql(u8, path, "/pick-exe")) {
        var out: [2048]u8 = undefined;
        const filter = std.unicode.utf8ToUtf16LeStringLiteral("Server exe (*.exe)\x00*.exe\x00");
        if (plat_open_file(filter, &out, out.len) == 0) return gameState(a, "", true);
        const p = std.mem.sliceTo(&out, 0);
        setExe(p) catch |e| return gameState(a, try std.fmt.allocPrint(a, "Couldn't use that file ({s}).", .{@errorName(e)}), false);
        if (remember_failed) return gameState(a, "Picked - but the app couldn't save it for next time (its data folder isn't writable), so you'll have to pick it again after a restart.", false);
        return gameState(a, "", true);
    }
    if (std.mem.eql(u8, path, "/gate-bypass")) {
        gate_bypass = true;
        return gameState(a, "Opened without everything connected - until the app is closed.", true);
    }
    if (std.mem.eql(u8, path, "/pick-source")) {
        // a folder: pick its build.zig (Windows' file picker), the folder is where it is
        var out: [2048]u8 = undefined;
        const filter = std.unicode.utf8ToUtf16LeStringLiteral("Source folder's build.zig\x00build.zig\x00All files\x00*.*\x00");
        if (plat_open_file(filter, &out, out.len) == 0) return gameState(a, "", true);
        const picked = std.mem.sliceTo(&out, 0);
        const dir = std.fs.path.dirname(picked) orelse return gameState(a, "That's not in a folder.", false);
        if (!isSourceFolder(a, dir)) return gameState(a, "That folder isn't the server's source (it needs src/templates.zig and src/Player/Zon.zig). Nothing was changed.", false);
        const keep = try std.fs.path.join(a, &.{ api.data_dir, "source-path.txt" });
        std.Io.Dir.cwd().writeFile(api.io, .{ .sub_path = keep, .data = dir }) catch |e|
            return gameState(a, try std.fmt.allocPrint(a, "Couldn't remember it ({s}).", .{@errorName(e)}), false);
        dt.forget(); // read the exe again with the new layout
        return gameState(a, "Source folder picked. The server exe is read again with its layout.", true);
    }
    if (std.mem.eql(u8, path, "/clear-source")) {
        const keep = try std.fs.path.join(a, &.{ api.data_dir, "source-path.txt" });
        std.Io.Dir.cwd().writeFile(api.io, .{ .sub_path = keep, .data = "" }) catch |e|
            return gameState(a, try std.fmt.allocPrint(a, "Couldn't forget it ({s}) - nothing was changed.", .{@errorName(e)}), false);
        dt.forget();
        return gameState(a, "Source folder forgotten. The app uses the saved copy of its layout.", true);
    }
    if (std.mem.eql(u8, path, "/pick-client")) {
        var out: [2048]u8 = undefined;
        const filter = std.unicode.utf8ToUtf16LeStringLiteral("Bootstrap (*bootstrap*.exe)\x00*bootstrap*.exe\x00Programs (*.exe)\x00*.exe\x00");
        if (plat_open_file(filter, &out, out.len) == 0) return gameState(a, "", true);
        const picked = std.mem.sliceTo(&out, 0);
        if (exe_abs) |e| if (std.mem.eql(u8, picked, e))
            return gameState(a, "That's the server exe. Pick the bootstrap in your game client folder.", false);
        const keep = try std.fs.path.join(a, &.{ api.data_dir, "client-path.txt" });
        std.Io.Dir.cwd().writeFile(api.io, .{ .sub_path = keep, .data = picked }) catch |e|
            return gameState(a, try std.fmt.allocPrint(a, "Couldn't remember it ({s}).", .{@errorName(e)}), false);
        return gameState(a, "", true);
    }
    if (std.mem.eql(u8, path, "/client-restart")) {
        const c = clientPath(a);
        if (c.len == 0) return gameState(a, "Pick the bootstrap first.", false);
        const exe = try a.dupeSentinel(u8, c, 0);
        const dir = try a.dupeSentinel(u8, std.fs.path.dirname(c) orelse ".", 0);
        const rc = plat_game_restart(exe.ptr, dir.ptr);
        if (rc != 0) return gameState(a, try std.fmt.allocPrint(a, "Couldn't restart the game ({s}, Windows error {d}).", .{ winErr(rc), rc }), false);
        return gameState(a, "Game restarting: closed it, starting the bootstrap again.", true);
    }
    if (std.mem.eql(u8, path, "/client-start")) {
        const c = clientPath(a);
        if (c.len == 0) return gameState(a, "Pick the bootstrap first.", false);
        const exe = try a.dupeSentinel(u8, c, 0);
        const dir = try a.dupeSentinel(u8, std.fs.path.dirname(c) orelse ".", 0);
        const rc = plat_launch(exe.ptr, dir.ptr);
        if (rc != 0) return gameState(a, try std.fmt.allocPrint(a, "Couldn't start the game ({s}, Windows error {d}).", .{ winErr(rc), rc }), false);
        return gameState(a, if (serverState() != 0) "Game started." else "Game started. (The server isn't running - start it too.)", true);
    }
    const p = try api.parse(body);
    defer p.deinit();
    if (std.mem.eql(u8, path, "/player")) {
        if (api.getInt(p.value, "id")) |id| player = @intCast(@max(0, id));
        return gameState(a, "", true);
    }
    const g = game() orelse return gameState(a, "Pick the server exe first.", false);
    if (std.mem.eql(u8, path, "/server-start")) {
        if (serverState() == 1) return gameState(a, "The server is already running.", true);
        if (serverState() == 2) return gameState(a, "The server is already running (as administrator).", true);
        const dir = try a.dupeSentinel(u8, folder, 0);
        const rc = plat_server_start(exe_abs.?.ptr, dir.ptr);
        if (rc != 0) return gameState(a, try std.fmt.allocPrint(a, "Couldn't start the server exe ({s}, Windows error {d}).", .{ winErr(rc), rc }), false);
        return gameState(a, "Server started in its own window.", true);
    }
    if (std.mem.eql(u8, path, "/server-stop")) {
        const st = serverState();
        if (st == 2) return gameState(a, "The server runs as administrator, so the app can't stop it - close its window.", false);
        if (st == 0) return gameState(a, "The server isn't running.", true);
        return switch (plat_server_stop()) {
            1 => gameState(a, "Server stopped.", true),
            2 => gameState(a, "Server stopped (it didn't close by itself within 4 seconds, so the app closed it; saves are kept).", true),
            else => gameState(a, "The server didn't stop (if it runs as administrator, the app can't stop it) - close its window yourself.", false),
        };
    }
    // Packing works with the server running (the guide's way: pack, then log out and back in).
    const relog = " Log out and back in to the game to see it.";
    if (std.mem.eql(u8, path, "/read")) {
        const r = try game_save.printPlayer(a, api.io, g, player);
        if (!r.out.ok) return gameState(a, r.out.msg, false);
        try ck.openText(std.fs.path.basename(r.zon_path), r.zon.?);
        return gameState(a, r.out.msg, true);
    }
    if (std.mem.eql(u8, path, "/pack")) {
        const t = ck.c_text orelse return gameState(a, "Open or read a file in Check file first.", false);
        if (ck.c_report) |r| if (r.errorCount() > 0) return gameState(a, "Check file still shows errors - a file with errors is never packed.", false);
        const r = try game_save.pack(a, api.io, g, player, t);
        return gameState(a, if (r.ok) try std.mem.concat(a, u8, &.{ r.msg, relog }) else r.msg, r.ok);
    }
    // the site's .zon editor: its whole file, checked here first (it also shows up in Check
    // file, so any error can be fixed there)
    if (std.mem.eql(u8, path, "/pack-text")) {
        const text = api.getStr(p.value, "text");
        if (text.len == 0) return gameState(a, "The .zon editor has no file loaded.", false);
        const name = api.getStr(p.value, "name");
        try ck.openText(if (name.len > 0) name else "zon-editor.zon", text);
        const r = ck.c_report.?;
        const n = r.errorCount();
        if (n > 0) {
            for (r.problems) |pr| if (pr.sev == .err) {
                return gameState(a, try std.fmt.allocPrint(a, "Not packed: the file has {d} error{s} (first: line {d}:{d} {s}). It's open in App tools > Check file to fix.", .{ n, if (n == 1) "" else "s", pr.line, pr.col, pr.msg }), false);
            };
        }
        const res = try game_save.pack(a, api.io, g, player, ck.c_text.?);
        return gameState(a, if (res.ok) try std.mem.concat(a, u8, &.{ res.msg, relog }) else res.msg, res.ok);
    }
    if (std.mem.eql(u8, path, "/check-save")) {
        const r = try game_save.checkSave(a, api.io, g, player);
        return gameState(a, r.msg, r.ok);
    }
    if (std.mem.eql(u8, path, "/restore")) {
        const r = try game_save.restore(a, api.io, g, player, api.getStr(p.value, "name"));
        return gameState(a, if (r.ok) try std.mem.concat(a, u8, &.{ r.msg, relog }) else r.msg, r.ok);
    }
    return api.notFound();
}

// ---------------------------------------------------------------- Game data (from remielle.exe)
