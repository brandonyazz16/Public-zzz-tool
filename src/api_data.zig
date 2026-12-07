//! Reading the server exe (the start-up scan, one step at a time) and /api/data, /api/scan.

const std = @import("std");
const sch = @import("zon_schema.zig");
const zon_check = @import("zon_check.zig");
const game_save = @import("game_save.zig");
const exe_data = @import("exe_data.zig");
const tables = @import("tables.zig");
const api = @import("api.zig");
const ck = @import("api_check.zig");
const gm = @import("api_game.zig");
const dt = @import("api_data.zig");
const eg = @import("api_endgame.zig");
const char_names = @import("data_characters.zon");
const weng_names = @import("data_wengines.zon");

// Game data read from remielle.exe (kept until another exe is picked)
pub var d_for: []u8 = &.{};
/// size and change time of the exe when it was read: a rebuilt remielle.exe (same path, e.g.
/// after git pull + zig build) is read again
pub var d_size: u64 = 0;
pub var d_mtime: i128 = 0;
pub var d_chars: ?[]exe_data.Stats = null;
pub var d_wengs: ?[]exe_data.WEngine = null;
/// each W-Engine's name text from the exe (same order as d_wengs; in d_av_arena)
pub var d_weng_text: ?[]?[]const u8 = null;
pub var d_skins: ?[]exe_data.Skin = null;
/// the avatar table and Core table (for filling in characters the site doesn't have yet)
pub var d_av_arena: ?std.heap.ArenaAllocator = null;
pub var d_avatars: ?[]exe_data.Avatar = null;
pub var d_cores: ?[]exe_data.Core = null;
pub var d_pots: ?[]exe_data.Potential = null;
pub var d_hadal: ?[]exe_data.Zone = null;
pub var d_zone_ids: ?[]u32 = null;
/// where the Check file's character list came from: "exe" (its character table) or "fallback"
pub var d_chars_from: []const u8 = "fallback";
/// each zone id's entrance, from the exe's ZoneInfo table (in d_av_arena; null: not found)
pub var d_zone_entrance: ?[]exe_data.Zone = null;
/// .zon field names the exe knows and the checker doesn't ("root.big_scene"); new endgame entrances
pub var d_new_fields: ?[]zon_check.NewField = null;
pub var d_new_entrances: ?[]const []const u8 = null;
/// the exe's names (Check file's lists point into it)
pub var d_names: ?exe_data.Names = null;
pub var d_error: []const u8 = "";
/// The game tables' layout (tables.zig) and where each table is in the exe (in d_av_arena)
pub var d_layout: ?tables.Layout = null;
pub var d_found: []const tables.Found = &.{};
/// source folder: the tables whose row count doesn't match this exe (it's another version)
pub var d_mismatch: []const []const u8 = &.{};
/// the picked source folder couldn't be read
pub var d_source_bad = false;
/// which things were read by the exact layout ("stats", "skins", ...)
pub var d_exact: std.ArrayList([]const u8) = .empty;

pub fn dropData() void {
    if (d_chars) |c| api.gpa.free(c);
    if (d_wengs) |w| api.gpa.free(w);
    if (d_skins) |k| api.gpa.free(k);
    if (d_cores) |k| api.gpa.free(k);
    if (d_hadal) |k| api.gpa.free(k);
    if (d_zone_ids) |k| api.gpa.free(k);
    d_hadal = null;
    d_zone_ids = null;
    d_zone_entrance = null;
    if (d_av_arena) |*ar| ar.deinit();
    d_av_arena = null;
    d_pots = null;
    d_weng_text = null;
    d_new_fields = null;
    d_new_entrances = null;
    d_layout = null;
    d_found = &.{};
    d_mismatch = &.{};
    d_source_bad = false;
    d_exact = .empty;
    d_levels = null;
    zon_check.potentials = zon_check.builtin_potentials;
    d_avatars = null;
    d_cores = null;
    d_chars = null;
    d_wengs = null;
    d_skins = null;
    zon_check.lists = zon_check.builtin_lists;
    zon_check.required_newer = &.{};
    d_chars_from = "fallback";
    if (d_names) |*n| n.deinit();
    d_names = null;
    api.gpa.free(d_for);
    d_for = &.{};
    d_error = "";
}

