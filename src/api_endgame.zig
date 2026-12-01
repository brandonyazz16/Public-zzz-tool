//! /api/endgame/...: which Deadly Assault zones the server config uses. Only Floor 1-3 and
//! Adversity 1-2 are written (owner's choice); saving takes every other zone out of the config's .hadal.

const std = @import("std");
const zon_check = @import("zon_check.zig");
const game_save = @import("game_save.zig");
const exe_data = @import("exe_data.zig");
const api = @import("api.zig");
const ck = @import("api_check.zig");
const gm = @import("api_game.zig");
const dt = @import("api_data.zig");
const eg = @import("api_endgame.zig");

/// The only entrances the app writes to the server config (owner: Deadly Assault Floor 1-3 and
/// Adversity 1-2).
pub const kept = [_][]const u8{ "boss_challenge_trial_1", "boss_challenge_trial_2", "boss_challenge_trial_3", "boss_challenge_adversity_1", "boss_challenge_adversity_2" };
fn isKept(name: []const u8) bool {
    for (kept) |k| if (std.mem.eql(u8, k, name)) return true;
    return false;
}

pub const ZoneOut = struct { entrance: []const u8, id: u32, valid: bool };

pub fn configPath(a: std.mem.Allocator) ![]const u8 {
    return std.fs.path.join(a, &.{ gm.folder, gm.configName() });
}

/// The `.entrance = .name, .id = n` pairs in a config file's text, in order.
pub fn parseZones(a: std.mem.Allocator, t: []const u8) ![]exe_data.Zone {
    var out: std.ArrayList(exe_data.Zone) = .empty;
    const h = std.mem.indexOf(u8, t, ".hadal") orelse return out.items;
    var pos = h;
    while (std.mem.indexOfPos(u8, t, pos, ".entrance")) |at| {
        var i = at + ".entrance".len;
        while (i < t.len and (t[i] == ' ' or t[i] == '=' or t[i] == '\t')) i += 1;
        if (i >= t.len or t[i] != '.') break;
        i += 1;
        const ns = i;
        while (i < t.len and (std.ascii.isAlphanumeric(t[i]) or t[i] == '_')) i += 1;
        const name = t[ns..i];
        const idk = std.mem.indexOfPos(u8, t, i, ".id") orelse break;
        var j = idk + 3;
        while (j < t.len and (t[j] == ' ' or t[j] == '=' or t[j] == '\t')) j += 1;
        const vs = j;
        while (j < t.len and std.ascii.isDigit(t[j])) j += 1;
        const id = std.fmt.parseInt(u32, t[vs..j], 10) catch break;
        if (exe_data.entranceValue(name)) |v| try out.append(a, .{ .entrance = v, .id = id });
        pos = j;
    }
    return out.items;
}

pub fn isValidZone(id: u32) bool {
    const ids = dt.d_zone_ids orelse return true;
    return std.mem.indexOfScalar(u32, ids, id) != null;
}

pub fn zonesOut(a: std.mem.Allocator, zs: []const exe_data.Zone) ![]ZoneOut {
    var out: std.ArrayList(ZoneOut) = .empty;
    for (zs) |z| try out.append(a, .{ .entrance = exe_data.entranceName(z.entrance) orelse "?", .id = z.id, .valid = isValidZone(z.id) });
    return out.items;
}

/// Replaces the config's whole `.hadal = .{ ... }` value (or adds it), keeping everything else.
pub fn writeHadal(a: std.mem.Allocator, old: ?[]const u8, block: []const u8) ![]const u8 {
    const t = old orelse return std.fmt.allocPrint(a, ".{{\n{s}\n}}\n", .{block});
    if (std.mem.indexOf(u8, t, ".hadal")) |h| {
        const ob = std.mem.indexOfScalarPos(u8, t, h, '{') orelse return error.BadConfig;
        var depth: usize = 0;
        var i = ob;
        while (i < t.len) : (i += 1) {
            if (t[i] == '{') depth += 1 else if (t[i] == '}') {
                depth -= 1;
                if (depth == 0) break;
            }
        }
        if (i >= t.len) return error.BadConfig;
        var end = i + 1;
        if (end < t.len and t[end] == ',') end += 1;
        // start of the line holding .hadal
        var ls = h;
        while (ls > 0 and t[ls - 1] != '\n') ls -= 1;
        return std.mem.concat(a, u8, &.{ t[0..ls], block, t[end..] });
    }
    const open = std.mem.indexOf(u8, t, ".{") orelse return error.BadConfig;
    return std.mem.concat(a, u8, &.{ t[0 .. open + 2], "\n", block, t[open + 2 ..] });
}

