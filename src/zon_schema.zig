//! The .zon format the checker knows (fields per block, allowed values), names the server
//! renamed, and finding fields a newer server exe has that this list doesn't.

const std = @import("std");
const Ast = std.zig.Ast;
const Zoir = std.zig.Zoir;
const names = @import("data_server_names.zon");
const zc = @import("zon_check.zig");
const sch = @import("zon_schema.zig");
const chk = @import("zon_checker.zig");
const rep = @import("zon_repair.zig");

pub const Kind = enum { root, role, time, main_city, avatar, weapon, awake, equipment, disc, disc_id, main_prop, subs, sub };
/// What a field's value has to be. `block` = a .{ ... } struct (its fields are in `child`).
pub const Ty = enum { block, int, str, bool_, enum_, list_of_blocks, list_of_bools, any };
pub const FieldDef = struct {
    name: []const u8,
    child: ?Kind = null,
    list: bool = false,
    default: ?[]const u8 = null,
    ty: Ty = .block,
    nullable: bool = false,
    values: ?[]const []const u8 = null,
    /// newer Remielle fields: files made before them don't have them, so no notice when missing
    newer: bool = false,
};

// Allowed enum values, read from remielle.exe.
pub const days = [_][]const u8{ "sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday" };
pub const periods = [_][]const u8{ "morning", "afternoon", "evening", "night" };
pub const weapon_status = [_][]const u8{ "locked", "unlocked_disabled", "unlocked_enabled" };
pub const rarities = [_][]const u8{ "s", "a", "b" };
/// A character's name as people say it. The server names a character by the exe's text for it,
/// and when the exe has none, by the text key itself (Avatar_Female_Size03_Kafka_En): that is
/// "Kafka". Anything else comes back as it is.
pub fn readable(name: []const u8) []const u8 {
    const pre = [_][]const u8{ "Avatar_Female_Size", "Avatar_Male_Size" };
    for (pre) |p| {
        if (!std.mem.startsWith(u8, name, p) or !std.mem.endsWith(u8, name, "_En")) continue;
        const rest = name[p.len .. name.len - 3]; // "03_Kafka"
        const us = std.mem.indexOfScalar(u8, rest, '_') orelse continue;
        if (us + 1 >= rest.len) continue;
        return rest[us + 1 ..];
    }
    return name;
}

/// Text with every character key in it (Avatar_..._En) said readably ("Kafka"; underscores
/// in a name become spaces).
pub fn readableText(a: std.mem.Allocator, text: []const u8) ![]const u8 {
    if (std.mem.indexOf(u8, text, "Avatar_") == null) return text;
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i < text.len) {
        if (std.mem.startsWith(u8, text[i..], "Avatar_")) {
            var j = i;
            while (j < text.len and (std.ascii.isAlphanumeric(text[j]) or text[j] == '_')) j += 1;
            const r = readable(text[i..j]);
            if (r.len != j - i) {
                for (r) |ch| try out.append(a, if (ch == '_') ' ' else ch);
                i = j;
                continue;
            }
        }
        try out.append(a, text[i]);
        i += 1;
    }
    return out.items;
}

/// The same character under the spelling `list` uses ("Kafka" <-> Avatar_Female_Size03_Kafka_En),
/// whichever way the server exe names it now; null when there's none.
pub fn sameCharacter(list: []const []const u8, name: []const u8) ?[]const u8 {
    const want = readable(name);
    for (list) |n| if (!std.mem.eql(u8, n, name) and std.ascii.eqlIgnoreCase(readable(n), want)) return n;
    return null;
}

/// Names a newer remielle.exe changed (old -> new). Saves made before keep the old ones,
/// which the new server rejects; Fix renames them. (Characters named by a text key are found
/// by sameCharacter instead, from the exe's own list.)
pub const renames = [_]struct { old: []const u8, new: []const u8 }{
    .{ .old = "Elegy of the Spider Molt", .new = "Requiem Araneae" },
    .{ .old = "Starflow Spectrum", .new = "Iridescent Starsong" },
    .{ .old = "Crimson Wing Nocturne", .new = "Bloodwing Nocturne" },
    .{ .old = "Rank Stele", .new = "Monument of the Star" },
};