/// Reads characters and W-Engines from remielle.exe, once per exe.
/// What the start-up scan does, one step per call of /api/scan (the app's loading screen shows each).
pub const scan_labels = [_][]const u8{
    "Opening the server exe",
    "Table layouts",
    "Characters and base stats",
    "W-Engines",
    "Skins",
    "Core stats",
    "Deadly Assault and Shiyu Defense zones",
    "Agents (names, playable)",
    "W-Engine names",
    "New .zon fields and endgame modes",
    "Potential",
    "Names for Check file",
};
pub const scan_total = scan_labels.len;
pub var scan_at: usize = scan_total; // next step; scan_total = not scanning
pub var scan_bytes: ?[]u8 = null;
pub var scan_fresh = false; // the last scan read the file (false: same exe as before, nothing to do)
pub var scan_note_buf: [96]u8 = undefined;
pub var scan_note: []const u8 = "";

pub fn scanEnd() void {
    if (scan_bytes) |b| api.gpa.free(b);
    scan_bytes = null;
    scan_at = scan_total;
}

pub fn note(comptime f: []const u8, args: anytype) void {
    scan_note = std.fmt.bufPrint(&scan_note_buf, f, args) catch "";
}

/// Step 0: is it the same exe as last time? Else read it (the other steps decode from it).
pub fn scanBegin() void {
    scanEnd();
    scan_at = 1;
    scan_fresh = false;
    scan_note = "";
    gm.findExe();
    const e = gm.exe_abs orelse {
        note("no server exe picked", .{});
        return scanEnd();
    };
    const st = std.Io.Dir.cwd().statFile(api.io, e, .{}) catch null;
    const size: u64 = if (st) |x| x.size else 0;
    const mtime: i128 = if (st) |x| x.mtime.nanoseconds else 0;
    if (std.mem.eql(u8, d_for, e) and size == d_size and mtime == d_mtime) {
        note("already read", .{});
        return scanEnd();
    }
    dropData();
    d_for = api.gpa.dupe(u8, e) catch return scanEnd();
    d_size = size;
    d_mtime = mtime;
    scan_bytes = std.Io.Dir.cwd().readFileAlloc(api.io, e, api.gpa, .limited(256 << 20)) catch {
        d_error = "Couldn't read the server exe.";
        note("couldn't read it", .{});
        return scanEnd();
    };
    scan_fresh = true;
    note("{d} MB", .{size >> 20});
    d_av_arena = std.heap.ArenaAllocator.init(api.gpa);
}

pub fn cnt(x: anytype) usize {
    return if (x) |v| v.len else 0;
}

/// Read the exe again on the next request (a new source folder, say).
pub fn forget() void {
    scanEnd();
    dropData();
}

/// Use what the exact layout read? Yes when it's the source folder's matching layout, or when the
/// old reading has nothing or reads the same. When they differ with a saved / built-in layout
/// (maybe another version), the old reading (checked in game) stays.
fn trustExact(comptime T: type, exact: []const T, guessed: ?[]const T) bool {
    const g = guessed orelse return true;
    if (std.mem.eql(u8, (d_layout orelse return false).from, "source folder") and d_mismatch.len == 0) return true;
    if (g.len != exact.len) return false;
    for (g, exact) |x, y| if (!std.meta.eql(x, y)) return false;
    return true;
}

fn contains(list: []const []const u8, x: []const u8) bool {
    for (list) |y| if (std.mem.eql(u8, x, y)) return true;
    return false;
}

fn exactTag(what: []const u8) []const u8 {
    for (d_exact.items) |x| if (std.mem.eql(u8, x, what)) return " (exact)";
    return if (d_layout != null) " (guessed)" else "";
}

/// The layout: the picked source folder, else the saved copy, else the one built in.
fn loadLayout(ar: std.mem.Allocator) void {
    d_layout = null;
    d_source_bad = false;
    if (gm.sourcePath(ar)) |dir| {
        if (tables.fromFolder(ar, api.io, dir)) |l| {
            d_layout = l;
            return;
        } else |_| d_source_bad = true;
    }
    const p = std.fs.path.join(ar, &.{ api.data_dir, "source-layout.json" }) catch return;
    if (std.Io.Dir.cwd().readFileAlloc(api.io, p, ar, .limited(16 << 20))) |text| {
        if (tables.parseJson(ar, text)) |l| {
            var c = l;
            c.from = "saved copy";
            d_layout = c;
            return;
        } else |_| {}
    } else |_| {}
    d_layout = tables.parseJson(ar, tables.builtin_json) catch null;
}

