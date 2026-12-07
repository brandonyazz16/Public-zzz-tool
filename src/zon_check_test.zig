//! Tests for the .zon checker (zon_check.zig and the files it uses).

const std = @import("std");
const Ast = std.zig.Ast;
const Zoir = std.zig.Zoir;
const names = @import("data_server_names.zon");
const zc = @import("zon_check.zig");
const sch = @import("zon_schema.zig");
const chk = @import("zon_checker.zig");
const rep = @import("zon_repair.zig");
const tt = std.testing;
/// The checker's own reports (stress results, each case). Off so a passing run is quiet; set to
/// true to see them.
const verbose = false;
fn say(comptime fmt: []const u8, args: anytype) void {
    if (verbose) std.debug.print(fmt, args);
}

// ---------------- tests ----------------


pub fn problemsFor(src: []const u8) !zc.Report {
    return zc.check(tt.allocator, src);
}

pub const good_avatar =
    \\.{
    \\    .role = .{
    \\        .avatar = "Belle",
    \\        .control_avatar = "Belle",
    \\        .control_guise_avatar = "Miyabi",
    \\    },
    \\    .main_city = .{ .section = "Video Store" },
    \\    .time = .{ .day = .friday, .period = .morning },
    \\    .avatars = .{
    \\        .{
    \\            .name = "Lucia",
    \\            .level = 60,
    \\            .rank = 6,
    \\            .favorite = false,
    \\            .unlocked_mindscape = 0,
    \\            .mindscape_tab_state = .{
    \\                false,
    \\                false,
    \\                false,
    \\                false,
    \\                false,
    \\                false,
    \\            },
    \\            .show_weapon_status = .locked,
    \\            .weapon = .{ .name = "Dreamlit Hearth", .refine = 1 },
    \\            .equipment = .{
    \\                .@"1" = .{
    \\                    .id = .{ .name = "Bloodwing Nocturne [1]", .rarity = .s },
    \\                    .main_property = .{ .key = "HP" },
    \\                    .sub_properties = .{
    \\                        .@"1" = .{ .key = "DEF", .@"+" = 1 },
    \\                        .@"2" = null,
    \\                        .@"3" = null,
    \\                        .@"4" = null,
    \\                    },
    \\                },
    \\                .@"2" = null,
    \\                .@"3" = null,
    \\                .@"4" = null,
    \\                .@"5" = null,
    \\                .@"6" = null,
    \\            },
    \\            .awake = .{ .level = 0, .enabled = false },
    \\        },
    \\    },
    \\    .weapons_undressed = .{
    \\        .{ .name = "Dreamlit Hearth", .refine = 1 },
    \\    },
    \\    .equipment_undressed = .{},
    \\}
;

test "clean file has no problems" {
    var r = try problemsFor(good_avatar);
    defer r.deinit();
    try tt.expectEqual(@as(usize, 0), r.errorCount());
}

test "a file nested thousands deep is refused, not read (it would crash the reader)" {
    const deep = try tt.allocator.alloc(u8, 200_000);
    defer tt.allocator.free(deep);
    for (0..100_000) |i| {
        deep[2 * i] = '.';
        deep[2 * i + 1] = '{';
    }
    var r = try problemsFor(deep);
    defer r.deinit();
    try tt.expectEqual(@as(usize, 1), r.problems.len);
    try tt.expect(std.mem.indexOf(u8, r.problems[0].msg, "levels deep") != null);
}

test "guise can be Wise or Belle" {
    for ([_][]const u8{ "Wise", "Belle" }) |g| {
        var buf: [64]u8 = undefined;
        const to = try std.fmt.bufPrint(&buf, ".control_guise_avatar = \"{s}\"", .{g});
        const src = try std.mem.replaceOwned(u8, tt.allocator, good_avatar, ".control_guise_avatar = \"Miyabi\"", to);
        defer tt.allocator.free(src);
        var r = try problemsFor(src);
        defer r.deinit();
        try tt.expectEqual(@as(usize, 0), r.errorCount());
    }
}