/// The new name for an old one; disc pieces keep their "[n]" (always written " [n]" now).
pub fn renamedTo(a: std.mem.Allocator, name: []const u8) !?[]const u8 {
    for (renames) |r| {
        if (std.mem.eql(u8, name, r.old)) return r.new;
        if (std.mem.startsWith(u8, name, r.old)) {
            const rest = std.mem.trimStart(u8, name[r.old.len..], " ");
            if (rest.len == 3 and rest[0] == '[' and rest[2] == ']') return try std.fmt.allocPrint(a, "{s} {s}", .{ r.new, rest });
        }
    }
    return null;
}

/// Form names per character, from remielle.exe's text (AvatarForm_Sunbringer_1-3,
/// AvatarVersion_Aria_01-02). Robin has forms too, but their names are temporary - not checked.
pub const forms = [_]struct { who: []const u8, names: []const []const u8 }{
    .{ .who = "Sunbringer", .names = &.{ "Eldreda", "Lindverne", "Dracaene" } },
    .{ .who = "Aria", .names = &.{ "Idol Projection", "Construct" } },
};
pub const forms_unchecked = [_][]const u8{"Avatar_Female_Size02_Robin_En"};
/// remielle.exe stops with "too many ... encountered, the limit is 123" when a count reaches 123.
pub const server_limit = 123;

/// The file's shape, taken from the game's own player file.
pub fn schemaOf(kind: Kind) []const FieldDef {
    return switch (kind) {
        .root => &.{
            .{ .name = "role", .child = .role },
            .{ .name = "main_city", .child = .main_city },
            .{ .name = "time", .child = .time },
            .{ .name = "avatars", .child = .avatar, .list = true, .ty = .list_of_blocks },
            .{ .name = "weapons_undressed", .child = .weapon, .list = true, .default = ".{}", .ty = .list_of_blocks },
            .{ .name = "equipment_undressed", .child = .disc, .list = true, .default = ".{}", .ty = .list_of_blocks },
            // key and mouse bindings (newer Remielle); its contents are left to the server
            .{ .name = "keymap", .ty = .any, .newer = true },
        },
        .role => &.{ .{ .name = "avatar", .ty = .str }, .{ .name = "control_avatar", .ty = .str }, .{ .name = "control_guise_avatar", .ty = .str } },
        .time => &.{ .{ .name = "day", .ty = .enum_, .values = &days }, .{ .name = "period", .ty = .enum_, .values = &periods } },
        .main_city => &.{.{ .name = "section", .ty = .str }},
        .avatar => &.{
            .{ .name = "name", .ty = .str },
            .{ .name = "level", .default = "60", .ty = .int },
            .{ .name = "rank", .default = "6", .ty = .int },
            .{ .name = "favorite", .default = "false", .ty = .bool_ },
            .{ .name = "unlocked_mindscape", .default = "0", .ty = .int },
            .{ .name = "mindscape_tab_state", .default = ".{ false, false, false, false, false, false }", .ty = .list_of_bools },
            .{ .name = "show_weapon_status", .default = ".locked", .ty = .enum_, .values = &weapon_status },
            .{ .name = "weapon", .child = .weapon, .default = "null", .nullable = true },
            .{ .name = "equipment", .child = .equipment, .default = ".{ .@\"1\" = null, .@\"2\" = null, .@\"3\" = null, .@\"4\" = null, .@\"5\" = null, .@\"6\" = null }" },
            .{ .name = "awake", .child = .awake, .default = ".{ .level = 0, .enabled = false }" },
            .{ .name = "skin_id", .default = "0", .ty = .int, .newer = true },
            // which form, as text: .form = "Eldreda" (null = none)
            .{ .name = "form", .default = "null", .ty = .str, .nullable = true, .newer = true },
        },
        .weapon => &.{ .{ .name = "name", .ty = .str }, .{ .name = "refine", .default = "1", .ty = .int } },
        .awake => &.{ .{ .name = "level", .default = "0", .ty = .int }, .{ .name = "enabled", .default = "false", .ty = .bool_ } },
        .equipment => &.{
            .{ .name = "1", .child = .disc, .nullable = true }, .{ .name = "2", .child = .disc, .nullable = true }, .{ .name = "3", .child = .disc, .nullable = true },
            .{ .name = "4", .child = .disc, .nullable = true }, .{ .name = "5", .child = .disc, .nullable = true }, .{ .name = "6", .child = .disc, .nullable = true },
        },
        .disc => &.{
            .{ .name = "id", .child = .disc_id },
            .{ .name = "main_property", .child = .main_prop },
            .{ .name = "sub_properties", .child = .subs, .default = ".{ .@\"1\" = null, .@\"2\" = null, .@\"3\" = null, .@\"4\" = null }" },
        },
        .disc_id => &.{ .{ .name = "name", .ty = .str }, .{ .name = "rarity", .default = ".s", .ty = .enum_, .values = &rarities } },
        .main_prop => &.{.{ .name = "key", .ty = .str }},
        .subs => &.{ .{ .name = "1", .child = .sub, .nullable = true }, .{ .name = "2", .child = .sub, .nullable = true }, .{ .name = "3", .child = .sub, .nullable = true }, .{ .name = "4", .child = .sub, .nullable = true } },
        .sub => &.{ .{ .name = "key", .ty = .str }, .{ .name = "+", .default = "0", .ty = .int } },
    };
}

