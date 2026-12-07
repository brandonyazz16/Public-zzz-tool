//! Checks a whole Remielle player .zon the way the server does before packing.
//!
//! 1. Syntax: Zig's own .zon parser (std.zig.Ast in .zon mode) - the same parser
//!    family Remielle uses, so messages and line:column match the server.
//!    For a missing `},` it also finds the real cause further up the file.
//! 2. Rules: names checked against the server's lists, refine, Mindscape tab
//!    state, rank/level, disc slots and main stats, substats, Potential.
//!
//! Every problem can carry a Fix that edits the text; fixes are re-checked.

const std = @import("std");
const Ast = std.zig.Ast;
const Zoir = std.zig.Zoir;
const names = @import("data_server_names.zon");
const sch = @import("zon_schema.zig");
const chk = @import("zon_checker.zig");
const rep = @import("zon_repair.zig");
/// skin ids per character, from remielle.exe's skin table
pub const SkinEntry = struct { name: []const u8, skins: []const u32 };
pub const skins_data: []const SkinEntry = @import("data_skins.zon");

pub const Severity = enum { err, check };

pub const Fix = union(enum) {
    /// insert a line "<ind spaces>}," before `line`
    brace: struct { line: u32, ind: u32 },
    /// insert "," at line:col
    comma: struct { line: u32, col: u32 },
    /// delete `line` (a stray closing brace or a stray ".{")
    delete_line: struct { line: u32 },
    /// insert a line "<ind spaces>.{" before `line`
    open_brace: struct { line: u32, ind: u32 },
    /// append " .{" to the end of `line` (a "= " that lost its ".{")
    append_open: struct { line: u32 },
    /// rename a field on `line`: ".from =" -> ".to ="
    rename_field: struct { line: u32, from: []const u8, to: []const u8 },
    /// insert `text` (a whole line, indent included) before `line`
    insert_line: struct { line: u32, text: []const u8 },
    /// replace the first `from` on `line` with `to` (used for enum values like .locked)
    replace_text: struct { line: u32, from: []const u8, to: []const u8 },
    /// replace the first "from" string on `line` with "to"
    rename: struct { line: u32, from: []const u8, to: []const u8 },
    /// clamp the number after `.refine = ` on `line` to 1..5
    refine: struct { line: u32 },
    /// clamp the number after `.@"+" = ` on `line` to 0..5
    plus: struct { line: u32 },
    /// set `.rank = 6` on `line`
    rank6: struct { line: u32 },
    /// insert `.@"k" = null,` before `line` (a closing brace), indented one level deeper
    add_null: struct { line: u32, k: u8 },
    /// rewrite the 6 tab-state lines after `line` for Mindscape m
    tabs: struct { line: u32, m: u8 },
    /// replace lines first..last (inclusive) with `text` (may be empty = delete them; may hold several lines)
    replace_range: struct { first: u32, last: u32, text: []const u8 },
    /// several edits at once (applied from the bottom of the file up, so line numbers stay right)
    multi: []const Fix,

    pub fn label(f: Fix) []const u8 {
        return switch (f) {
            .brace => "Add the missing },",
            .comma => "Add the comma",
            .delete_line => "Remove the extra line",
            .open_brace => "Add the missing .{",
            .append_open => "Add the missing .{",
            .rename_field => "Fix the field name",
            .insert_line => "Add the missing field",
            .replace_text => "Fix the value",
            .rename => "Fix the spelling",
            .refine => "Clamp to 1-5",
            .plus => "Clamp to 0-5",
            .rank6 => "Set rank 6",
            .add_null => "Add null",
            .tabs => "Fix tab state",
            .replace_range => "Fix",
            .multi => "Fix",
        };
    }
};

/// One option in a pick list (when there is more than one valid answer).
pub const Choice = struct { label: []const u8, fix: Fix };