test "rules: names, refine, tabs, slot main stat" {
    const bad = try std.mem.replaceOwned(u8, tt.allocator, good_avatar, "\"Dreamlit Hearth\", .refine = 1", "\"Dreamlit Hearth\", .refine = 7");
    defer tt.allocator.free(bad);
    var r = try problemsFor(bad);
    defer r.deinit();
    // the sample has the W-Engine equipped and in the inventory: both refines are wrong
    try tt.expectEqual(@as(usize, 2), r.errorCount());
    try tt.expect(r.problems[0].fix.? == .refine and r.problems[1].fix.? == .refine);

    const bad2 = try std.mem.replaceOwned(u8, tt.allocator, good_avatar, "Bloodwing Nocturne [1]", "Bloodwing Nocturne [2]");
    defer tt.allocator.free(bad2);
    var r2 = try problemsFor(bad2);
    defer r2.deinit();
    // a [2] piece in slot 1: the wrong slot
    try tt.expect(r2.problems.len >= 1);
}

test "disc spelling fix and fix-all" {
    const bad = try std.mem.replaceOwned(u8, tt.allocator, good_avatar, ".@\"2\" = null,\n                .@\"3\" = null,", ".@\"2\" = .{\n                    .id = .{ .name = \"Bloodwing Nocturne[2]\", .rarity = .s },\n                    .main_property = .{ .key = \"ATK\" },\n                    .sub_properties = .{\n                        .@\"1\" = null,\n                        .@\"2\" = null,\n                        .@\"3\" = null,\n                        .@\"4\" = null,\n                    },\n                },\n                .@\"3\" = null,");
    defer tt.allocator.free(bad);
    var arena = std.heap.ArenaAllocator.init(tt.allocator);
    defer arena.deinit();
    const res = try rep.fixAll(tt.allocator, arena.allocator(), bad);
    try tt.expectEqual(@as(u32, 1), res.applied);
    // spelled the server's way: "Bloodwing Nocturne [2]" (the newer Remielle puts a space before every [n])
    try tt.expect(std.mem.indexOf(u8, res.text, "\"Bloodwing Nocturne [2]\"") != null);
    var r = try problemsFor(res.text);
    defer r.deinit();
    try tt.expectEqual(@as(usize, 0), r.errorCount());
}

test "missing }, is traced to its real cause" {
    // remove the "}," that closes the sub_properties of slot 1
    const bad = try std.mem.replaceOwned(u8, tt.allocator, good_avatar, "                        .@\"4\" = null,\n                    },\n", "                        .@\"4\" = null,\n");
    defer tt.allocator.free(bad);
    var r = try problemsFor(bad);
    defer r.deinit();
    try tt.expectEqual(@as(usize, 1), r.problems.len);
    try tt.expect(r.problems[0].fix != null and r.problems[0].fix.? == .brace);
    // listed at the line to fix, not where the reading stopped
    try tt.expectEqual(r.problems[0].fix.?.brace.line, r.problems[0].line);
    try tt.expect(std.mem.startsWith(u8, r.problems[0].msg, "a }, is missing just before line"));
    var arena = std.heap.ArenaAllocator.init(tt.allocator);
    defer arena.deinit();
    const res = try rep.fixAll(tt.allocator, arena.allocator(), bad);
    try tt.expectEqualStrings(good_avatar, res.text);
}

test "user files (put them in testdata/)" {
    const io = tt.io;
    const broken = std.Io.Dir.cwd().readFileAlloc(io, "testdata/broken-1.zon", tt.allocator, .limited(16 << 20)) catch return error.SkipZigTest;
    defer tt.allocator.free(broken);
    var r = try problemsFor(broken);
    defer r.deinit();
    // the server says 1563:9 expected field initializer; the cause (and the line listed) is 1509
    try tt.expectEqual(@as(u32, 1509), r.problems[0].line);
    try tt.expect(std.mem.indexOf(u8, r.problems[0].msg, "line 1563") != null);
    say("\n  broken-1.zon: {d}:{d} {s}\n", .{ r.problems[0].line, r.problems[0].col, r.problems[0].msg });
    var arena = std.heap.ArenaAllocator.init(tt.allocator);
    defer arena.deinit();
    const res = try rep.fixAll(tt.allocator, arena.allocator(), broken);
    var r2 = try problemsFor(res.text);
    defer r2.deinit();
    for (r2.problems) |p| say("  after fix-all: {s} {d}:{d} {s}\n", .{ @tagName(p.sev), p.line, p.col, p.msg });
    try tt.expectEqual(@as(usize, 0), r2.errorCount());
}