/// Characters the app has seen in a server exe (<data>/characters-known.json): the fallback, with
/// the built-in list, when an exe's character table can't be read. Only ever grows.
fn loadKnownCharacters(ar: std.mem.Allocator) []const []const u8 {
    const p = std.fs.path.join(ar, &.{ api.data_dir, "characters-known.json" }) catch return &.{};
    const text = std.Io.Dir.cwd().readFileAlloc(api.io, p, ar, .limited(1 << 20)) catch return &.{};
    return std.json.parseFromSliceLeaky([]const []const u8, ar, text, .{}) catch &.{};
}
fn saveKnownCharacters(ar: std.mem.Allocator, names: []const []const u8) void {
    const old = loadKnownCharacters(ar);
    var all: std.ArrayList([]const u8) = .empty;
    var seen: std.StringHashMapUnmanaged(void) = .empty;
    for ([_][]const []const u8{ old, names }) |list| for (list) |n| {
        if (seen.contains(n)) continue;
        seen.put(ar, n, {}) catch return;
        all.append(ar, n) catch return;
    };
    if (all.items.len == old.len) return; // nothing new
    const p = std.fs.path.join(ar, &.{ api.data_dir, "characters-known.json" }) catch return;
    const tmp = std.fmt.allocPrint(ar, "{s}.tmp", .{p}) catch return;
    const text = std.json.Stringify.valueAlloc(ar, all.items, .{ .whitespace = .indent_1 }) catch return;
    std.Io.Dir.cwd().writeFile(api.io, .{ .sub_path = tmp, .data = text }) catch return;
    std.Io.Dir.cwd().rename(tmp, std.Io.Dir.cwd(), p, api.io) catch {};
}

fn saveLayout(ar: std.mem.Allocator, l: tables.Layout) void {
    const p = std.fs.path.join(ar, &.{ api.data_dir, "source-layout.json" }) catch return;
    const text = tables.toJson(ar, l) catch return;
    std.Io.Dir.cwd().writeFile(api.io, .{ .sub_path = p, .data = text }) catch {};
}