pub const Problem = struct {
    sev: Severity,
    line: u32, // 1-based
    col: u32, // 1-based
    msg: []const u8,
    /// applied by the Fix button and by Fix all
    fix: ?Fix = null,
    /// other valid answers to pick from (the app shows a list)
    choices: []const Choice = &.{},
    /// label for the Fix button (defaults to fix.label())
    fix_label: ?[]const u8 = null,
    /// only applied when you click it (never by Fix all): removals and additions of whole blocks
    manual: bool = false,
    /// an error that doesn't hide the other checks (a missing field the server needs: adding it
    /// can't cause knock-on errors)
    soft: bool = false,
    /// a field this checker doesn't know ("role.keymap"): the app asks whether it belongs
    ask: ?[]const u8 = null,

    pub fn label(p: Problem) []const u8 {
        return p.fix_label orelse if (p.fix) |f| f.label() else "";
    }
};

pub const Report = struct {
    arena: std.heap.ArenaAllocator,
    problems: []Problem,

    pub fn deinit(r: *Report) void {
        r.arena.deinit();
    }
    pub fn errorCount(r: Report) usize {
        var n: usize = 0;
        for (r.problems) |p| n += @intFromBool(p.sev == .err);
        return n;
    }
};

pub fn inList(comptime list: anytype, s: []const u8) bool {
    inline for (list) |x| if (std.mem.eql(u8, x, s)) return true;
    return false;
}

pub const main_by_slot = [6][]const []const u8{
    &.{"HP"},
    &.{"ATK"},
    &.{"DEF"},
    &.{ "Percent HP", "Percent ATK", "Percent DEF", "CRIT Rate", "CRIT DMG", "Anomaly Proficiency" },
    &.{ "Percent HP", "Percent ATK", "Percent DEF", "PEN Ratio", "Physical DMG Bonus", "Fire DMG Bonus", "Ice DMG Bonus", "Electric DMG Bonus", "Ether DMG Bonus", "Wind DMG Bonus" },
    &.{ "Percent HP", "Percent ATK", "Percent DEF", "Anomaly Mastery", "Impact", "Energy Regen" },
};
pub const sub_keys = [_][]const u8{ "HP", "ATK", "DEF", "Percent HP", "Percent ATK", "Percent DEF", "CRIT Rate", "CRIT DMG", "PEN", "Anomaly Proficiency" };

/// A comptime tuple of strings (from a .zon data file) as a slice.
pub fn toSlice(comptime t: anytype) []const []const u8 {
    comptime {
        var arr: [t.len][]const u8 = undefined;
        for (t, 0..) |x, i| arr[i] = x;
        const fin = arr;
        return &fin;
    }
}
/// The name lists a file is checked against. Built in (from the remielle.exe the app was made
/// with), or adapted to the user's own remielle.exe with `adapt`: names that exe no longer has
/// are dropped, names it has that aren't built in are added.
pub const Lists = struct {
    characters: []const []const u8,
    w_engines: []const []const u8,
    discs: []const []const u8,
    sections: []const []const u8,
    /// character texts in the exe (names and NPCs): an unknown character that's one of these
    /// is only a check, not an error (a new character the built-in list doesn't have yet)
    avatar_texts: []const []const u8 = &.{},
    /// "built-in" or the exe the lists were adapted to
    source: []const u8 = "built-in",
};
pub const builtin_lists: Lists = .{
    .characters = toSlice(names.characters),
    .w_engines = toSlice(names.w_engines),
    .discs = toSlice(names.discs),
    .sections = toSlice(names.sections),
};
/// What checks use right now (set by the app when it reads remielle.exe).
pub var lists: Lists = builtin_lists;
/// Fields the owner said belong ("role.keymap"): new Remielle fields, accepted as they are.
pub var accepted: []const []const u8 = &.{};
/// Newer fields this server needs ("avatar.skin_id"): its source lists them with no default and
/// the exe has the name, so a file without them is rejected. Empty = none known (then a missing
/// newer field gets no notice, as before).
pub var required_newer: []const []const u8 = &.{};