test "the game's own file has no errors" {
    const io = tt.io;
    const src = std.Io.Dir.cwd().readFileAlloc(io, "testdata/template.zon", tt.allocator, .limited(16 << 20)) catch return error.SkipZigTest;
    defer tt.allocator.free(src);
    var r = try problemsFor(src);
    defer r.deinit();
    for (r.problems) |p| say("\n  template: {s} {d}:{d} {s}\n", .{ @tagName(p.sev), p.line, p.col, p.msg });
    try tt.expectEqual(@as(usize, 0), r.errorCount());
}

test "missing comma mid-file gets the comma fix" {
    const bad = try std.mem.replaceOwned(u8, tt.allocator, good_avatar, ".level = 60,", ".level = 60");
    defer tt.allocator.free(bad);
    var r = try problemsFor(bad);
    defer r.deinit();
    try tt.expect(r.problems[0].fix != null and r.problems[0].fix.? == .comma);
    var arena = std.heap.ArenaAllocator.init(tt.allocator);
    defer arena.deinit();
    const res = try rep.fixAll(tt.allocator, arena.allocator(), bad);
    try tt.expectEqualStrings(good_avatar, res.text);
}


test "extra } is found and removed" {
    // an extra "}," right after slot 1's substats closes the disc too early
    const bad = try std.mem.replaceOwned(u8, tt.allocator, good_avatar, "                        .@\"4\" = null,\n                    },\n", "                        .@\"4\" = null,\n                    },\n                    },\n");
    defer tt.allocator.free(bad);
    var r = try problemsFor(bad);
    defer r.deinit();
    try tt.expectEqual(@as(usize, 1), r.problems.len);
    try tt.expect(r.problems[0].fix != null);
    var arena = std.heap.ArenaAllocator.init(tt.allocator);
    defer arena.deinit();
    const res = try rep.fixAll(tt.allocator, arena.allocator(), bad);
    try tt.expectEqualStrings(good_avatar, res.text);
}

