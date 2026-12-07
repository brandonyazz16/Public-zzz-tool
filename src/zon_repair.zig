//! Repairs: finding the real cause of syntax errors, applying fixes, Fix all.

const std = @import("std");
const Ast = std.zig.Ast;
const Zoir = std.zig.Zoir;
const names = @import("data_server_names.zon");
const zc = @import("zon_check.zig");
const sch = @import("zon_schema.zig");
const chk = @import("zon_checker.zig");
const rep = @import("zon_repair.zig");

/// Generic repair: for each line from the error back up to 120 lines, try
/// (1) deleting a line that is only a closing brace, (2) inserting "}," before a closing-brace line
/// at the indent of the line above, (3) adding a comma at the end of the line.
/// Returns the first edit after which the whole file parses.
pub fn searchCands(a: std.mem.Allocator, src: [:0]const u8, err_line: u32, out: *std.ArrayList(zc.Fix)) !void {
    var lines: std.ArrayList([]const u8) = .empty;
    var it = std.mem.splitScalar(u8, src, '\n');
    while (it.next()) |l| try lines.append(a, std.mem.trimEnd(u8, l, "\r"));
    const last: u32 = @intCast(@min(err_line, lines.items.len));
    const first: u32 = if (last > 120) last - 120 else 1;
    var ln: u32 = last;
    while (ln >= first) : (ln -= 1) {
        const l = lines.items[ln - 1];
        const tr = std.mem.trim(u8, l, " \t");
        var cands: [6]?zc.Fix = @splat(null);
        if (std.mem.eql(u8, tr, "},") or std.mem.eql(u8, tr, "}")) {
            cands[0] = .{ .delete_line = .{ .line = ln } };
            const above = if (ln > 1) lines.items[ln - 2] else "";
            cands[1] = .{ .brace = .{ .line = ln, .ind = indentOf(above) } };
        }
        if (tr.len > 0 and tr[tr.len - 1] != ',' and tr[tr.len - 1] != '{' and tr[tr.len - 1] != '=')
            cands[2] = .{ .comma = .{ .line = ln, .col = @intCast(std.mem.trimEnd(u8, l, " \t").len + 1) } };
        // opening side
        if (std.mem.eql(u8, tr, ".{")) cands[3] = .{ .delete_line = .{ .line = ln } };
        if (tr.len > 0 and tr[tr.len - 1] == '=') cands[4] = .{ .append_open = .{ .line = ln } };
        if (tr.len > 0 and tr[0] == '.' and ln > 1) {
            // a block's ".{" line is missing: its fields would start right after the previous "}," or "{"
            const prev = std.mem.trim(u8, lines.items[ln - 2], " \t");
            if ((std.mem.eql(u8, prev, "},") or (prev.len > 0 and prev[prev.len - 1] == '{')) and indentOf(l) >= 4)
                cands[5] = .{ .open_brace = .{ .line = ln, .ind = indentOf(l) - 4 } };
        }
        for (cands) |c| if (c) |fx| try out.append(a, fx);
        if (ln == 1) break;
    }
}

/// Anywhere in the file: a ".{" line repeated at the same indent is never right.
pub fn dupOpenCands(a: std.mem.Allocator, src: []const u8, out: *std.ArrayList(zc.Fix)) !void {
    var lines: std.ArrayList([]const u8) = .empty;
    var it = std.mem.splitScalar(u8, src, '\n');
    while (it.next()) |l| try lines.append(a, std.mem.trimEnd(u8, l, "\r"));
    for (lines.items, 0..) |l, li| {
        if (li == 0) continue;
        const tr = std.mem.trim(u8, l, " \t");
        const prev = lines.items[li - 1];
        if (std.mem.eql(u8, tr, ".{") and std.mem.eql(u8, std.mem.trim(u8, prev, " \t"), ".{") and indentOf(prev) == indentOf(l))
            try out.append(a, .{ .delete_line = .{ .line = @intCast(li + 1) } });
    }
}