pub fn endgameApi(path: []const u8, body: []const u8) !api.Response {
    var arena = std.heap.ArenaAllocator.init(api.gpa);
    defer arena.deinit();
    const a = arena.allocator();
    dt.loadData();
    if (gm.exe_abs == null) return api.json(.{ .ok = false, .message = "Pick the server exe in Game save first." });
    const cfg = try configPath(a);
    const cn = gm.configName(); // the server config's name, for messages
    const old: ?[]const u8 = std.Io.Dir.cwd().readFileAlloc(api.io, cfg, a, .limited(4 << 20)) catch null;
    var message: []const u8 = "";
    var ok = true;
    if (std.mem.eql(u8, path, "/save")) {
        const p = try api.parse(body);
        defer p.deinit();
        const arr = switch (p.value) {
            .object => |o| if (o.get("zones")) |z| switch (z) {
                .array => |x| x.items,
                else => &.{},
            } else &.{},
            else => &.{},
        };
        var blk: std.ArrayList(u8) = .empty;
        try blk.appendSlice(a, "    .hadal = .{ .zones = .{\n");
        var n: usize = 0;
        for (arr) |it| {
            const name = api.getStr(it, "entrance");
            const id = api.getInt(it, "id") orelse continue;
            if (exe_data.entranceValue(name) == null or !isKept(name) or id < 1000 or id > 99_999_999) continue;
            try blk.print(a, "        .{{ .entrance = .{s}, .id = {d} }},\n", .{ name, id });
            n += 1;
        }
        try blk.appendSlice(a, "    } },");
        if (n == 0) return api.json(.{ .ok = false, .message = "Nothing to save." });
        const text = writeHadal(a, old, blk.items) catch return api.json(.{ .ok = false, .message = try std.fmt.allocPrint(a, "{s} couldn't be read as a config file - nothing was changed.", .{cn}) });
        if (old) |o| {
            const bak = try std.fs.path.join(a, &.{ gm.folder, try std.fmt.allocPrint(a, "{s}.bak", .{cn}) });
            std.Io.Dir.cwd().writeFile(api.io, .{ .sub_path = bak, .data = o }) catch {};
        }
        std.Io.Dir.cwd().writeFile(api.io, .{ .sub_path = cfg, .data = text }) catch return api.json(.{ .ok = false, .message = try std.fmt.allocPrint(a, "Couldn't write {s}.", .{cn}) });
        message = if (old != null) try std.fmt.allocPrint(a, "Saved to {s} (the old one is {s}.bak). Restart the server, then log out and back in.", .{cn, cn}) else try std.fmt.allocPrint(a, "Saved: {s} created next to the server exe. Restart the server, then log out and back in.", .{cn});
        return endgameState(a, message, ok, try std.Io.Dir.cwd().readFileAlloc(api.io, cfg, a, .limited(4 << 20)));
    }
    if (std.mem.eql(u8, path, "/newest")) {
        // every entrance gets the newest zone your exe has for it: the built-in id when the exe
        // still has it, otherwise the current season (the last three of each kind)
        const zs = try newestZones(a);
        if (zs.len == 0) return api.json(.{ .ok = false, .message = "Couldn't read the zones from your server exe." });
        var blk: std.ArrayList(u8) = .empty;
        try blk.appendSlice(a, "    .hadal = .{ .zones = .{\n");
        for (zs) |z| {
            const name = exe_data.entranceName(z.entrance) orelse continue;
            if (isKept(name)) try blk.print(a, "        .{{ .entrance = .{s}, .id = {d} }},\n", .{ name, z.id });
        }
        try blk.appendSlice(a, "    } },");
        const text = writeHadal(a, old, blk.items) catch return api.json(.{ .ok = false, .message = try std.fmt.allocPrint(a, "{s} couldn't be read as a config file - nothing was changed.", .{cn}) });
        if (old) |o| {
            const bak = try std.fs.path.join(a, &.{ gm.folder, try std.fmt.allocPrint(a, "{s}.bak", .{cn}) });
            std.Io.Dir.cwd().writeFile(api.io, .{ .sub_path = bak, .data = o }) catch {};
        }
        std.Io.Dir.cwd().writeFile(api.io, .{ .sub_path = cfg, .data = text }) catch return api.json(.{ .ok = false, .message = try std.fmt.allocPrint(a, "Couldn't write {s}.", .{cn}) });
        return endgameState(a, if (old != null) try std.fmt.allocPrint(a, "{s} now has the newest zones (old one kept as {s}.bak). Restart the server, then log out and back in.", .{cn, cn}) else try std.fmt.allocPrint(a, "{s} created with the newest zones. Restart the server, then log out and back in.", .{cn}), true, text);
    }
    if (std.mem.eql(u8, path, "/restore-backup")) {
        // the previous config comes back; the current one becomes the backup (so this can be undone)
        const bak = try std.fs.path.join(a, &.{ gm.folder, try std.fmt.allocPrint(a, "{s}.bak", .{cn}) });
        const prev = std.Io.Dir.cwd().readFileAlloc(api.io, bak, a, .limited(4 << 20)) catch
            return api.json(.{ .ok = false, .message = try std.fmt.allocPrint(a, "There's no {s}.bak to restore.", .{cn}) });
        if (old) |o| std.Io.Dir.cwd().writeFile(api.io, .{ .sub_path = bak, .data = o }) catch
            return api.json(.{ .ok = false, .message = "Couldn't keep the current config as the backup - nothing was changed." });
        std.Io.Dir.cwd().writeFile(api.io, .{ .sub_path = cfg, .data = prev }) catch return api.json(.{ .ok = false, .message = try std.fmt.allocPrint(a, "Couldn't write {s}.", .{cn}) });
        return endgameState(a, try std.fmt.allocPrint(a, "The previous {s} is back (the one it replaced is now {s}.bak). Restart the server.", .{ cn, cn }), true, prev);
    }
    if (std.mem.eql(u8, path, "/reset")) {
        // back to the server's built-in list: take .hadal out of the server config
        if (old) |o| if (std.mem.indexOf(u8, o, ".hadal") != null) {
            const text = writeHadal(a, o, "") catch return api.json(.{ .ok = false, .message = try std.fmt.allocPrint(a, "{s} couldn't be read - nothing was changed.", .{cn}) });
            const bak = try std.fs.path.join(a, &.{ gm.folder, try std.fmt.allocPrint(a, "{s}.bak", .{cn}) });
            std.Io.Dir.cwd().writeFile(api.io, .{ .sub_path = bak, .data = o }) catch {};
            std.Io.Dir.cwd().writeFile(api.io, .{ .sub_path = cfg, .data = text }) catch return api.json(.{ .ok = false, .message = try std.fmt.allocPrint(a, "Couldn't write {s}.", .{cn}) });
            return endgameState(a, try std.fmt.allocPrint(a, "Back to the server's built-in list (old {s} kept as {s}.bak). Restart the server.", .{cn, cn}), true, text);
        };
        ok = true;
        message = "Already on the server's built-in list.";
    }
    return endgameState(a, message, ok, old);
}