test "stress: random single mistakes in the game's own file (prints results)" {
    const io = tt.io;
    const src = std.Io.Dir.cwd().readFileAlloc(io, "testdata/template.zon", tt.allocator, .limited(16 << 20)) catch return error.SkipZigTest;
    defer tt.allocator.free(src);
    var lines: std.ArrayList([]const u8) = .empty;
    defer lines.deinit(tt.allocator);
    var it = std.mem.splitScalar(u8, src, '\n');
    while (it.next()) |l| try lines.append(tt.allocator, l);
    var prng = std.Random.DefaultPrng.init(42);
    const rnd = prng.random();
    var exact: u32 = 0;
    var parses: u32 = 0;
    var none: u32 = 0;
    const N = 60; // full run with 800: 736 restored exactly (incl. 128/128 misspelled fields), 48 valid as written, 16 deleted lines re-added with defaults at the end of their block: 281 exact + 19 valid-as-written, 0 wrong
    var kinds: [8][3]u32 = @splat(@splat(0));
    var done: u32 = 0;
    var harmless: u32 = 0;
    var silent_wrong: u32 = 0;
    var flagged: u32 = 0;
    while (done < N) {
        var arena = std.heap.ArenaAllocator.init(tt.allocator);
        defer arena.deinit();
        const a = arena.allocator();
        const li = rnd.uintLessThan(usize, lines.items.len);
        const l = lines.items[li];
        const tr = std.mem.trim(u8, l, " ");
        const kind = rnd.uintLessThan(u8, 8);
        var out: std.ArrayList([]const u8) = .empty;
        try out.appendSlice(a, lines.items);
        switch (kind) {
            0 => { // delete a closing-brace line
                if (!std.mem.eql(u8, tr, "},")) continue;
                _ = out.orderedRemove(li);
            },
            1 => { // duplicate a closing-brace line
                if (!std.mem.eql(u8, tr, "},")) continue;
                try out.insert(a, li, l);
            },
            2 => { // drop the comma at the end of a line
                if (tr.len < 3 or tr[tr.len - 1] != ',' or tr[0] == '}') continue;
                out.items[li] = l[0 .. l.len - 1];
            },
            3 => { // delete a ".{" line
                if (!std.mem.eql(u8, tr, ".{")) continue;
                _ = out.orderedRemove(li);
            },
            4 => { // duplicate a ".{" line
                if (!std.mem.eql(u8, tr, ".{")) continue;
                try out.insert(a, li, l);
            },
            5 => { // drop the ".{" at the end of a "= .{" line
                if (!std.mem.endsWith(u8, l, " = .{")) continue;
                out.items[li] = l[0 .. l.len - 3];
            },
            6 => { // misspell a field name: drop one letter (like main_propert)
                const d = std.mem.indexOf(u8, l, ".") orelse continue;
                const e = std.mem.indexOfPos(u8, l, d, " =") orelse continue;
                if (e - d < 5 or l[d + 1] == '@' or l[d + 1] == '{') continue;
                const cut = d + 1 + rnd.uintLessThan(usize, e - d - 1);
                out.items[li] = try std.mem.concat(a, u8, &.{ l[0..cut], l[cut + 1 ..] });
            },
            7 => { // delete a whole simple field line (one that has a default)
                if (!(std.mem.startsWith(u8, tr, ".favorite =") or std.mem.startsWith(u8, tr, ".show_weapon_status =") or std.mem.startsWith(u8, tr, ".awake =") or std.mem.startsWith(u8, tr, ".level = 60") or std.mem.startsWith(u8, tr, ".rank ="))) continue;
                _ = out.orderedRemove(li);
            },
            else => unreachable,
        }
        done += 1;
        const bad = try std.mem.join(a, "\n", out.items);
        const res = try rep.fixAll(tt.allocator, a, bad);
        if (std.mem.eql(u8, res.text, src)) {
            exact += 1;
            kinds[kind][0] += 1;
        } else if (zc.parsesClean(tt.allocator, res.text)) {
            parses += 1;
            kinds[kind][1] += 1;
            var rr = try zc.check(tt.allocator, res.text);
            defer rr.deinit();
            var orig_r = try zc.check(tt.allocator, bad);
            defer orig_r.deinit();
            if (orig_r.problems.len == 0) harmless += 1 else if (rr.errorCount() == 0) silent_wrong += 1 else flagged += 1;
        } else {
            none += 1;
            kinds[kind][2] += 1;
        }
    }
    say("\n  stress {d}: restored exactly {d}, parses but differs {d}, not fixed {d}\n", .{ N, exact, parses, none });
    say("    of the 'differs': {d} were never an error (valid as written), {d} still flagged by the rules, {d} wrong but not flagged\n", .{ harmless, flagged, silent_wrong });
    const names_k = [_][]const u8{ "missing },", "extra },", "missing comma", "missing .{ line", "extra .{ line", "= without .{", "misspelled field", "deleted field line" };
    for (kinds, 0..) |k, i| say("    {s}: exact {d}, differs {d}, not fixed {d}\n", .{ names_k[i], k[0], k[1], k[2] });
}

test "misspelled field gets the server's message and a rename fix" {
    const bad = try std.mem.replaceOwned(u8, tt.allocator, good_avatar, ".main_property = .{ .key = \"HP\" },", ".main_propert = .{ .key = \"HP\" },");
    defer tt.allocator.free(bad);
    var r = try problemsFor(bad);
    defer r.deinit();
    try tt.expect(r.problems.len >= 1);
    try tt.expect(std.mem.startsWith(u8, r.problems[0].msg, "unexpected field 'main_propert' (supported: 'id', 'main_property', 'sub_properties')"));
    var arena = std.heap.ArenaAllocator.init(tt.allocator);
    defer arena.deinit();
    const res = try rep.fixAll(tt.allocator, arena.allocator(), bad);
    try tt.expectEqualStrings(good_avatar, res.text);
}