/// A field name as written in the file: plain identifiers as-is, others as @"...".
pub fn fieldText(a: std.mem.Allocator, name: []const u8) ![]const u8 {
    const plain = name.len > 0 and (std.ascii.isAlphabetic(name[0]) or name[0] == '_') and for (name) |ch| {
        if (!(std.ascii.isAlphanumeric(ch) or ch == '_')) break false;
    } else true;
    return if (plain) a.dupe(u8, name) else std.fmt.allocPrint(a, "@\"{s}\"", .{name});
}

pub fn editDistance(x: []const u8, y: []const u8) usize {
    if (x.len > 40 or y.len > 40) return 99;
    var prev: [41]usize = undefined;
    var cur: [41]usize = undefined;
    for (0..y.len + 1) |j| prev[j] = j;
    for (x, 0..) |cx, i| {
        cur[0] = i + 1;
        for (y, 0..) |cy, j| {
            const sub = prev[j] + @intFromBool(std.ascii.toLower(cx) != std.ascii.toLower(cy));
            cur[j + 1] = @min(sub, @min(prev[j + 1] + 1, cur[j] + 1));
        }
        @memcpy(prev[0 .. y.len + 1], cur[0 .. y.len + 1]);
    }
    return prev[y.len];
}

/// Like `closest`, but never a field the block already has (renaming to it would duplicate it).
pub fn closestFree(sc: []const FieldDef, name: []const u8, have: []const Zoir.NullTerminatedString, zoir: *const Zoir) ?[]const u8 {
    var best: ?[]const u8 = null;
    var bd: usize = 99;
    outer: for (sc) |fd| {
        for (have) |h| if (std.mem.eql(u8, h.get(zoir), fd.name)) continue :outer;
        const d = editDistance(name, fd.name);
        if (d < bd) {
            bd = d;
            best = fd.name;
        }
    }
    const limit = @max(@as(usize, 2), name.len / 3);
    return if (bd <= limit) best else null;
}

/// The supported field closest to a misspelled one (a few letters off at most).
pub fn closest(sc: []const FieldDef, name: []const u8) ?[]const u8 {
    var best: ?[]const u8 = null;
    var bd: usize = 99;
    for (sc) |fd| {
        const d = editDistance(name, fd.name);
        if (d < bd) {
            bd = d;
            best = fd.name;
        }
    }
    const limit = @max(@as(usize, 2), name.len / 3);
    return if (bd <= limit) best else null;
}