/// Runs the next step of the scan.
pub fn scanNext() void {
    const i = scan_at;
    if (i == 0 or i >= scan_total) return scanBegin();
    scan_at += 1;
    const bytes = scan_bytes orelse return scanEnd();
    switch (i) {
        1 => {
            // where each game table is, by its real layout (source folder > saved copy > built in)
            const ar = d_av_arena.?.allocator();
            loadLayout(ar);
            var multi: usize = 0;
            if (d_layout) |l| {
                for (l.tables) |t| if (t.fields.len >= 2) {
                    multi += 1;
                };
                d_found = tables.locateAll(ar, bytes, l) catch &.{};
                if (std.mem.eql(u8, l.from, "source folder")) {
                    var mm: std.ArrayList([]const u8) = .empty;
                    for (l.tables) |t| if (t.count > 0 and t.fields.len >= 2) {
                        const f = tables.get(d_found, t.name);
                        if (f == null or f.?.how != .count) mm.append(ar, t.name) catch {};
                    };
                    d_mismatch = mm.items;
                    // the copy for when the source folder is gone (closed source, deleted, moved)
                    if (tables.remember(ar, bytes, l, d_found)) |r| saveLayout(ar, r) else |_| {}
                }
            }
            const from = if (d_layout) |l| l.from else "none";
            if (d_source_bad)
                note("{d} of {d} found ({s}); the picked source folder couldn't be read", .{ d_found.len, multi, from })
            else if (d_mismatch.len > 0)
                note("{d} of {d} found ({s}); it doesn't match this exe ({d} tables differ)", .{ d_found.len, multi, from, d_mismatch.len })
            else
                note("{d} of {d} found ({s})", .{ d_found.len, multi, from });
        },
        2 => {
            d_chars = exe_data.decode(api.gpa, bytes) catch null;
            // by the real layout: the same agents (or, if the old reading failed, every agent id)
            const ar = d_av_arena.?.allocator();
            var ids: std.ArrayList(u32) = .empty;
            if (d_chars) |cs| {
                for (cs) |c| ids.append(ar, c.id) catch {};
            } else if (tables.get(d_found, "AvatarBattle")) |b| for (0..b.count) |r| {
                const id = b.word(bytes, "id", r) orelse continue;
                if (id >= 1000 and id < 10_000) ids.append(ar, id) catch {};
            };
            if (tables.stats(ar, bytes, d_found, ids.items)) |ex| if (ex.len > 0 and trustExact(exe_data.Stats, ex, d_chars)) {
                if (api.gpa.dupe(exe_data.Stats, ex)) |copy| {
                    if (d_chars) |old| api.gpa.free(old);
                    d_chars = copy;
                    d_exact.append(ar, "stats") catch {};
                } else |_| {}
            };
            // stats at any level: only from tables whose level-60 numbers match what's shown
            if (contains(d_exact.items, "stats")) d_levels = tables.levelData(ar, bytes, d_found, ids.items);
            if (d_chars == null) d_error = "That doesn't look like a server exe this app can read.";
            note("{d} rows{s}", .{ cnt(d_chars), exactTag("stats") });
        },
        3 => {
            d_wengs = exe_data.decodeWEngines(api.gpa, bytes) catch null;
            note("{d} found", .{cnt(d_wengs)});
        },
        4 => {
            const ar = d_av_arena.?.allocator();
            d_skins = exe_data.decodeSkins(api.gpa, bytes) catch null; // older Remielle builds have none
            if (tables.skins(ar, bytes, d_found)) |ex| if (trustExact(exe_data.Skin, ex, d_skins)) if (api.gpa.dupe(exe_data.Skin, ex)) |copy| {
                if (d_skins) |old| api.gpa.free(old);
                d_skins = copy;
                d_exact.append(ar, "skins") catch {};
            } else |_| {};
            note("{d} found{s}", .{ cnt(d_skins), exactTag("skins") });
        },
        5 => {
            const ar = d_av_arena.?.allocator();
            d_cores = exe_data.decodeCores(api.gpa, bytes) catch null;
            if (tables.cores(ar, bytes, d_found)) |ex| if (trustExact(exe_data.Core, ex, d_cores)) if (api.gpa.dupe(exe_data.Core, ex)) |copy| {
                if (d_cores) |old| api.gpa.free(old);
                d_cores = copy;
                d_exact.append(ar, "cores") catch {};
            } else |_| {};
            note("{d} agents{s}", .{ cnt(d_cores) / 6, exactTag("cores") });
        },
        6 => {
            d_hadal = exe_data.decodeHadalDefaults(api.gpa, bytes) catch null;
            d_zone_ids = exe_data.decodeZoneIds(api.gpa, bytes) catch null;
            d_zone_entrance = tables.zoneEntrances(d_av_arena.?.allocator(), bytes, d_found);
            note("{d} built in, {d} zone ids", .{ cnt(d_hadal), cnt(d_zone_ids) });
        },
        7 => {
            d_avatars = exe_data.decodeAvatars(d_av_arena.?.allocator(), bytes) catch null;
            var n: usize = 0;
            if (d_avatars) |avs| for (avs) |av| {
                if (av.playable and av.key.len > 0) n += 1;
            };
            note("{d} playable", .{n});
        },
        8 => {
            // W-Engine names from the exe's own text (new W-Engines get their real name)
            var n: usize = 0;
            if (d_wengs) |ws| {
                const ar = d_av_arena.?.allocator();
                if (ar.alloc(?[]const u8, ws.len)) |names| {
                    for (ws, 0..) |w, k| {
                        var kb: [64]u8 = undefined;
                        names[k] = null;
                        if (exe_data.wengNameKey(&kb, w)) |key| if (exe_data.textFor(bytes, key)) |t| {
                            names[k] = ar.dupe(u8, t) catch null;
                            n += 1;
                        };
                    }
                    d_weng_text = names;
                } else |_| {}
            }
            note("{d} of them have a name", .{n});
        },
        9 => {
            // .zon fields this checker doesn't know yet, and endgame entrances it doesn't know
            if (ck.acc_arena == null) ck.loadAccepted();
            const ar = d_av_arena.?.allocator();
            d_new_fields = zon_check.newFields(ar, bytes) catch null;
            // the source's own list of .zon fields (exact), added to what the exe shows
            if (d_layout) |l| if (zon_check.newFieldsFromLayout(ar, l.zon)) |more| {
                var all: std.ArrayList(zon_check.NewField) = .empty;
                if (d_new_fields) |nf| all.appendSlice(ar, nf) catch {};
                for (more) |m| {
                    const dup = for (all.items) |x| {
                        if (std.mem.eql(u8, x.kind, m.kind) and std.mem.eql(u8, x.name, m.name)) break true;
                    } else false;
                    if (!dup) all.append(ar, m) catch {};
                }
                d_new_fields = all.items;
            } else |_| {};
            // newer fields this server can't do without (its own source lists them - not the built-in
            // copy, which may be newer than the exe - and the exe has the name)
            if (d_layout) |l| if (std.mem.eql(u8, l.from, "source folder") or std.mem.eql(u8, l.from, "saved copy")) {
                var req: std.ArrayList([]const u8) = .empty;
                for (std.enums.values(sch.Kind)) |k| for (sch.schemaOf(k)) |fd| {
                    const kind = @tagName(k);
                    if (!fd.newer or fd.default == null) continue;
                    const in_source = for (l.zon) |b| {
                        if (!std.mem.eql(u8, b.kind, kind)) continue;
                        break for (b.fields) |f| {
                            if (std.mem.eql(u8, f, fd.name)) break true;
                        } else false;
                    } else false;
                    const nm = std.fmt.allocPrint(ar, "\x00{s}\x00", .{fd.name}) catch continue;
                    if (in_source and std.mem.indexOf(u8, bytes, nm) != null)
                        req.append(ar, std.fmt.allocPrint(ar, "{s}.{s}", .{ kind, fd.name }) catch continue) catch {};
                };
                zon_check.required_newer = req.items;
            };
            if (std.mem.indexOf(u8, bytes, "\x00hadal_zone_stable\x00")) |at| {
                if (zon_check.identRun(ar, bytes, at + 1)) |run| {
                    var nu: std.ArrayList([]const u8) = .empty;
                    for (run) |n| if (exe_data.entranceValue(n) == null and (std.mem.startsWith(u8, n, "hadal_") or std.mem.startsWith(u8, n, "boss_"))) nu.append(ar, ar.dupe(u8, n) catch continue) catch {};
                    d_new_entrances = nu.items;
                } else |_| {}
            }
            if (d_new_fields) |nf| for (nf) |*f| {
                f.name = ar.dupe(u8, f.name) catch f.name;
                f.kind = ar.dupe(u8, f.kind) catch f.kind;
            };
            note("{d} new field{s}, {d} new mode{s}", .{ cnt(d_new_fields), if (cnt(d_new_fields) == 1) "" else "s", cnt(d_new_entrances), if (cnt(d_new_entrances) == 1) "" else "s" });
        },
        10 => {
            // who has Potential (and up to which level), by the names the .zon uses
            d_pots = exe_data.decodePotential(d_av_arena.?.allocator(), bytes) catch null;
            if (tables.potential(d_av_arena.?.allocator(), bytes, d_found)) |ex| if (trustExact(exe_data.Potential, ex, d_pots)) {
                d_pots = ex;
                d_exact.append(d_av_arena.?.allocator(), "potential") catch {};
            };
            if (d_pots) |ps| if (d_avatars) |avs| {
                var list: std.ArrayList(zon_check.Pot) = .empty;
                for (ps) |p| for (avs) |av| if (av.id == p.avatar) {
                    list.append(d_av_arena.?.allocator(), .{ .name = av.text orelse av.key, .max = p.max }) catch break;
                    break;
                };
                if (list.items.len > 0) zon_check.potentials = list.items;
            };
            note("{d} agents{s}", .{ cnt(d_pots), exactTag("potential") });
        },
        11 => {
            // Check file's name lists, adapted to this exe
            d_names = exe_data.decodeNames(api.gpa, bytes) catch null;
            if (d_names) |*n| {
                const na = n.arena.allocator();
                if (zon_check.adapt(na, @as(*const exe_data.Names, n), exe_data.Names.has, n.w_engines, n.discs, n.sections, n.avatars, d_for)) |l| {
                    var lists = l;
                    // Characters: every playable row of the exe's own character table, named the way
                    // the server names them (the exe's text, else the text key). Learned ones are
                    // kept, so they're in the fallback when an exe can't be read.
                    // 1. the exact table (the layout from the source folder / saved / built in)
                    var from_exe: std.ArrayList([]const u8) = .empty;
                    if (tables.characterNames(na, bytes, d_found)) |names| {
                        for (names) |x| from_exe.append(na, na.dupe(u8, x) catch continue) catch {};
                        d_chars_from = "exe table";
                    }
                    // 2. found by its shape
                    if (from_exe.items.len < 20) {
                        from_exe.clearRetainingCapacity();
                        if (d_avatars) |avs| for (avs) |av| if (av.playable and av.key.len > 0) {
                            from_exe.append(na, na.dupe(u8, av.text orelse av.key) catch continue) catch {};
                        };
                        d_chars_from = "exe (found by shape)";
                    }
                    if (from_exe.items.len >= 20) {
                        lists.characters = from_exe.items;
                        saveKnownCharacters(na, from_exe.items);
                    } else {
                        // 3. built-in + learned
                        // fallback: built-in + learned, the ones this exe still has
                        var fb: std.ArrayList([]const u8) = .empty;
                        for (lists.characters) |x| fb.append(na, x) catch {};
                        for (loadKnownCharacters(na)) |x| if (!zon_check.strIn(fb.items, x) and n.has(x)) fb.append(na, x) catch {};
                        lists.characters = fb.items;
                        d_chars_from = "fallback";
                    }
                    zon_check.lists = lists;
                } else |_| {}
            }
            note("{s} (characters from the {s})", .{ if (d_names != null) "done" else "names not found", if (std.mem.eql(u8, d_chars_from, "fallback")) "built-in + learned list" else d_chars_from });
            scanEnd();
        },
        else => scanEnd(),
    }
}