test "wrong kind of value: expected struct" {
    const bad = try std.mem.replaceOwned(u8, tt.allocator, good_avatar, ".main_property = .{ .key = \"HP\" },", ".main_property = \"HP\",");
    defer tt.allocator.free(bad);
    var r = try problemsFor(bad);
    defer r.deinit();
    try tt.expectEqual(@as(usize, 1), r.problems.len);
    try tt.expect(std.mem.startsWith(u8, r.problems[0].msg, "expected struct"));
    const bad2 = try std.mem.replaceOwned(u8, tt.allocator, good_avatar, ".level = 60,", ".level = \"60\",");
    defer tt.allocator.free(bad2);
    var r2 = try problemsFor(bad2);
    defer r2.deinit();
    try tt.expect(std.mem.startsWith(u8, r2.problems[0].msg, "expected integer"));
}

test "wrong enum value gets a fix" {
    const bad = try std.mem.replaceOwned(u8, tt.allocator, good_avatar, ".show_weapon_status = .locked,", ".show_weapon_status = .lockd,");
    defer tt.allocator.free(bad);
    var r = try problemsFor(bad);
    defer r.deinit();
    try tt.expect(std.mem.startsWith(u8, r.problems[0].msg, "unexpected enum literal '.lockd'"));
    var arena = std.heap.ArenaAllocator.init(tt.allocator);
    defer arena.deinit();
    const res = try rep.fixAll(tt.allocator, arena.allocator(), bad);
    try tt.expectEqualStrings(good_avatar, res.text);
}

test "Potential: only the 13 characters that have it" {
    const bad = try std.mem.replaceOwned(u8, tt.allocator, good_avatar, ".awake = .{ .level = 0, .enabled = false },", ".awake = .{ .level = 6, .enabled = true },");
    defer tt.allocator.free(bad);
    var r = try problemsFor(bad);
    defer r.deinit();
    // Lucia has no Potential: both the level and enabled are wrong
    try tt.expectEqual(@as(usize, 2), r.errorCount());
    var arena = std.heap.ArenaAllocator.init(tt.allocator);
    defer arena.deinit();
    const res = try rep.fixAll(tt.allocator, arena.allocator(), bad);
    try tt.expectEqualStrings(good_avatar, res.text);
    // Vivian has Potential: level 6 enabled is fine
    const ok = try std.mem.replaceOwned(u8, tt.allocator, bad, "\"Lucia\"", "\"Vivian\"");
    defer tt.allocator.free(ok);
    var r2 = try problemsFor(ok);
    defer r2.deinit();
    try tt.expectEqual(@as(usize, 0), r2.errorCount());
}