/// Lists adapted to a remielle.exe (`has`: is this text in the exe; `extra_*`: the exe's names).
pub fn adapt(a: std.mem.Allocator, ctx: anytype, has: fn (@TypeOf(ctx), []const u8) bool, extra_w: []const []const u8, extra_d: []const []const u8, extra_s: []const []const u8, avatars: []const []const u8, source: []const u8) !Lists {
    const one = struct {
        fn f(al: std.mem.Allocator, c: @TypeOf(ctx), h: fn (@TypeOf(ctx), []const u8) bool, base: []const []const u8, extra: []const []const u8) ![]const []const u8 {
            var out: std.ArrayList([]const u8) = .empty;
            var seen: std.StringHashMapUnmanaged(void) = .empty;
            for (base) |x| if (h(c, x)) {
                try out.append(al, x);
                try seen.put(al, x, {});
            };
            for (extra) |x| if (!seen.contains(x)) {
                try out.append(al, x);
                try seen.put(al, x, {});
            };
            return out.items;
        }
    }.f;
    return .{
        .characters = try one(a, ctx, has, builtin_lists.characters, &.{}),
        .w_engines = try one(a, ctx, has, builtin_lists.w_engines, extra_w),
        .discs = try one(a, ctx, has, builtin_lists.discs, extra_d),
        .sections = try one(a, ctx, has, builtin_lists.sections, extra_s),
        .avatar_texts = avatars,
        .source = source,
    };
}

pub fn strIn(list: []const []const u8, s: []const u8) bool {
    for (list) |x| if (std.mem.eql(u8, x, s)) return true;
    return false;
}

/// Characters with Potential (awake), from remielle.exe's Potential table (levels 1-6 each).
pub const has_potential = [_][]const u8{ "Nekomata", "Soldier 11", "Koleda", "Lycaon", "Burnice", "Grace", "Ellen", "Harumasa", "Rina", "Jane", "Vivian", "Soldier 0 - Anby", "Ju Fufu" };
pub const Pot = struct { name: []const u8, max: i64 };
pub const builtin_pots = blk: {
    var out: [has_potential.len]Pot = undefined;
    for (has_potential, 0..) |n, i| out[i] = .{ .name = n, .max = 6 };
    break :blk out;
};
/// Who has Potential and up to which level: built in, replaced by the app with what your
/// remielle.exe's Potential table says (so new characters with Potential are known too).
pub const builtin_potentials: []const Pot = &builtin_pots;
pub var potentials: []const Pot = builtin_potentials;
pub fn potMax(who: []const u8) ?i64 {
    for (potentials) |p| if (std.mem.eql(u8, p.name, who)) return p.max;
    return null;
}
pub fn lessThan(_: void, a: Problem, b: Problem) bool {
    if (a.sev != b.sev) return a.sev == .err;
    return a.line < b.line;
}

pub fn lineText(src: []const u8, line: u32) []const u8 {
    var it = std.mem.splitScalar(u8, src, '\n');
    var n: u32 = 1;
    while (it.next()) |l| : (n += 1) if (n == line) return l;
    return "";
}

/// Line of the first syntax error, or null if the text parses.
pub fn firstErrorLine(gpa: std.mem.Allocator, src: [:0]const u8) ?u32 {
    var tree = Ast.parse(gpa, src, .{ .mode = .zon }) catch return 0;
    defer tree.deinit(gpa);
    if (tree.errors.len == 0) return null;
    return @intCast(tree.tokenLocation(0, tree.errors[0].token).line + 1);
}

pub fn parsesClean(gpa: std.mem.Allocator, src: [:0]const u8) bool {
    var tree = Ast.parse(gpa, src, .{ .mode = .zon }) catch return false;
    defer tree.deinit(gpa);
    return tree.errors.len == 0;
}

const max_depth = 200;
/// Where the braces first go deeper than max_depth (strings and // comments skipped), or null.
fn nestedTooDeep(src: []const u8) ?struct { line: u32, col: u32 } {
    var depth: u32 = 0;
    var line: u32 = 1;
    var col: u32 = 0;
    var in_str = false;
    var i: usize = 0;
    while (i < src.len) : (i += 1) {
        const ch = src[i];
        col += 1;
        if (ch == '\n') {
            line += 1;
            col = 0;
            in_str = false;
            continue;
        }
        if (in_str) {
            if (ch == '\\') i += 1 else if (ch == '"') in_str = false;
            continue;
        }
        if (ch == '"') {
            in_str = true;
        } else if (ch == '/' and i + 1 < src.len and src[i + 1] == '/') {
            while (i + 1 < src.len and src[i + 1] != '\n') i += 1;
        } else if (ch == '{' or ch == '(' or ch == '[') {
            depth += 1;
            if (depth > max_depth) return .{ .line = line, .col = col };
        } else if ((ch == '}' or ch == ')' or ch == ']') and depth > 0) depth -= 1;
    }
    return null;
}