/// Reads the exe (all steps at once; the loading screen does them one at a time).
pub fn loadData() void {
    if (scan_at >= scan_total) scanBegin();
    while (scan_at < scan_total) scanNext();
}

/// GET /api/scan: one step of the start-up scan.
pub fn scanApi() !api.Response {
    const step = if (scan_at >= scan_total) 0 else scan_at;
    scanNext();
    const done = scan_at >= scan_total;
    return api.json(.{
        .step = step,
        .total = scan_total,
        .label = scan_labels[step],
        .note = scan_note,
        .next = if (done) "" else scan_labels[scan_at],
        .done = done,
        .fresh = scan_fresh,
        .exe = gm.exe_abs != null,
        .error_message = d_error,
    });
}

/// Forms are their own ids in the skin table: Aria 1501 (+1502), Sunbringer 1601 (+1602, 1603, 1606)
pub fn skinOwner(id: u32) u32 {
    return switch (id) {
        1502 => 1501,
        1602, 1603, 1606 => 1601,
        else => id,
    };
}

/// A playable agent's name from the exe's avatar table (its name text, else its code name).
pub fn agentName(a: std.mem.Allocator, id: u32) ?[]const u8 {
    const avs = d_avatars orelse return null;
    for (avs) |av| if (av.id == id and av.playable and av.key.len > 0) {
        if (av.text) |t| return t;
        const cd = a.dupe(u8, av.code) catch return null;
        if (cd.len > 0) cd[0] = std.ascii.toUpper(cd[0]);
        return cd;
    };
    return null;
}