/// Of all candidate edits, keeps the best one that makes the file parse: every brace lined up
/// with its block first, then the fewest rule errors afterwards (a wrong repair breaks the rules).
pub fn pickRepair(gpa: std.mem.Allocator, a: std.mem.Allocator, src: [:0]const u8, cands: []const zc.Fix) error{OutOfMemory}!?zc.Fix {
    var best: ?zc.Fix = null;
    var best_score: u64 = std.math.maxInt(u64);
    var seen: usize = 0;
    // each try re-reads the whole file: a bounded number keeps a badly broken (or huge) file fast
    for (cands, 0..) |fx, tried| {
        if (tried >= 300) break;
        const fixed = try applyFix(a, src, fx);
        if (!zc.parsesClean(gpa, fixed)) continue;
        const mm = try indentMismatches(a, fixed);
        var r = try zc.check(gpa, fixed);
        const re = r.errorCount();
        r.deinit();
        const score = @as(u64, mm) * 10_000 + re;
        if (score < best_score) {
            best = fx;
            best_score = score;
        }
        seen += 1;
        if (best_score == 0 or seen > 25) break;
    }
    return best;
}

/// How many closing braces sit at a different indent than the line that opened their block.
pub fn indentMismatches(a: std.mem.Allocator, src: []const u8) !u32 {
    var stack: std.ArrayList(u32) = .empty;
    defer stack.deinit(a);
    var n: u32 = 0;
    var it = std.mem.splitScalar(u8, src, '\n');
    while (it.next()) |raw| {
        const l = std.mem.trimEnd(u8, raw, "\r");
        var in_str = false;
        var k: usize = 0;
        while (k < l.len) : (k += 1) {
            const ch = l[k];
            if (in_str) {
                if (ch == '\\') k += 1 else if (ch == '"') in_str = false;
                continue;
            }
            if (ch == '"') in_str = true else if (ch == '/' and k + 1 < l.len and l[k + 1] == '/') break else if (ch == '{') {
                try stack.append(a, indentOf(l) | (@as(u32, @intFromBool(std.mem.trimStart(u8, l, " ")[0] == '.')) << 31));
            } else if (ch == '}') {
                const o = stack.pop() orelse {
                    n += 1;
                    continue;
                };
                const t0 = std.mem.trimStart(u8, l, " ");
                if (t0.len > 0 and t0[0] == '}' and indentOf(l) != (o & 0x7fffffff)) n += 1;
            }
        }
    }
    return n + @as(u32, @intCast(stack.items.len));
}

pub fn indentOf(line: []const u8) u32 {
    var n: u32 = 0;
    while (n < line.len and line[n] == ' ') n += 1;
    return n;
}

/// Finds where a "}," is missing. Candidates: before a closing brace whose indent doesn't match the
/// block it closes, and before a field line (".name = ...") that sits at the indent of an outer block.
/// Keeps the candidate after which the file parses and every brace lines up (fewest mismatches).
pub fn braceCands(a: std.mem.Allocator, src: [:0]const u8, err_line: u32, out: *std.ArrayList(zc.Fix)) !void {
    var lines: std.ArrayList([]const u8) = .empty;
    var it = std.mem.splitScalar(u8, src, '\n');
    while (it.next()) |l| try lines.append(a, std.mem.trimEnd(u8, l, "\r"));
    const Open = struct { line: u32, ind: u32 };
    var stack: std.ArrayList(Open) = .empty;
    var cands: std.ArrayList(zc.Fix) = .empty;
    for (lines.items, 0..) |l, li| {
        if (li + 1 > err_line) break;
        const trimmed = std.mem.trimStart(u8, l, " ");
        // a field at (or left of) the indent of the innermost open block's own line belongs to an outer block
        if (trimmed.len > 0 and trimmed[0] == '.' and stack.items.len > 0) {
            const top = stack.items[stack.items.len - 1];
            if (indentOf(l) <= top.ind and top.line != li) try cands.append(a, .{ .brace = .{ .line = @intCast(li + 1), .ind = top.ind } });
        }
        var in_str = false;
        var k: usize = 0;
        while (k < l.len) : (k += 1) {
            const ch = l[k];
            if (in_str) {
                if (ch == '\\') k += 1 else if (ch == '"') in_str = false;
                continue;
            }
            if (ch == '"') in_str = true else if (ch == '/' and k + 1 < l.len and l[k + 1] == '/') break else if (ch == '{') {
                try stack.append(a, .{ .line = @intCast(li), .ind = indentOf(l) });
            } else if (ch == '}') {
                const o = stack.pop() orelse continue;
                if (trimmed.len > 0 and trimmed[0] == '}' and indentOf(l) != o.ind and o.line != li)
                    try cands.append(a, .{ .brace = .{ .line = @intCast(li + 1), .ind = o.ind } });
            }
        }
        if (cands.items.len > 60) break;
    }
    try out.appendSlice(a, cands.items);
}