/// Checks `source`. All strings in the report live in its arena.
pub fn check(gpa: std.mem.Allocator, source: []const u8) error{OutOfMemory}!Report {
    return checkWith(gpa, source, null);
}

/// Like `check`, also comparing with the file as it was opened (`original`): characters that were
/// in it and are gone now are reported and can be brought back exactly.
pub fn checkWith(gpa: std.mem.Allocator, source: []const u8, original: ?[]const u8) error{OutOfMemory}!Report {
    var arena = std.heap.ArenaAllocator.init(gpa);
    errdefer arena.deinit();
    const a = arena.allocator();
    const src = try a.dupeSentinel(u8, source, 0);
    var out: std.ArrayList(Problem) = .empty;

    // A player file nests about 8 deep. Thousands of levels would run the reader out of stack
    // (the app would close), so such a file is refused before it's read.
    if (nestedTooDeep(src)) |at| {
        try out.append(a, .{ .sev = .err, .line = at.line, .col = at.col, .msg = try std.fmt.allocPrint(a, "the file nests more than {d} levels deep here - a player file never does; this isn't a player file (or it's badly damaged)", .{max_depth}) });
        return .{ .arena = arena, .problems = try out.toOwnedSlice(a) };
    }

    var tree = try Ast.parse(gpa, src, .{ .mode = .zon });
    defer tree.deinit(gpa);

    if (tree.errors.len > 0) {
        // Like the server: report the first syntax error.
        const e = tree.errors[0];
        var w: std.Io.Writer.Allocating = .init(a);
        tree.renderError(e, &w.writer) catch return error.OutOfMemory;
        const l = tree.tokenLocation(0, e.token);
        const line: u32 = @intCast(l.line + 1);
        const col: u32 = @intCast(l.column + 1 + tree.errorOffset(e));
        var p: Problem = .{ .sev = .err, .line = line, .col = col, .msg = w.written() };
        if (e.tag == .expected_comma_after_initializer or e.tag == .expected_comma_after_field) {
            // Only offer a comma that gets past this error. Try where the parser stopped, then the end of
            // the previous lines (a missing comma at a line end is often only noticed on the next line).
            var cands: [3]Fix = undefined;
            var nc: usize = 0;
            cands[nc] = .{ .comma = .{ .line = line, .col = col } };
            nc += 1;
            var ln = line;
            while (ln > 1 and nc < 3) {
                ln -= 1;
                const txt = lineText(src, ln);
                const tr = std.mem.trimEnd(u8, txt, " \t\r");
                if (tr.len == 0) continue;
                const last = tr[tr.len - 1];
                if (last == ',' or last == '{') break;
                cands[nc] = .{ .comma = .{ .line = ln, .col = @intCast(tr.len + 1) } };
                nc += 1;
            }
            for (cands[0..nc]) |fx| {
                const fixed = try rep.applyFix(a, src, fx);
                if (firstErrorLine(gpa, fixed)) |nl| {
                    if (nl > line) {
                        p.fix = fx;
                        break;
                    }
                } else {
                    p.fix = fx;
                    break;
                }
            }
            if (p.fix) |f| if (f.comma.line != line) {
                p.msg = try std.fmt.allocPrint(a, "{s} - the comma is missing at the end of line {d}", .{ p.msg, f.comma.line });
            };
        }
        // Find the real cause: collect small edits (missing/extra braces, commas, ".{") near the error
        // and anywhere they're obviously wrong, then keep the best one that makes the file parse.
        if (p.fix == null) {
            var cands: std.ArrayList(Fix) = .empty;
            try rep.dupOpenCands(a, src, &cands);
            try rep.braceCands(a, src, line, &cands);
            try rep.searchCands(a, src, line, &cands);
            if (try rep.pickRepair(gpa, a, src, cands.items)) |fx| {
                // the problem is listed at the line to fix; the line the reading stopped at is in the text
                const at: ?u32 = switch (fx) {
                    .delete_line => |d| d.line,
                    .brace => |br| br.line,
                    .comma => |cm| cm.line,
                    .open_brace => |ob| ob.line,
                    .append_open => |ao| ao.line,
                    else => null,
                };
                const stop = p.line;
                p.msg = switch (fx) {
                    .delete_line => |d| try std.fmt.allocPrint(a, "line {d} is an extra brace line (the file stops making sense at line {d}: {s})", .{ d.line, stop, p.msg }),
                    .brace => |br| try std.fmt.allocPrint(a, "a }}, is missing just before line {d} (the file stops making sense at line {d}: {s})", .{ br.line, stop, p.msg }),
                    .comma => |cm| try std.fmt.allocPrint(a, "a comma is missing at the end of line {d} (the file stops making sense at line {d}: {s})", .{ cm.line, stop, p.msg }),
                    .open_brace => |ob| try std.fmt.allocPrint(a, "a .{{ is missing just before line {d} (the file stops making sense at line {d}: {s})", .{ ob.line, stop, p.msg }),
                    .append_open => |ao| try std.fmt.allocPrint(a, "line {d} ends with = but its .{{ is missing (the file stops making sense at line {d}: {s})", .{ ao.line, stop, p.msg }),
                    else => p.msg,
                };
                if (at) |fix_line| {
                    p.line = fix_line;
                    p.col = 1;
                }
                p.fix = fx;
            }
        }
        if (p.fix == null) p.msg = try std.fmt.allocPrint(a, "{s} - no automatic fix found; look at this line and the few above it", .{p.msg});
        try out.append(a, p);
        return .{ .arena = arena, .problems = try out.toOwnedSlice(a) };
    }

    var zoir = try std.zig.ZonGen.generate(gpa, tree, .{});
    defer zoir.deinit(gpa);
    if (zoir.hasCompileErrors()) {
        for (zoir.compile_errors) |ce| {
            const tok = if (ce.token.unwrap()) |t| t else tree.firstToken(@enumFromInt(ce.node_or_offset));
            const l = tree.tokenLocation(0, tok);
            const extra: u32 = if (ce.token.unwrap() != null) ce.node_or_offset else 0;
            const line_no: u32 = @intCast(l.line + 1);
            const msg = ce.msg.get(&zoir);
            var fix: ?Fix = null;
            var lbl: ?[]const u8 = null;
            if (std.mem.indexOf(u8, msg, "duplicate") != null) {
                // remove the second copy when it's a one-line field
                const txt = std.mem.trim(u8, std.mem.trimEnd(u8, lineText(src, line_no), "\r"), " ");
                if (std.mem.count(u8, txt, "{") == std.mem.count(u8, txt, "}") and txt.len > 0 and txt[0] == '.') {
                    fix = .{ .replace_range = .{ .first = line_no, .last = line_no, .text = "" } };
                    lbl = "Remove the second copy";
                }
            }
            try out.append(a, .{ .sev = .err, .line = line_no, .col = @intCast(l.column + 1 + extra), .msg = try a.dupe(u8, msg), .fix = fix, .fix_label = lbl });
        }
        return .{ .arena = arena, .problems = try out.toOwnedSlice(a) };
    }

    var c: chk.Checker = .{ .a = a, .tree = &tree, .zoir = &zoir, .original = original };
    try c.run();
    std.mem.sort(Problem, c.out.items, {}, lessThan);
    return .{ .arena = arena, .problems = c.out.items };
}

// ---------------- moved to their own files (kept here for the files that use zon_check)

pub const NewField = sch.NewField;
pub const identRun = sch.identRun;
pub const newFields = sch.newFields;
pub const newFieldsFromLayout = sch.newFieldsFromLayout;
pub const applyFix = rep.applyFix;
pub const fixAllWith = rep.fixAllWith;
pub const fixAll = rep.fixAll;
pub const FixResult = rep.FixResult;

test {
    _ = @import("zon_check_test.zig");
}