pub fn charName(id: u32) ?[]const u8 {
    inline for (char_names) |c| if (c.id == id) return c.name;
    return null;
}
pub fn wengName(id: u32) ?[]const u8 {
    inline for (weng_names) |w| if (w.id == id) return w.name;
    return null;
}

pub const CharOut = struct { id: u32, name: []const u8, skins: []const u32, hp: u32, atk: u32, def: u32, impact: u32, crit_rate: f64, crit_dmg: f64, anomaly_mastery: u32, anomaly_proficiency: u32, energy_regen: ?f64 };
pub const AgentStats = struct { hp: u32, atk: u32, def: u32, impact: u32, crit_rate: f64, crit_dmg: f64, anomaly_mastery: u32, anomaly_proficiency: u32, energy_regen: ?f64 };
pub const AgentOut = struct { id: u32, key: []const u8, name: []const u8, zon: []const u8, known: bool, skins: []const u32, core: []const [4]u32, stats: ?AgentStats, potential: u32 };
pub const WengOut = struct { id: u32, name: []const u8, known: bool, rank: []const u8, base_stat: []const u8, base: u32, adv_stat: []const u8, adv: f64, adv_pct: bool, owner: u32, exe_name: []const u8 };

/// Game data's Level control: only when this exe's own tables were read exactly
/// (the old reading has nothing for other levels).
pub var d_levels: ?tables.LevelData = null;