/// The tab state for Mindscape m written on one line: .{ true, false, ... }
pub fn tabsInline(a: std.mem.Allocator, m: u8) ![]const u8 {
    const t6 = tabState(m);
    var out: std.ArrayList(u8) = .empty;
    try out.appendSlice(a, ".{ ");
    for (t6, 0..) |v, i| {
        if (i > 0) try out.appendSlice(a, ", ");
        try out.appendSlice(a, if (v) "true" else "false");
    }
    try out.appendSlice(a, " }");
    return out.items;
}

/// Each character's block in a player file, by name: from its ".{" line to its "}," line, exactly as written.
pub fn characterBlocks(a: std.mem.Allocator, src: []const u8) !std.StringHashMapUnmanaged([]const u8) {
    var out: std.StringHashMapUnmanaged([]const u8) = .empty;
    var lines: std.ArrayList([]const u8) = .empty;
    var it = std.mem.splitScalar(u8, src, '\n');
    while (it.next()) |l| try lines.append(a, std.mem.trimEnd(u8, l, "\r"));
    var i: usize = 0;
    while (i + 1 < lines.items.len) : (i += 1) {
        const open = lines.items[i];
        if (!std.mem.eql(u8, std.mem.trim(u8, open, " "), ".{")) continue;
        const nm_line = std.mem.trim(u8, lines.items[i + 1], " ");
        if (!std.mem.startsWith(u8, nm_line, ".name = \"") or !std.mem.endsWith(u8, nm_line, "\",")) continue;
        const name = nm_line[".name = \"".len .. nm_line.len - 2];
        // the block ends at the next "}," with the same indent as its ".{"
        const ind = rep.indentOf(open);
        var j = i + 1;
        while (j < lines.items.len) : (j += 1) {
            const l = lines.items[j];
            if (rep.indentOf(l) == ind and std.mem.startsWith(u8, std.mem.trim(u8, l, " "), "}")) break;
        }
        if (j >= lines.items.len) continue;
        if (rep.indentOf(lines.items[i + 1]) != ind + 4) continue;
        const text = try std.mem.join(a, "\n", lines.items[i .. j + 1]);
        const last = std.mem.trimEnd(u8, text, " ");
        const fixed = if (last[last.len - 1] == ',') text else try std.fmt.allocPrint(a, "{s},", .{text});
        if (!out.contains(name)) try out.put(a, name, fixed);
        i = j;
    }
    return out;
}

/// A new character block with the game's defaults: level 60, rank 6, M0, nothing equipped.
pub fn defaultCharacterBlock(a: std.mem.Allocator, name: []const u8) ![]const u8 {
    return std.fmt.allocPrint(a,
        \\        .{{
        \\            .name = "{s}",
        \\            .level = 60,
        \\            .rank = 6,
        \\            .favorite = false,
        \\            .unlocked_mindscape = 0,
        \\            .mindscape_tab_state = .{{
        \\                false,
        \\                false,
        \\                false,
        \\                false,
        \\                false,
        \\                false,
        \\            }},
        \\            .show_weapon_status = .locked,
        \\            .weapon = null,
        \\            .equipment = .{{
        \\                .@"1" = null,
        \\                .@"2" = null,
        \\                .@"3" = null,
        \\                .@"4" = null,
        \\                .@"5" = null,
        \\                .@"6" = null,
        \\            }},
        \\            .awake = .{{ .level = 0, .enabled = false }},
        \\        }},
    , .{name});
}

/// Tab state the server expects for Mindscape m: M1-3 fill the first three, M4-6 clear those and fill the last three.
pub fn tabState(m: u8) [6]bool {
    var st: [6]bool = @splat(false);
    for (0..6) |k| st[k] = if (m <= 3) k < m else (k >= 3 and k < m);
    return st;
}

// ---------------- new fields in a newer Remielle ----------------

/// A field name the exe's .zon reader knows that this checker doesn't (yet).
pub const NewField = struct { kind: []const u8, name: []const u8 };

pub fn isIdent(s: []const u8) bool {
    if (s.len < 2 or s.len > 40 or !std.ascii.isLower(s[0])) return false;
    for (s) |ch| if (!(std.ascii.isLower(ch) or std.ascii.isDigit(ch) or ch == '_')) return false;
    return true;
}