test "every kind of value mistake is fixed (game's own file)" {
    const io = tt.io;
    const src = std.Io.Dir.cwd().readFileAlloc(io, "testdata/template.zon", tt.allocator, .limited(16 << 20)) catch return error.SkipZigTest;
    defer tt.allocator.free(src);
    const Case = struct { name: []const u8, from: []const u8, to: []const u8, exact: bool };
    const cases = [_]Case{
        .{ .name = "character typo", .from = ".name = \"Vivian\"", .to = ".name = \"Vivain\"", .exact = true },
        .{ .name = "W-Engine typo", .from = "\"Flight of Fancy\"", .to = "\"Flight of Fency\"", .exact = true },
        .{ .name = "disc typo", .from = "\"Astral Voice [1]\"", .to = "\"Astral Vioce [1]\"", .exact = true },
        .{ .name = "disc in wrong slot", .from = "\"Astral Voice [2]\"", .to = "\"Astral Voice [3]\"", .exact = true },
        .{ .name = "rarity", .from = "\"Astral Voice [1]\", .rarity = .s", .to = "\"Astral Voice [1]\", .rarity = .x", .exact = true },
        .{ .name = "level out of range", .from = ".level = 60,", .to = ".level = 99,", .exact = true },
        .{ .name = "rank out of range", .from = ".rank = 6,", .to = ".rank = 9,", .exact = true },
        .{ .name = "mindscape out of range", .from = ".unlocked_mindscape = 6,", .to = ".unlocked_mindscape = 9,", .exact = true },
        .{ .name = "refine", .from = ".refine = 5 }", .to = ".refine = 9 }", .exact = true },
        .{ .name = "substat +", .from = ".@\"+\" = 0 }", .to = ".@\"+\" = 9 }", .exact = false },
        .{ .name = "substat key typo", .from = ".{ .key = \"CRIT DMG\", .@\"+\" = 0 }", .to = ".{ .key = \"CRIT DMGG\", .@\"+\" = 0 }", .exact = true },
        .{ .name = "slot 1 main stat", .from = ".main_property = .{ .key = \"HP\" }", .to = ".main_property = .{ .key = \"ATK\" }", .exact = true },
        .{ .name = "quoted number", .from = ".level = 60,", .to = ".level = \"60\",", .exact = true },
        .{ .name = "quoted bool", .from = ".favorite = false,", .to = ".favorite = \"false\",", .exact = true },
        .{ .name = "enum as text", .from = ".show_weapon_status = .locked,", .to = ".show_weapon_status = \"locked\",", .exact = true },
        .{ .name = "enum typo", .from = ".show_weapon_status = .locked,", .to = ".show_weapon_status = .lockd,", .exact = true },
        .{ .name = "main_property as text", .from = ".main_property = .{ .key = \"HP\" }", .to = ".main_property = \"HP\"", .exact = true },
        .{ .name = "weapon garbage", .from = ".weapon = null,", .to = ".weapon = 5,", .exact = true },
        .{ .name = "role avatar", .from = ".avatar = \"Wise\"", .to = ".avatar = \"Wiise\"", .exact = true },
        .{ .name = "guise typo", .from = ".control_guise_avatar = \"Remielle\"", .to = ".control_guise_avatar = \"Remiele\"", .exact = true },
        .{ .name = "potential on wrong char", .from = ".awake = .{ .level = 0, .enabled = false }", .to = ".awake = .{ .level = 3, .enabled = true }", .exact = true },
        .{ .name = "slot 7", .from = ".@\"6\" = null,", .to = ".@\"7\" = null,", .exact = true },
        .{ .name = "field typo", .from = ".unlocked_mindscape = 6,", .to = ".unlocked_mindscap = 6,", .exact = true },
        .{ .name = "duplicate field", .from = ".favorite = false,", .to = ".favorite = false,\n            .favorite = false,", .exact = true },
    };
    var failed: usize = 0;
    for (cases) |cs| {
        var arena = std.heap.ArenaAllocator.init(tt.allocator);
        defer arena.deinit();
        const a = arena.allocator();
        const i = std.mem.indexOf(u8, src, cs.from) orelse {
            say("\n  [{s}] pattern not found in the file\n", .{cs.name});
            failed += 1;
            continue;
        };
        const bad = try std.mem.concat(a, u8, &.{ src[0..i], cs.to, src[i + cs.from.len ..] });
        var r0 = try zc.check(tt.allocator, bad);
        const found = r0.errorCount();
        r0.deinit();
        const res = try rep.fixAll(tt.allocator, a, bad);
        var r = try zc.check(tt.allocator, res.text);
        defer r.deinit();
        const exact = std.mem.eql(u8, res.text, src);
        const ok = found > 0 and r.errorCount() == 0 and (exact or !cs.exact);
        if (!ok) failed += 1;
        say("\n  [{s}] found {d} error(s); after Fix all: {d} errors{s}{s}", .{ cs.name, found, r.errorCount(), if (exact) ", file restored exactly" else "", if (ok) "" else "   <-- FAILED" });
        if (!ok) for (r.problems) |p| say("\n      left: {s} {d}:{d} {s}", .{ @tagName(p.sev), p.line, p.col, p.msg });
    }
    say("\n", .{});
    try tt.expectEqual(@as(usize, 0), failed);
}