fn levelsOut(a: std.mem.Allocator) tables.LevelData {
    _ = a;
    return d_levels orelse .{};
}

const TableOut = struct { name: []const u8, found: bool, rows: u32, how: []const u8, findable: bool };
const LayoutOut = struct { from: []const u8, source_bad: bool, mismatch: []const []const u8, exact: []const []const u8, tables: []const TableOut };

fn layoutOut(a: std.mem.Allocator) LayoutOut {
    var ts: std.ArrayList(TableOut) = .empty;
    if (d_layout) |l| for (l.tables) |t| {
        const f = tables.get(d_found, t.name);
        ts.append(a, .{ .name = t.name, .found = f != null, .rows = if (f) |x| x.count else 0, .how = if (f) |x| @tagName(x.how) else "", .findable = t.fields.len >= 2 }) catch {};
    };
    return .{ .from = if (d_layout) |l| l.from else "", .source_bad = d_source_bad, .mismatch = d_mismatch, .exact = d_exact.items, .tables = ts.items };
}

pub fn dataApi() !api.Response {
    var arena = std.heap.ArenaAllocator.init(api.gpa);
    defer arena.deinit();
    const a = arena.allocator();
    loadData();
    var chars: std.ArrayList(CharOut) = .empty;
    if (d_chars) |list| for (list) |c| {
        // known name, else the exe's own name for a playable agent (new characters); NPC / trial rows are skipped
        const name = charName(c.id) orelse agentName(a, c.id) orelse continue;
        var sk: std.ArrayList(u32) = .empty;
        if (d_skins) |ks| for (ks) |k| if (skinOwner(k.owner) == c.id) try sk.append(a, k.id);
        try chars.append(a, .{
            .id = c.id, .name = name, .skins = sk.items, .hp = c.hp, .atk = c.atk, .def = c.def, .impact = c.impact,
            .crit_rate = @as(f64, @floatFromInt(c.crit_rate)) / 100, .crit_dmg = @as(f64, @floatFromInt(c.crit_dmg)) / 100,
            .anomaly_mastery = c.anomaly_mastery, .anomaly_proficiency = c.anomaly_proficiency,
            .energy_regen = if (c.isRupture()) null else @as(f64, @floatFromInt(c.energy_regen)) / 100,
        });
    };
    var wengs: std.ArrayList(WengOut) = .empty;
    if (d_wengs) |list| for (list, 0..) |w, wi| {
        const exe_name: ?[]const u8 = if (d_weng_text) |t| (if (wi < t.len) t[wi] else null) else null;
        const info = exe_data.statName(w.adv_stat);
        const rank: []const u8 = switch (w.rarity()) {
            'S' => "S",
            'A' => "A",
            'B' => "B",
            else => "?",
        };
        try wengs.append(a, .{
            .id = w.id, .name = wengName(w.id) orelse exe_name orelse try std.fmt.allocPrint(a, "W-Engine {d}", .{w.id}), .known = wengName(w.id) != null, .owner = w.owner, .exe_name = exe_name orelse "",
            .rank = rank, .base_stat = exe_data.statName(w.base_stat).name, .base = w.base, .adv_stat = info.name,
            .adv = if (info.pct) @as(f64, @floatFromInt(w.adv)) / 100 else @floatFromInt(w.adv), .adv_pct = info.pct,
        });
    };
    // every playable agent in the exe, with what the site needs to show one it doesn't know yet
    var agents: std.ArrayList(AgentOut) = .empty;
    if (d_avatars) |avs| for (avs) |av| {
        if (!av.playable or av.key.len == 0) continue;
        const st = if (d_chars) |list| exe_data.find(list, av.id) else null;
        var sk: std.ArrayList(u32) = .empty;
        if (d_skins) |ks| for (ks) |k| if (skinOwner(k.owner) == av.id) try sk.append(a, k.id);
        var core: std.ArrayList([4]u32) = .empty;
        if (d_cores) |cs| for (cs) |c| if (c.id == av.id) try core.append(a, .{ c.stat1, c.val1, c.stat2, c.val2 });
        const nice: []const u8 = av.text orelse blk: {
            const cd = try a.dupe(u8, av.code);
            if (cd.len > 0) cd[0] = std.ascii.toUpper(cd[0]);
            break :blk cd;
        };
        try agents.append(a, .{
            .id = av.id, .key = av.key, .name = nice, .zon = av.text orelse av.key, .known = charName(av.id) != null,
            .skins = sk.items, .core = core.items, .potential = blk: {
                if (d_pots) |ps| for (ps) |p| if (p.avatar == av.id) break :blk p.max;
                break :blk 0;
            },
            .stats = if (st) |c| .{ .hp = c.hp, .atk = c.atk, .def = c.def, .impact = c.impact, .crit_rate = @as(f64, @floatFromInt(c.crit_rate)) / 100, .crit_dmg = @as(f64, @floatFromInt(c.crit_dmg)) / 100, .anomaly_mastery = c.anomaly_mastery, .anomaly_proficiency = c.anomaly_proficiency, .energy_regen = if (c.isRupture()) null else @as(f64, @floatFromInt(c.energy_regen)) / 100 } else null,
        });
    };
    return api.json(.{ .exe = d_for, .error_message = d_error, .has_skins = d_skins != null, .characters = chars.items, .wengines = wengs.items, .agents = agents.items, .new_fields = d_new_fields orelse &[_]zon_check.NewField{}, .new_entrances = d_new_entrances orelse &[_][]const u8{}, .layout = layoutOut(a), .levels = levelsOut(a) });
}