pub fn endgameState(a: std.mem.Allocator, message: []const u8, ok: bool, text: ?[]const u8) !api.Response {
    const from_file = if (text) |t| try parseZones(a, t) else &[_]exe_data.Zone{};
    const builtin = dt.d_hadal orelse &[_]exe_data.Zone{};
    const cur = if (from_file.len > 0) from_file else builtin;
    var shiyu: std.ArrayList(u32) = .empty;
    var da: std.ArrayList(u32) = .empty;
    var other: std.ArrayList(u32) = .empty;
    if (dt.d_zone_ids) |ids| for (ids) |id| {
        if ((id >= 61000 and id < 63000) or (id >= 620000 and id < 630000)) try shiyu.append(a, id) else if ((id >= 690000 and id < 700000) or (id >= 6900000 and id < 7000000)) try da.append(a, id) else try other.append(a, id);
    };
    var names: std.ArrayList([]const u8) = .empty;
    for (exe_data.entrances) |e| try names.append(a, e.name);
    // Deadly Assault: normal or adversity, by the zone's entrance in the exe's ZoneInfo table
    const Kind = struct { id: u32, kind: []const u8 };
    var kinds: std.ArrayList(Kind) = .empty;
    if (dt.d_zone_entrance) |zs| for (zs) |z| {
        const k: []const u8 = switch (z.entrance) {
            9...12 => "normal",
            16...19 => "adversity",
            else => continue,
        };
        try kinds.append(a, .{ .id = z.id, .kind = k });
    };
    return api.json(.{
        .ok = ok,
        .message = message,
        .exe = gm.exe_abs orelse "",
        .config_exists = text != null,
        .from_file = from_file.len > 0,
        .zones = try zonesOut(a, cur),
        .builtin = try zonesOut(a, builtin),
        .entrances = names.items,
        .shiyu_ids = shiyu.items,
        .da_ids = da.items,
        .other_ids = other.items,
        .has_ids = dt.d_zone_ids != null,
        .da_kinds = kinds.items,
        .config_name = gm.configName(),
        .backup_exists = blk: {
            const bak = std.fmt.allocPrint(a, "{s}{s}{s}.bak", .{ gm.folder, std.fs.path.sep_str, gm.configName() }) catch break :blk false;
            std.Io.Dir.cwd().access(api.io, bak, .{}) catch break :blk false;
            break :blk true;
        },
    });
}