/// Applies one fix to the text. Returns new text (allocated with `a`).
pub fn applyFix(a: std.mem.Allocator, src: []const u8, fx: zc.Fix) ![:0]u8 {
    var lines: std.ArrayList([]const u8) = .empty;
    var it = std.mem.splitScalar(u8, src, '\n');
    while (it.next()) |l| try lines.append(a, l);
    const crlf = std.mem.indexOf(u8, src, "\r\n") != null;
    const nl: []const u8 = if (crlf) "\r\n" else "\n";
    const cr: []const u8 = if (crlf) "\r" else "";
    const at = struct {
        fn f(ls: []const []const u8, line: u32) usize {
            return @min(ls.len - 1, line - 1);
        }
    }.f;
    switch (fx) {
        .brace => |b| {
            const s = try std.fmt.allocPrint(a, "{s}}},{s}", .{ try spaces(a, b.ind), cr });
            try lines.insert(a, at(lines.items, b.line), s);
        },
        .delete_line => |d| {
            _ = lines.orderedRemove(at(lines.items, d.line));
        },
        .replace_range => |rr| {
            const f0 = at(lines.items, rr.first);
            const l0 = at(lines.items, rr.last);
            var repl: std.ArrayList([]const u8) = .empty;
            if (rr.text.len > 0) {
                var lit = std.mem.splitScalar(u8, rr.text, '\n');
                while (lit.next()) |x| try repl.append(a, try std.fmt.allocPrint(a, "{s}{s}", .{ x, cr }));
            }
            try lines.replaceRange(a, f0, l0 - f0 + 1, repl.items);
        },
        .multi => |list| {
            // apply from the bottom up so earlier line numbers stay valid
            const sorted = try a.dupe(zc.Fix, list);
            std.mem.sort(zc.Fix, sorted, {}, struct {
                fn lt(_: void, x: zc.Fix, y: zc.Fix) bool {
                    return fixLine(x) > fixLine(y);
                }
            }.lt);
            var text: []const u8 = try std.mem.join(a, "\n", lines.items);
            for (sorted) |f| text = try applyFix(a, text, f);
            return a.dupeSentinel(u8, text, 0);
        },
        .rename_field => |rf| {
            const i = at(lines.items, rf.line);
            const from = try std.fmt.allocPrint(a, ".{s} =", .{rf.from});
            const to = try std.fmt.allocPrint(a, ".{s} =", .{rf.to});
            if (std.mem.indexOf(u8, lines.items[i], from)) |pos| {
                const l = lines.items[i];
                lines.items[i] = try std.fmt.allocPrint(a, "{s}{s}{s}", .{ l[0..pos], to, l[pos + from.len ..] });
            }
        },
        .replace_text => |rt| {
            const i = at(lines.items, rt.line);
            if (std.mem.indexOf(u8, lines.items[i], rt.from)) |pos| {
                const l = lines.items[i];
                lines.items[i] = try std.fmt.allocPrint(a, "{s}{s}{s}", .{ l[0..pos], rt.to, l[pos + rt.from.len ..] });
            }
        },
        .insert_line => |il| {
            try lines.insert(a, at(lines.items, il.line), try std.fmt.allocPrint(a, "{s}{s}", .{ il.text, cr }));
        },
        .open_brace => |ob| {
            const s2 = try std.fmt.allocPrint(a, "{s}.{{{s}", .{ try spaces(a, ob.ind), cr });
            try lines.insert(a, at(lines.items, ob.line), s2);
        },
        .append_open => |ao| {
            const i = at(lines.items, ao.line);
            const l = lines.items[i];
            const body = std.mem.trimEnd(u8, l, " \t\r");
            lines.items[i] = try std.fmt.allocPrint(a, "{s} .{{{s}", .{ body, if (l.len > 0 and l[l.len - 1] == '\r') "\r" else "" });
        },
        .comma => |cm| {
            const i = at(lines.items, cm.line);
            const l = lines.items[i];
            const p = @min(l.len, cm.col - 1);
            lines.items[i] = try std.fmt.allocPrint(a, "{s},{s}", .{ l[0..p], l[p..] });
        },
        .rename => |r| {
            const i = at(lines.items, r.line);
            const from = try std.fmt.allocPrint(a, "\"{s}\"", .{r.from});
            const to = try std.fmt.allocPrint(a, "\"{s}\"", .{r.to});
            lines.items[i] = try std.mem.replaceOwned(u8, a, lines.items[i], from, to);
        },
        .refine, .plus, .rank6 => {
            const line, const key: []const u8, const lo: i64, const hi: i64 = switch (fx) {
                .refine => |r| .{ r.line, ".refine = ", 1, 5 },
                .plus => |r| .{ r.line, ".@\"+\" = ", 0, 5 },
                .rank6 => |r| .{ r.line, ".rank = ", 6, 6 },
                else => unreachable,
            };
            const i = at(lines.items, line);
            const l = lines.items[i];
            if (std.mem.indexOf(u8, l, key)) |p| {
                var e = p + key.len;
                if (e < l.len and l[e] == '-') e += 1;
                while (e < l.len and std.ascii.isDigit(l[e])) e += 1;
                const v = std.fmt.parseInt(i64, l[p + key.len .. e], 10) catch lo;
                lines.items[i] = try std.fmt.allocPrint(a, "{s}{d}{s}", .{ l[0 .. p + key.len], std.math.clamp(v, lo, hi), l[e..] });
            }
        },
        .add_null => |n| {
            const i = at(lines.items, n.line);
            const s = try std.fmt.allocPrint(a, "{s}.@\"{d}\" = null,{s}", .{ try spaces(a, indentOf(lines.items[i]) + 4), n.k, cr });
            try lines.insert(a, i, s);
        },
        .tabs => |t| {
            const i = at(lines.items, t.line);
            const ind = indentOf(lines.items[i]) + 4;
            var j = i + 1;
            while (j < lines.items.len and std.mem.indexOfScalar(u8, lines.items[j], '}') == null) j += 1;
            if (j >= lines.items.len) return a.dupeSentinel(u8, src, 0);
            const want = sch.tabState(t.m);
            var repl: std.ArrayList([]const u8) = .empty;
            for (want) |v| try repl.append(a, try std.fmt.allocPrint(a, "{s}{s},{s}", .{ try spaces(a, ind), if (v) "true" else "false", cr }));
            try lines.replaceRange(a, i + 1, j - i - 1, repl.items);
        },
    }
    const joined = try std.mem.join(a, "\n", lines.items);
    _ = nl;
    return a.dupeSentinel(u8, joined, 0);
}