/// The names in a run of NUL-separated identifiers around `at` (where a known name starts).
pub fn identRun(a: std.mem.Allocator, bytes: []const u8, at: usize) ![]const []const u8 {
    var s = at;
    // walk back over whole identifiers
    while (s > 1 and bytes[s - 1] == 0) {
        var p = s - 1;
        while (p > 0 and bytes[p - 1] != 0) p -= 1;
        if (!isIdent(bytes[p .. s - 1])) break;
        s = p;
    }
    var out: std.ArrayList([]const u8) = .empty;
    var i = s;
    while (i < bytes.len) {
        const e = std.mem.indexOfScalarPos(u8, bytes, i, 0) orelse break;
        if (!isIdent(bytes[i..e])) break;
        try out.append(a, bytes[i..e]);
        i = e + 1;
    }
    return out.items;
}

/// Field names the exe's .zon reader has next to ones this checker knows, that the checker
/// doesn't know: the exe keeps each struct's field names together, one after another.
pub fn newFields(a: std.mem.Allocator, bytes: []const u8) ![]NewField {
    var out: std.ArrayList(NewField) = .empty;
    for (std.enums.values(Kind)) |kind| {
        const sc = schemaOf(kind);
        if (sc.len < 2) continue;
        var seen_runs: std.ArrayList(usize) = .empty;
        for (sc) |f| {
            const pat = try std.mem.concat(a, u8, &.{ "\x00", f.name, "\x00" });
            var pos: usize = 0;
            while (std.mem.indexOfPos(u8, bytes, pos, pat)) |at| : (pos = at + 1) {
                const run = try identRun(a, bytes, at + 1);
                if (run.len < 2 or run.len > 60) continue;
                const start = @intFromPtr(run[0].ptr);
                if (std.mem.indexOfScalar(usize, seen_runs.items, start) != null) continue;
                try seen_runs.append(a, start);
                var known: usize = 0;
                for (run) |n| for (sc) |g| if (std.mem.eql(u8, g.name, n)) {
                    known += 1;
                    break;
                };
                // a run of this struct's names: most of it known, at least 2 of them
                if (known < 2 or known * 2 < run.len) continue;
                for (run) |n| {
                    const is_known = for (sc) |g| {
                        if (std.mem.eql(u8, g.name, n)) break true;
                    } else false;
                    if (is_known) continue;
                    const key = try std.fmt.allocPrint(a, "{s}.{s}", .{ @tagName(kind), n });
                    const acc = for (zc.accepted) |x| {
                        if (std.mem.eql(u8, x, key)) break true;
                    } else false;
                    if (acc) continue;
                    const dup = for (out.items) |x| {
                        if (std.mem.eql(u8, x.name, n) and std.mem.eql(u8, x.kind, @tagName(kind))) break true;
                    } else false;
                    if (!dup) try out.append(a, .{ .kind = @tagName(kind), .name = n });
                }
            }
        }
    }
    return out.items;
}

/// Field names the server's source lists for a block (tables.Layout.zon) that this checker
/// doesn't know, minus the ones the owner accepted.
pub fn newFieldsFromLayout(a: std.mem.Allocator, blocks: anytype) ![]NewField {
    var out: std.ArrayList(NewField) = .empty;
    for (blocks) |b| {
        const kind = std.meta.stringToEnum(Kind, b.kind) orelse continue;
        const sc = schemaOf(kind);
        for (b.fields) |n| {
            const known = for (sc) |g| {
                if (std.mem.eql(u8, g.name, n)) break true;
            } else false;
            if (known) continue;
            const key = try std.fmt.allocPrint(a, "{s}.{s}", .{ b.kind, n });
            const acc = for (zc.accepted) |x| {
                if (std.mem.eql(u8, x, key)) break true;
            } else false;
            if (!acc) try out.append(a, .{ .kind = try a.dupe(u8, b.kind), .name = try a.dupe(u8, n) });
        }
    }
    return out.items;
}