// ---------------------------------------------------------------- Endgame (Deadly Assault, Shiyu Defense)
// Which battle zone each entrance opens lives in the server's config, remielle.zon next to
// remielle.exe (`.hadal = .{ .zones = .{ .{ .entrance = .x, .id = n }, ... } }`). Without it the
// server uses its built-in list, which can point at zones a newer exe no longer has.

/// GET /api/lookup: everything a .zon can name, read from the server exe, for the Look up tab:
/// characters (as the server spells them, with their id), W-Engines, disc sets, spawn places and
/// Deadly Assault zones (normal / adversity, in this exe or not).
pub fn lookupApi() !api.Response {
    var arena = std.heap.ArenaAllocator.init(api.gpa);
    defer arena.deinit();
    const a = arena.allocator();
    loadData();
    const Char = struct { name: []const u8, id: u32 };
    var chars: std.ArrayList(Char) = .empty;
    for (zon_check.lists.characters) |n| {
        var id: u32 = 0;
        if (d_avatars) |avs| for (avs) |av| if (std.mem.eql(u8, av.text orelse av.key, n)) {
            id = av.id;
            break;
        };
        try chars.append(a, .{ .name = n, .id = id });
    }
    const Zone = struct { id: u32, kind: []const u8 };
    var zones: std.ArrayList(Zone) = .empty;
    if (d_zone_entrance) |zs| for (zs) |z| {
        const k: []const u8 = switch (z.entrance) {
            9...12 => "normal",
            16...19 => "adversity",
            else => continue,
        };
        try zones.append(a, .{ .id = z.id, .kind = k });
    };
    return api.json(.{
        .exe = gm.exe_abs != null,
        .characters = chars.items,
        .w_engines = zon_check.lists.w_engines,
        .discs = zon_check.lists.discs,
        .sections = zon_check.lists.sections,
        .zones = zones.items,
        .from = zon_check.lists.source,
        .chars_from = d_chars_from,
    });
}