/// The newest zone for every entrance: Remielle's built-in id if your exe still has it, else
/// the current season from the exe's zone ids (Shiyu scheduled: the last three 6206x1 ids;
/// Deadly Assault: the last three bosses 6905B11 / 6905B21).
pub fn newestZones(a: std.mem.Allocator) ![]exe_data.Zone {
    const builtin = dt.d_hadal orelse return &.{};
    const ids = dt.d_zone_ids orelse return &.{};
    var sched: std.ArrayList(u32) = .empty;
    var bosses: std.ArrayList(u32) = .empty;
    for (ids) |id| {
        if (id >= 620600 and id < 620700 and id % 10 == 1) try sched.append(a, id);
        if (id >= 6905000 and id < 6906000 and id % 100 == 11) {
            const b = (id / 100) % 10;
            if (std.mem.indexOfScalar(u32, ids, 6905000 + b * 100 + 21) != null) try bosses.append(a, b);
        }
    }
    var out: std.ArrayList(exe_data.Zone) = .empty;
    for (builtin) |z| {
        var id = z.id;
        if (!isValidZone(id)) {
            const n = exe_data.entranceName(z.entrance) orelse "";
            const pick = struct {
                fn last(list: []const u32, k: usize) ?u32 {
                    if (list.len < 3) return null;
                    return list[list.len - 3 + k];
                }
            };
            if (std.mem.startsWith(u8, n, "hadal_zone_scheduled_")) {
                const k: usize = n[n.len - 1] - '1';
                if (pick.last(sched.items, k)) |v| id = v;
            } else if (std.mem.startsWith(u8, n, "boss_challenge_trial_")) {
                const k: usize = n[n.len - 1] - '1';
                if (pick.last(bosses.items, k)) |b| id = 6905000 + b * 100 + 11;
            } else if (std.mem.startsWith(u8, n, "boss_challenge_adversity_")) {
                const num = n[n.len - 1] - '0';
                if (num >= 2) if (pick.last(bosses.items, num - 2)) |b| {
                    id = 6905000 + b * 100 + 21;
                };
            }
        }
        try out.append(a, .{ .entrance = z.entrance, .id = id });
    }
    return out.items;
}