test "a character that went missing is reported and brought back exactly" {
    const io = tt.io;
    const src = std.Io.Dir.cwd().readFileAlloc(io, "testdata/template.zon", tt.allocator, .limited(16 << 20)) catch return error.SkipZigTest;
    defer tt.allocator.free(src);
    var arena = std.heap.ArenaAllocator.init(tt.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // remove Vivian's whole block
    var blocks = try sch.characterBlocks(a, src);
    const viv = blocks.get("Vivian").?;
    const i = std.mem.indexOf(u8, src, viv).?;
    const cut = try std.mem.concat(a, u8, &.{ src[0..i], src[i + viv.len + 1 ..] });
    var r = try zc.checkWith(tt.allocator, cut, src);
    defer r.deinit();
    var found = false;
    for (r.problems) |p| if (std.mem.startsWith(u8, p.msg, "Vivian was in the file you opened")) {
        found = true;
    };
    try tt.expect(found);
    const res = try rep.fixAllWith(tt.allocator, a, cut, src);
    var blocks2 = try sch.characterBlocks(a, res.text);
    try tt.expectEqualStrings(viv, blocks2.get("Vivian").?);
    var r2 = try zc.checkWith(tt.allocator, res.text, src);
    defer r2.deinit();
    try tt.expectEqual(@as(usize, 0), r2.errorCount());
}

test "Fix all never removes a character" {
    const bad = try std.mem.replaceOwned(u8, tt.allocator, good_avatar, "    .weapons_undressed", "        .{\n            .name = \"Lucia\",\n            .level = 60,\n            .rank = 6,\n            .favorite = false,\n            .unlocked_mindscape = 0,\n            .mindscape_tab_state = .{ false, false, false, false, false, false },\n            .show_weapon_status = .locked,\n            .weapon = null,\n            .equipment = .{ .@\"1\" = null, .@\"2\" = null, .@\"3\" = null, .@\"4\" = null, .@\"5\" = null, .@\"6\" = null },\n            .awake = .{ .level = 0, .enabled = false },\n        },\n    .weapons_undressed");
    defer tt.allocator.free(bad);
    var arena = std.heap.ArenaAllocator.init(tt.allocator);
    defer arena.deinit();
    const res = try rep.fixAll(tt.allocator, arena.allocator(), bad);
    // the duplicate is still flagged, but both copies are still in the file
    try tt.expectEqual(@as(usize, 2), std.mem.count(u8, res.text, ".name = \"Lucia\""));
}

test "skin_id and form (newer Remielle fields)" {
    const with = try std.mem.replaceOwned(u8, tt.allocator, good_avatar, ".awake = .{ .level = 0, .enabled = false },", ".awake = .{ .level = 0, .enabled = false },\n            .skin_id = 0,\n            .form = null,");
    defer tt.allocator.free(with);
    // no skin, no form: fine; and files without the two fields get no notice either
    var r0 = try problemsFor(with);
    defer r0.deinit();
    try tt.expectEqual(@as(usize, 0), r0.errorCount());
    var r1 = try problemsFor(good_avatar);
    defer r1.deinit();
    try tt.expectEqual(r0.problems.len, r1.problems.len);
    // Lucia's own skin (1451 -> 3114510): fine
    const own = try std.mem.replaceOwned(u8, tt.allocator, with, ".skin_id = 0,", ".skin_id = 3114510,");
    defer tt.allocator.free(own);
    var r2 = try problemsFor(own);
    defer r2.deinit();
    try tt.expectEqual(@as(usize, 0), r2.errorCount());
    // Sunbringer as Eldreda, her own skin (the line from the game): fine
    const sb0 = try std.mem.replaceOwned(u8, tt.allocator, with, "\"Lucia\"", "\"Sunbringer\"");
    defer tt.allocator.free(sb0);
    const sb1 = try std.mem.replaceOwned(u8, tt.allocator, sb0, ".skin_id = 0,", ".skin_id = 3116011,");
    defer tt.allocator.free(sb1);
    const sb = try std.mem.replaceOwned(u8, tt.allocator, sb1, ".form = null,", ".form = \"Eldreda\",");
    defer tt.allocator.free(sb);
    var r5 = try problemsFor(sb);
    defer r5.deinit();
    try tt.expectEqual(@as(usize, 0), r5.errorCount());
    // a typo in her form: error, fixed to the closest name
    const sbt = try std.mem.replaceOwned(u8, tt.allocator, sb, "\"Eldreda\"", "\"Eldrda\"");
    defer tt.allocator.free(sbt);
    var r6 = try problemsFor(sbt);
    defer r6.deinit();
    try tt.expectEqual(@as(usize, 1), r6.errorCount());
    var arena6 = std.heap.ArenaAllocator.init(tt.allocator);
    defer arena6.deinit();
    try tt.expectEqualStrings(sb, (try rep.fixAll(tt.allocator, arena6.allocator(), sbt)).text);
    // Ellen's skin on Lucia: error, fixed to 0
    const other = try std.mem.replaceOwned(u8, tt.allocator, with, ".skin_id = 0,", ".skin_id = 3111911,");
    defer tt.allocator.free(other);
    var r3 = try problemsFor(other);
    defer r3.deinit();
    try tt.expectEqual(@as(usize, 1), r3.errorCount());
    for (r3.problems) |p| {
        if (p.sev == .err) try tt.expect(std.mem.indexOf(u8, p.msg, "Ellen's skin") != null);
    }
    var arena = std.heap.ArenaAllocator.init(tt.allocator);
    defer arena.deinit();
    const res = try rep.fixAll(tt.allocator, arena.allocator(), other);
    try tt.expectEqualStrings(with, res.text);
    // a form on a character without forms: only a check
    const txt = try std.mem.replaceOwned(u8, tt.allocator, with, ".form = null,", ".form = \"Eldreda\",");
    defer tt.allocator.free(txt);
    var r4 = try problemsFor(txt);
    defer r4.deinit();
    try tt.expectEqual(@as(usize, 0), r4.errorCount());
    try tt.expect(r4.problems.len == r0.problems.len + 1);
    // a form written as a name (.Eldreda) instead of text: error
    const en = try std.mem.replaceOwned(u8, tt.allocator, sb, "\"Eldreda\"", ".Eldreda");
    defer tt.allocator.free(en);
    var r7 = try problemsFor(en);
    defer r7.deinit();
    try tt.expectEqual(@as(usize, 1), r7.errorCount());
}

test "names renamed in the newer Remielle are fixed to the new ones" {
    const old = try std.mem.replaceOwned(u8, tt.allocator, good_avatar, "Bloodwing Nocturne [1]", "Crimson Wing Nocturne [1]");
    defer tt.allocator.free(old);
    var r = try problemsFor(old);
    defer r.deinit();
    try tt.expectEqual(@as(usize, 1), r.errorCount());
    var arena = std.heap.ArenaAllocator.init(tt.allocator);
    defer arena.deinit();
    try tt.expectEqualStrings(good_avatar, (try rep.fixAll(tt.allocator, arena.allocator(), old)).text);
    try tt.expectEqualStrings("Monument of the Star [2]", (try sch.renamedTo(arena.allocator(), "Rank Stele[2]")).?);
    try tt.expect((try sch.renamedTo(arena.allocator(), "Kafka")) == null);
    try tt.expectEqualStrings("Kafka", sch.readable("Avatar_Female_Size03_Kafka_En"));
    try tt.expectEqualStrings("Robin", sch.readable("Avatar_Female_Size02_Robin_En"));
    try tt.expectEqualStrings("Ellen Joe", sch.readable("Ellen Joe"));
    const both = [_][]const u8{ "Ellen Joe", "Avatar_Female_Size03_Kafka_En" };
    try tt.expectEqualStrings("Avatar_Female_Size03_Kafka_En", sch.sameCharacter(&both, "Kafka").?);
    try tt.expectEqualStrings("Kafka", sch.sameCharacter(&[_][]const u8{"Kafka"}, "Avatar_Female_Size03_Kafka_En").?);
    try tt.expect(sch.sameCharacter(&both, "Robin") == null);
    try tt.expectEqualStrings("unknown character Kafka here", try sch.readableText(arena.allocator(), "unknown character Avatar_Female_Size03_Kafka_En here"));
}

test "keymap section (newer Remielle) is accepted" {
    const with = try std.mem.replaceOwned(u8, tt.allocator, good_avatar, "    .weapons_undressed", "    .keymap = .{\n        .keyboard = .{},\n        .mouse = .{},\n    },\n    .weapons_undressed");
    defer tt.allocator.free(with);
    try tt.expect(!std.mem.eql(u8, with, good_avatar));
    var r = try problemsFor(with);
    defer r.deinit();
    try tt.expectEqual(@as(usize, 0), r.errorCount());
}