/// True when a fix deletes whole lines of data (a character, a disc, an entry). Those are never
/// applied by Fix all - only when you click them.
pub fn removesBlock(f: zc.Fix) bool {
    return switch (f) {
        .replace_range => |r| r.text.len == 0,
        .multi => |list| for (list) |x| {
            if (removesBlock(x)) break true;
        } else false,
        else => false,
    };
}

pub fn fixLine(f: zc.Fix) u32 {
    return switch (f) {
        .multi => 0,
        .replace_range => |r| r.first,
        inline else => |x| x.line,
    };
}

pub fn spaces(a: std.mem.Allocator, n: u32) ![]u8 {
    const s = try a.alloc(u8, n);
    @memset(s, ' ');
    return s;
}

/// Applies fixable problems one at a time (re-checking after each) until none are left.
pub const FixResult = struct { text: [:0]u8, applied: u32 };

pub fn fixAll(gpa: std.mem.Allocator, a: std.mem.Allocator, source: []const u8) !FixResult {
    return fixAllWith(gpa, a, source, null);
}

/// Applies every automatic fix (never ones marked manual: removals, adding new characters).
pub fn fixAllWith(gpa: std.mem.Allocator, a: std.mem.Allocator, source: []const u8, original: ?[]const u8) error{OutOfMemory}!FixResult {
    var text: [:0]u8 = try a.dupeSentinel(u8, source, 0);
    var applied: u32 = 0;
    while (applied < 500) {
        var r = try zc.checkWith(gpa, text, original);
        defer r.deinit();
        const fx = for (r.problems) |p| {
            if (p.manual) continue;
            if (p.fix) |f| break f;
        } else break;
        // copy strings out of the report arena before it is freed
        const own: zc.Fix = switch (fx) {
            .rename => |rn| .{ .rename = .{ .line = rn.line, .from = try a.dupe(u8, rn.from), .to = try a.dupe(u8, rn.to) } },
            else => fx,
        };
        const next = try applyFix(a, text, own);
        if (std.mem.eql(u8, next, text)) break;
        text = next;
        applied += 1;
    }
    return .{ .text = text, .applied = applied };
}
