//! /api/check/...: Check file - open a .zon, check it against the server exe, fix, save.

const std = @import("std");
const zon_check = @import("zon_check.zig");
const game_save = @import("game_save.zig");
const exe_data = @import("exe_data.zig");
const api = @import("api.zig");
const ck = @import("api_check.zig");
const gm = @import("api_game.zig");
const dt = @import("api_data.zig");
const eg = @import("api_endgame.zig");

// Check file session
pub var c_name: []u8 = &.{};
pub var c_text: ?[]u8 = null;
pub var c_original: ?[]u8 = null;
pub var c_report: ?zon_check.Report = null;
pub var c_fixes: u32 = 0;

pub const ProblemOut = struct {
    i: usize,
    sev: []const u8,
    line: u32,
    col: u32,
    msg: []const u8,
    fix: []const u8,
    manual: bool,
    choices: []const []const u8,
    ask: []const u8,
};

pub fn report(a: std.mem.Allocator, extra: []const u8) !api.Response {
    var list: std.ArrayList(ProblemOut) = .empty;
    var errors: usize = 0;
    if (c_report) |r| for (r.problems, 0..) |p, i| {
        var ch: std.ArrayList([]const u8) = .empty;
        for (p.choices) |c| try ch.append(a, c.label);
        if (p.sev == .err) errors += 1;
        try list.append(a, .{ .i = i, .sev = if (p.sev == .err) "error" else "check", .line = p.line, .col = p.col, .msg = p.msg, .fix = if (p.fix != null) p.label() else "", .manual = p.manual, .choices = ch.items, .ask = p.ask orelse "" });
    };
    return api.json(.{
        .open = c_text != null,
        .name = c_name,
        .size = if (c_text) |t| t.len else 0,
        .errors = errors,
        .problems = list.items,
        .fixes_applied = c_fixes,
        .message = extra,
    });
}

// Fields the owner said belong (Check file asks about fields it doesn't know). Kept in
// accepted-fields.txt in the app's data folder, one "kind.field" per line.
pub var acc_arena: ?std.heap.ArenaAllocator = null;
pub fn loadAccepted() void {
    if (acc_arena) |*ar| ar.deinit();
    acc_arena = std.heap.ArenaAllocator.init(api.gpa);
    const a = acc_arena.?.allocator();
    zon_check.accepted = &.{};
    const p = std.fs.path.join(a, &.{ api.data_dir, "accepted-fields.txt" }) catch return;
    const t = std.Io.Dir.cwd().readFileAlloc(api.io, p, a, .limited(1 << 20)) catch return;
    var out: std.ArrayList([]const u8) = .empty;
    var it = std.mem.tokenizeAny(u8, t, "\r\n");
    while (it.next()) |ln| {
        const x = std.mem.trim(u8, ln, " \t");
        if (x.len > 0) out.append(a, x) catch return;
    }
    zon_check.accepted = out.items;
}
pub fn acceptField(key: []const u8) !void {
    for (zon_check.accepted) |x| if (std.mem.eql(u8, x, key)) return;
    var buf: std.ArrayList(u8) = .empty;
    defer buf.deinit(api.gpa);
    for (zon_check.accepted) |x| try buf.print(api.gpa, "{s}\n", .{x});
    try buf.print(api.gpa, "{s}\n", .{key});
    const p = try std.fs.path.join(api.gpa, &.{ api.data_dir, "accepted-fields.txt" });
    defer api.gpa.free(p);
    try std.Io.Dir.cwd().writeFile(api.io, .{ .sub_path = p, .data = buf.items });
    loadAccepted();
}

pub fn setText(new: []const u8) !void {
    dt.loadData(); // Check file uses the names in the user's remielle.exe (if one is picked)
    if (acc_arena == null) loadAccepted();
    const copy = try api.gpa.dupe(u8, new);
    if (c_text) |old| api.gpa.free(old);
    c_text = copy;
    if (c_report) |*r| r.deinit();
    c_report = null;
    c_report = try zon_check.checkWith(api.gpa, copy, c_original);
}

pub fn openText(name: []const u8, text: []const u8) !void {
    api.gpa.free(c_name);
    c_name = try api.gpa.dupe(u8, name);
    if (c_original) |o| api.gpa.free(o);
    c_original = try api.gpa.dupe(u8, text);
    c_fixes = 0;
    try setText(text);
}

pub fn check(path: []const u8, body: []const u8) !api.Response {
    var arena = std.heap.ArenaAllocator.init(api.gpa);
    defer arena.deinit();
    const a = arena.allocator();
    if (std.mem.eql(u8, path, "/open")) {
        const p = try api.parse(body);
        defer p.deinit();
        try openText(api.getStr(p.value, "name"), api.getStr(p.value, "text"));
        return report(a, "");
    }
    if (std.mem.eql(u8, path, "/report")) return report(a, "");
    if (std.mem.eql(u8, path, "/text")) {
        return .{ .mime = "text/plain; charset=utf-8", .data = try api.gpa.dupe(u8, c_text orelse "") };
    }
    if (std.mem.eql(u8, path, "/fix")) {
        const p = try api.parse(body);
        defer p.deinit();
        const r = c_report orelse return report(a, "Open a file first.");
        const i: usize = @intCast(@max(0, api.getInt(p.value, "i") orelse -1));
        if (i >= r.problems.len) return report(a, "That problem is gone - the list was refreshed.");
        const pr = r.problems[i];
        const fx = if (api.getInt(p.value, "choice")) |ci| blk: {
            if (ci < 0 or ci >= pr.choices.len) return report(a, "That choice is gone.");
            break :blk pr.choices[@intCast(ci)].fix;
        } else pr.fix orelse return report(a, "This one has no fix.");
        const out = try zon_check.applyFix(a, c_text.?, fx);
        c_fixes += 1;
        try setText(out);
        return report(a, "Fixed.");
    }
    if (std.mem.eql(u8, path, "/accept")) {
        const p = try api.parse(body);
        defer p.deinit();
        const key = api.getStr(p.value, "key");
        if (key.len == 0 or key.len > 100 or std.mem.indexOfAny(u8, key, "\r\n") != null) return report(a, "No field given.");
        acceptField(key) catch return report(a, "Couldn't save that (accepted-fields.txt).");
        if (c_text) |t| try setText(try a.dupe(u8, t));
        return report(a, try std.fmt.allocPrint(a, "Got it: .{s} is accepted from now on.", .{key}));
    }
    if (std.mem.eql(u8, path, "/fixall")) {
        const t = c_text orelse return report(a, "Open a file first.");
        const res = try zon_check.fixAllWith(api.gpa, a, t, c_original);
        c_fixes += res.applied;
        try setText(res.text);
        return report(a, try std.fmt.allocPrint(a, "Fixed {d}. Removals and new characters are never done by Fix all - use their own buttons.", .{res.applied}));
    }
    return api.notFound();
}

// ---------------------------------------------------------------- Game save
