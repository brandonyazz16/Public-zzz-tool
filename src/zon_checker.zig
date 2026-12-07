//! The rule checks: walks a parsed .zon and reports every problem with its fix.

const std = @import("std");
const Ast = std.zig.Ast;
const Zoir = std.zig.Zoir;
const names = @import("data_server_names.zon");
const zc = @import("zon_check.zig");
const sch = @import("zon_schema.zig");
const chk = @import("zon_checker.zig");
const rep = @import("zon_repair.zig");

pub const Checker = struct {
    a: std.mem.Allocator,
    tree: *const Ast,
    zoir: *const Zoir,
    /// the file as it was when it was opened (to notice characters that went missing)
    original: ?[]const u8 = null,
    /// character names in this file
    present: std.StringHashMapUnmanaged(void) = .empty,
    out: std.ArrayList(zc.Problem) = .empty,

    pub fn loc(c: *Checker, idx: Zoir.Node.Index) struct { line: u32, col: u32 } {
        const tok = c.tree.firstToken(idx.getAstNode(c.zoir));
        const l = c.tree.tokenLocation(0, tok);
        return .{ .line = @intCast(l.line + 1), .col = @intCast(l.column + 1) };
    }
    pub fn add(c: *Checker, sev: zc.Severity, at: Zoir.Node.Index, fix: ?zc.Fix, comptime fmt: []const u8, args: anytype) !void {
        const l = c.loc(at);
        try c.out.append(c.a, .{ .sev = sev, .line = l.line, .col = l.col, .msg = try sch.readableText(c.a, try std.fmt.allocPrint(c.a, fmt, args)), .fix = fix });
    }
    /// line of the closing brace of a struct/array node (last token)
    pub fn closeLine(c: *Checker, idx: Zoir.Node.Index) u32 {
        const tok = c.tree.lastToken(idx.getAstNode(c.zoir));
        return @intCast(c.tree.tokenLocation(0, tok).line + 1);
    }

    pub fn field(c: *Checker, s: Zoir.Node.Index, name: []const u8) ?Zoir.Node.Index {
        switch (s.get(c.zoir)) {
            .struct_literal => |st| for (st.names, 0..) |n, i| {
                if (std.mem.eql(u8, n.get(c.zoir), name)) return st.vals.at(@intCast(i));
            },
            else => {},
        }
        return null;
    }
    pub fn str(c: *Checker, idx: ?Zoir.Node.Index) ?[]const u8 {
        const i = idx orelse return null;
        return switch (i.get(c.zoir)) {
            .string_literal => |s| s,
            else => null,
        };
    }
    pub fn int(c: *Checker, idx: ?Zoir.Node.Index) ?i64 {
        const i = idx orelse return null;
        return switch (i.get(c.zoir)) {
            .int_literal => |v| switch (v) {
                .small => |x| x,
                .big => null,
            },
            else => null,
        };
    }
    pub fn isNull(c: *Checker, idx: Zoir.Node.Index) bool {
        return idx.get(c.zoir) == .null;
    }
    pub fn items(c: *Checker, idx: ?Zoir.Node.Index) ?Zoir.Node.Index.Range {
        const i = idx orelse return null;
        return switch (i.get(c.zoir)) {
            .array_literal => |r| r,
            .empty_literal => .{ .start = i, .len = 0 },
            else => null,
        };
    }

    /// Field name token of the value at `val` in `.name = val`.
    pub fn nameLoc(c: *Checker, val: Zoir.Node.Index) struct { line: u32, col: u32 } {
        const tok = c.tree.firstToken(val.getAstNode(c.zoir)) - 2;
        const l = c.tree.tokenLocation(0, tok);
        return .{ .line = @intCast(l.line + 1), .col = @intCast(l.column + 1) };
    }

    /// Checks every block against the file's shape: unknown/misspelled fields and missing ones.
    pub fn shape(c: *Checker, node: Zoir.Node.Index, kind: sch.Kind) error{OutOfMemory}!void {
        const sc = sch.schemaOf(kind);
        switch (node.get(c.zoir)) {
            .struct_literal => |st| {
                for (st.names, 0..) |n, i| {
                    const name = n.get(c.zoir);
                    const val = st.vals.at(@intCast(i));
                    const f = for (sc) |fd| {
                        if (std.mem.eql(u8, fd.name, name)) break fd;
                    } else {
                        // a field the owner already said belongs: accepted as it is
                        const key = try std.fmt.allocPrint(c.a, "{s}.{s}", .{ @tagName(kind), name });
                        if (for (zc.accepted) |x| {
                            if (std.mem.eql(u8, x, key)) break true;
                        } else false) continue;
                        // unknown field: same wording as the server, plus the closest valid name
                        var sup: std.ArrayList(u8) = .empty;
                        for (sc, 0..) |fd, k| {
                            if (k > 0) try sup.appendSlice(c.a, ", ");
                            try sup.print(c.a, "'{s}'", .{fd.name});
                        }
                        const best = sch.closestFree(sc, name, st.names, c.zoir);
                        const l = c.nameLoc(val);
                        const fix: ?zc.Fix = if (best) |b| zc.Fix{ .rename_field = .{ .line = l.line, .from = try sch.fieldText(c.a, name), .to = try sch.fieldText(c.a, b) } } else null;
                        try c.out.append(c.a, .{ .sev = .err, .line = l.line, .col = l.col, .fix = fix, .ask = key, .msg = if (best) |b|
                            try std.fmt.allocPrint(c.a, "unexpected field '{s}' (supported: {s}) - did you mean '{s}'?", .{ name, sup.items, b })
                        else
                            try std.fmt.allocPrint(c.a, "unexpected field '{s}' (supported: {s})", .{ name, sup.items }) });
                        continue;
                    };
                    if (!try c.typeOk(val, f)) continue;
                    if (f.child) |ck| try c.shapeValue(val, ck, f.list);
                }
                // missing fields (numbered slots are handled by the slot rules)
                for (sc) |fd| {
                    if (fd.name[0] >= '1' and fd.name[0] <= '9') continue;
                    const have = for (st.names) |n| {
                        if (std.mem.eql(u8, n.get(c.zoir), fd.name)) break true;
                    } else false;
                    if (have) continue;
                    const kn = @tagName(kind);
                    const needed = fd.newer and fd.default != null and for (zc.required_newer) |r| {
                        if (r.len == kn.len + 1 + fd.name.len and std.mem.startsWith(u8, r, kn) and r[kn.len] == '.' and std.mem.endsWith(u8, r, fd.name)) break true;
                    } else false;
                    if (fd.newer and !needed) continue;
                    const close_tok = c.tree.lastToken(node.getAstNode(c.zoir));
                    const open_tok = c.tree.firstToken(node.getAstNode(c.zoir));
                    const cl = c.tree.tokenLocation(0, close_tok);
                    const ol = c.tree.tokenLocation(0, open_tok);
                    var fix: ?zc.Fix = null;
                    // only for blocks written over several lines (closing brace on its own line)
                    if (fd.default != null and cl.line != ol.line) {
                        const close_line_text = c.tree.source[cl.line_start..cl.line_end];
                        const ind = rep.indentOf(close_line_text) + 4;
                        fix = .{ .insert_line = .{ .line = @intCast(cl.line + 1), .text = try std.fmt.allocPrint(c.a, "{s}.{s} = {s},", .{ try rep.spaces(c.a, ind), try sch.fieldText(c.a, fd.name), fd.default.? }) } };
                    }
                    if (needed) {
                        const ln = c.loc(node);
                        try c.out.append(c.a, .{ .sev = .err, .soft = true, .line = ln.line, .col = ln.col, .fix = fix, .msg = try std.fmt.allocPrint(c.a, "missing field '{s}' - your server needs it in every {s} ({s} = {s} when unused){s}", .{ fd.name, kn, fd.name, fd.default.?, if (fix != null) "" else " - add it by hand" }) });
                        continue;
                    }
                    const l = c.loc(node);
                    // The game's own file always has it; the server may or may not have a default.
                    try c.out.append(c.a, .{ .sev = .check, .line = l.line, .col = l.col, .fix = fix, .msg = try std.fmt.allocPrint(c.a, "missing field '{s}' (the game's own file always has it){s}", .{ fd.name, if (fix != null) "" else " - add it by hand" }) });
                }
            },
            else => {},
        }
    }
    /// Checks a value's kind against the field (wording like the server's parser).
    pub fn typeOk(c: *Checker, val: Zoir.Node.Index, f: sch.FieldDef) error{OutOfMemory}!bool {
        const v = val.get(c.zoir);
        if (f.nullable and v == .null) return true;
        const ok = switch (f.ty) {
            .block => v == .struct_literal or v == .empty_literal,
            .int => v == .int_literal,
            .str => v == .string_literal,
            .bool_ => v == .true or v == .false,
            .enum_ => v == .enum_literal,
            .list_of_blocks, .list_of_bools => v == .array_literal or v == .empty_literal,
            .any => true,
        };
        if (ok and f.ty == .enum_ and f.values != null) {
            const ev = v.enum_literal.get(c.zoir);
            if (!zc.strIn(f.values.?, ev)) {
                var sup: std.ArrayList(u8) = .empty;
                for (f.values.?, 0..) |x, k| {
                    if (k > 0) try sup.appendSlice(c.a, ", ");
                    try sup.print(c.a, "'.{s}'", .{x});
                }
                var bd: usize = 99;
                var best: ?[]const u8 = null;
                for (f.values.?) |x| {
                    const dd = sch.editDistance(ev, x);
                    if (dd < bd) {
                        bd = dd;
                        best = x;
                    }
                }
                if (bd > @max(@as(usize, 2), ev.len / 3)) best = null;
                const l = c.loc(val);
                const fix: ?zc.Fix = if (best) |b| zc.Fix{ .replace_text = .{ .line = l.line, .from = try std.fmt.allocPrint(c.a, ".{s}", .{ev}), .to = try std.fmt.allocPrint(c.a, ".{s}", .{b}) } } else null;
                try c.out.append(c.a, .{ .sev = .err, .line = l.line, .col = l.col, .fix = fix, .msg = try std.fmt.allocPrint(c.a, "unexpected enum literal '.{s}' for .{s} (supported: {s}){s}{s}{s}", .{ ev, f.name, sup.items, if (best != null) " - did you mean '." else "", best orelse "", if (best != null) "'?" else "" }) });
            }
            return true;
        }
        if (ok) {
            // elements of lists must have the right kind too
            if (f.ty == .list_of_blocks or f.ty == .list_of_bools) if (c.items(val)) |r| for (0..r.len) |i| {
                const e = r.at(@intCast(i));
                const ev = e.get(c.zoir);
                const eok = if (f.ty == .list_of_blocks) ev == .struct_literal else (ev == .true or ev == .false);
                if (!eok) {
                    const sp = c.span(e);
                    const fx: zc.Fix = if (f.ty == .list_of_bools)
                        .{ .replace_text = .{ .line = sp.first, .from = try c.a.dupe(u8, std.mem.trim(u8, std.mem.trimEnd(u8, zc.lineText(c.tree.source, sp.first), " \r,"), " ")), .to = "false" } }
                    else
                        .{ .replace_range = .{ .first = sp.first, .last = sp.last, .text = "" } };
                    try c.addFull(.err, e, fx, &.{}, if (f.ty == .list_of_blocks) "Remove this entry" else "Set to false", "expected {s} (each entry of .{s} has to be {s})", .{ if (f.ty == .list_of_blocks) "struct" else "bool", f.name, if (f.ty == .list_of_blocks) "a .{ ... } block" else "true or false" });
                }
            };
            return true;
        }
        const want: []const u8 = switch (f.ty) {
            .block => "struct",
            .int => "integer",
            .str => "string",
            .bool_ => "bool",
            .enum_ => "enum literal",
            .list_of_blocks, .list_of_bools => "array",
            .any => "value",
        };
        const how: []const u8 = switch (f.ty) {
            .block => "a .{ ... } block",
            .int => "a whole number",
            .str => "text in quotes",
            .bool_ => "true or false",
            .enum_ => "a name starting with a dot, like .s",
            .list_of_blocks, .list_of_bools => "a .{ ... } list",
            .any => "any value",
        };
        // Fix: turn the value into the right kind when it's clearly meant (a quoted number, a word
        // that should be quoted, a quoted true/false, a bare string for a { .key / .name } block);
        // otherwise use the game's default for that field.
        var new_text: ?[]const u8 = null;
        switch (f.ty) {
            .int => if (v == .string_literal) {
                const t2 = std.mem.trim(u8, v.string_literal, " ");
                if (std.fmt.parseInt(i64, t2, 10)) |_| {
                    new_text = try c.a.dupe(u8, t2);
                } else |_| {}
            },
            .str => switch (v) {
                .enum_literal => |e| new_text = try std.fmt.allocPrint(c.a, "\"{s}\"", .{e.get(c.zoir)}),
                .int_literal => |iv| switch (iv) {
                    .small => |x| new_text = try std.fmt.allocPrint(c.a, "\"{d}\"", .{x}),
                    .big => {},
                },
                else => {},
            },
            .bool_ => if (v == .string_literal) {
                if (std.mem.eql(u8, v.string_literal, "true")) new_text = "true";
                if (std.mem.eql(u8, v.string_literal, "false")) new_text = "false";
            },
            .enum_ => if (v == .string_literal) {
                new_text = try std.fmt.allocPrint(c.a, ".{s}", .{v.string_literal});
            },
            .block => if (v == .string_literal) {
                if (std.mem.eql(u8, f.name, "main_property")) new_text = try std.fmt.allocPrint(c.a, ".{{ .key = \"{s}\" }}", .{v.string_literal});
                if (std.mem.eql(u8, f.name, "id")) new_text = try std.fmt.allocPrint(c.a, ".{{ .name = \"{s}\", .rarity = .s }}", .{v.string_literal});
            },
            else => {},
        }
        if (new_text == null and f.nullable) new_text = "null";
        if (new_text == null) new_text = f.default;
        const fix: ?zc.Fix = if (new_text) |nt| try c.setValue(val, f.name, nt) else null;
        try c.addFull(.err, val, fix, &.{}, if (new_text) |nt| try std.fmt.allocPrint(c.a, "Set to {s}", .{if (nt.len > 40) "the default" else nt}) else null, "expected {s}{s} - .{s} has to be {s}{s}{s}", .{ want, if (f.nullable) " or null" else "", f.name, how, if (f.nullable) " or null" else "", if (fix == null) " - fix it by hand" else "" });
        return false;
    }

    pub fn shapeValue(c: *Checker, val: Zoir.Node.Index, kind: sch.Kind, list: bool) error{OutOfMemory}!void {
        if (list) {
            const r = c.items(val) orelse return;
            for (0..r.len) |i| try c.shapeValue(r.at(@intCast(i)), kind, false);
            return;
        }
        if (val.get(c.zoir) == .struct_literal) try c.shape(val, kind);
    }

    pub fn lineOf(c: *Checker, idx: Zoir.Node.Index) u32 {
        return c.loc(idx).line;
    }
    /// first and last line of a node (a whole block when it spans several lines)
    pub fn span(c: *Checker, idx: Zoir.Node.Index) struct { first: u32, last: u32 } {
        const n = idx.getAstNode(c.zoir);
        return .{ .first = @intCast(c.tree.tokenLocation(0, c.tree.firstToken(n)).line + 1), .last = @intCast(c.tree.tokenLocation(0, c.tree.lastToken(n)).line + 1) };
    }
    /// Lines of a list entry / field value block including the field name line (".@\"3\" = .{").
    pub fn fieldSpan(c: *Checker, val: Zoir.Node.Index) struct { first: u32, last: u32 } {
        const sp = c.span(val);
        const name_line = c.nameLoc(val).line;
        return .{ .first = @min(name_line, sp.first), .last = sp.last };
    }
    /// Replaces a whole one-line field ".name = <anything>," with ".name = new,".
    pub fn setValue(c: *Checker, val: Zoir.Node.Index, field_name: []const u8, new_text: []const u8) !?zc.Fix {
        const sp = c.span(val);
        const nl = c.nameLoc(val).line;
        if (sp.first != sp.last or sp.first != nl) {
            // value spans lines: replace the block lines too
            const indent = rep.indentOf(zc.lineText(c.tree.source, nl));
            const last_txt = std.mem.trimEnd(u8, zc.lineText(c.tree.source, sp.last), " \r");
            const comma = if (last_txt.len > 0 and last_txt[last_txt.len - 1] == ',') "," else "";
            return zc.Fix{ .replace_range = .{ .first = nl, .last = sp.last, .text = try std.fmt.allocPrint(c.a, "{s}.{s} = {s}{s}", .{ try rep.spaces(c.a, indent), try sch.fieldText(c.a, field_name), new_text, comma }) } };
        }
        const line_txt = std.mem.trimEnd(u8, zc.lineText(c.tree.source, nl), " \r");
        const prefix = try std.fmt.allocPrint(c.a, ".{s} =", .{try sch.fieldText(c.a, field_name)});
        const ps = std.mem.indexOf(u8, line_txt, prefix) orelse return null;
        // only when the field is alone on its line
        if (std.mem.trim(u8, line_txt[0..ps], " ").len != 0) return null;
        const comma = if (line_txt[line_txt.len - 1] == ',') "," else "";
        return zc.Fix{ .replace_range = .{ .first = nl, .last = nl, .text = try std.fmt.allocPrint(c.a, "{s}{s} {s}{s}", .{ line_txt[0..ps], prefix, new_text, comma }) } };
    }
    /// Closest valid names to a wrong one: the best (if close enough) as the fix, the rest as choices.
    pub fn suggest(c: *Checker, list: []const []const u8, wrong: []const u8, line: u32, filter_slot: u8) !struct { fix: ?zc.Fix, choices: []zc.Choice } {
        // the same character as the server exe spells it ("Kafka" -> Avatar_Female_Size03_Kafka_En,
        // or back when an exe gets the text), or renamed in a newer Remielle: the fix is that name
        const same = sch.sameCharacter(list, wrong);
        if (if (same) |s| s else try sch.renamedTo(c.a, wrong)) |to| if (zc.strIn(list, to)) {
            const fx: zc.Fix = .{ .rename = .{ .line = line, .from = try c.a.dupe(u8, wrong), .to = to } };
            const ch = try c.a.alloc(zc.Choice, 1);
            ch[0] = .{ .label = to, .fix = fx };
            return .{ .fix = fx, .choices = ch };
        };
        const Scored = struct { d: usize, s: []const u8 };
        var all: std.ArrayList(Scored) = .empty;
        for (list) |x| {
            if (filter_slot != 0 and !(x.len >= 2 and x[x.len - 1] == ']' and x[x.len - 2] == '0' + filter_slot)) continue;
            try all.append(c.a, .{ .d = sch.editDistance(wrong, x), .s = x });
        }
        std.mem.sort(Scored, all.items, {}, struct {
            fn lt(_: void, p: Scored, q: Scored) bool {
                return p.d < q.d or (p.d == q.d and std.mem.lessThan(u8, p.s, q.s));
            }
        }.lt);
        var choices: std.ArrayList(zc.Choice) = .empty;
        const from = try c.a.dupe(u8, wrong);
        for (all.items[0..@min(all.items.len, 8)]) |x| try choices.append(c.a, .{ .label = x.s, .fix = .{ .rename = .{ .line = line, .from = from, .to = x.s } } });
        const close = all.items.len > 0 and all.items[0].d <= @max(@as(usize, 2), wrong.len / 3);
        return .{ .fix = if (close) choices.items[0].fix else null, .choices = choices.items };
    }
    pub fn addFull(c: *Checker, sev: zc.Severity, at: Zoir.Node.Index, fix: ?zc.Fix, choices: []const zc.Choice, fix_label: ?[]const u8, comptime fmt: []const u8, args: anytype) !void {
        const l = c.loc(at);
        try c.out.append(c.a, .{ .sev = sev, .line = l.line, .col = l.col, .msg = try sch.readableText(c.a, try std.fmt.allocPrint(c.a, fmt, args)), .fix = fix, .choices = choices, .fix_label = fix_label, .manual = if (fix) |f| rep.removesBlock(f) else false });
    }

    /// Characters that were in the opened file but aren't now (restored exactly, also by Fix all),
    /// and characters on the server's list that aren't in the file (added with defaults when clicked).
    pub fn missingCharacters(c: *Checker, avs: Zoir.Node.Index) error{OutOfMemory}!void {
        const close = c.closeLine(avs);
        var restored: std.StringHashMapUnmanaged(void) = .empty;
        var present_names: std.ArrayList([]const u8) = .empty;
        var pit = c.present.keyIterator();
        while (pit.next()) |k| try present_names.append(c.a, k.*);
        if (c.original) |orig| {
            var blocks = try sch.characterBlocks(c.a, orig);
            var it = blocks.iterator();
            while (it.next()) |e| {
                if (c.present.contains(e.key_ptr.*)) continue;
                // the same character, spelled the way the server exe names it now: still there
                if (sch.sameCharacter(present_names.items, e.key_ptr.*)) |_| continue;
                try restored.put(c.a, e.key_ptr.*, {});
                try c.addFull(.err, avs, .{ .insert_line = .{ .line = close, .text = e.value_ptr.* } }, &.{}, "Bring it back", "{s} was in the file you opened but is missing now", .{e.key_ptr.*});
            }
        }
        var missing: std.ArrayList([]const u8) = .empty;
        // (one spelled differently, "Kafka" for Avatar_Female_Size03_Kafka_En, is there: it gets renamed)
        for (zc.lists.characters) |n| if (!c.present.contains(n) and !restored.contains(n) and sch.sameCharacter(present_names.items, n) == null) try missing.append(c.a, n);
        for (missing.items) |n| {
            const l = c.loc(avs);
            try c.out.append(c.a, .{ .sev = .check, .line = l.line, .col = l.col, .manual = true, .fix = .{ .insert_line = .{ .line = close, .text = try sch.defaultCharacterBlock(c.a, n) } }, .fix_label = "Add (level 60, nothing equipped)", .msg = try std.fmt.allocPrint(c.a, "{s} isn't in the file (Remielle has this character)", .{sch.readable(n)}) });
        }
    }

    pub fn run(c: *Checker) !void {
        const root: Zoir.Node.Index = .root;
        try c.shape(root, .root);
        try c.limits(root);
        // role: the player (Belle or Wise) and the character shown as the guise
        if (c.field(root, "role")) |role| {
            inline for (.{ .{ "avatar", "role avatar" }, .{ "control_avatar", "role control avatar" } }) |pair| {
                if (c.field(role, pair[0])) |n| if (c.str(n)) |v| if (!std.mem.eql(u8, v, "Belle") and !std.mem.eql(u8, v, "Wise")) {
                    const sg = try c.suggest(&.{ "Belle", "Wise" }, v, c.lineOf(n), 0);
                    try c.addFull(.err, n, sg.fix orelse sg.choices[0].fix, sg.choices, null, "invalid " ++ pair[1] ++ " name: {s} (has to be \"Belle\" or \"Wise\")", .{v});
                };
            }
            // the server takes Wise, Belle, or any character's name
            if (c.field(role, "control_guise_avatar")) |n| if (c.str(n)) |v| if (!zc.strIn(zc.lists.characters, v) and !std.mem.eql(u8, v, "Wise") and !std.mem.eql(u8, v, "Belle")) {
                var guises: std.ArrayList([]const u8) = .empty;
                try guises.appendSlice(c.a, &.{ "Wise", "Belle" });
                try guises.appendSlice(c.a, zc.lists.characters);
                const sg = try c.suggest(guises.items, v, c.lineOf(n), 0);
                try c.addFull(.err, n, sg.fix, sg.choices, null, "invalid role control guise avatar name: {s} (has to be Wise, Belle or a character name)", .{v});
            };
        }
        if (c.field(root, "main_city")) |mc| if (c.field(mc, "section")) |n| if (c.str(n)) |v| if (!zc.strIn(zc.lists.sections, v)) {
            const sg = try c.suggest(zc.lists.sections, v, c.lineOf(n), 0);
            const vs: zc.Fix = .{ .rename = .{ .line = c.lineOf(n), .from = try c.a.dupe(u8, v), .to = "Video Store" } };
            try c.addFull(.check, n, sg.fix orelse vs, sg.choices, null, "unknown main city section \"{s}\" - \"Video Store\" always works", .{v});
        };
        // A wrong field name makes the rules below report knock-on errors; show only the
        // field errors first (after they're fixed, the rules run on the corrected file).
        for (c.out.items) |p| if (p.sev == .err and !p.soft) return;
        if (root.get(c.zoir) != .struct_literal) return c.add(.err, root, null, "the file has to start with .{{ and a list of fields", .{});
        const avs = c.field(root, "avatars") orelse return c.add(.err, root, null, "missing .avatars (the character list)", .{});
        const list = c.items(avs) orelse return c.add(.err, avs, null, ".avatars has to be a list of characters", .{});

        for (0..list.len) |i| if (c.str(c.field(list.at(@intCast(i)), "name"))) |n| try c.present.put(c.a, n, {});
        var seen: std.StringHashMapUnmanaged(u32) = .empty;
        for (0..list.len) |i| try c.avatar(list.at(@intCast(i)), &seen);
        try c.missingCharacters(avs);

        if (c.items(c.field(root, "weapons_undressed"))) |wl| for (0..wl.len) |i| {
            const w = wl.at(@intCast(i));
            if (c.str(c.field(w, "name"))) |n| if (!zc.strIn(zc.lists.w_engines, n)) {
                const nn = c.field(w, "name").?;
                const sg = try c.suggest(zc.lists.w_engines, n, c.lineOf(nn), 0);
                try c.addFull(.err, nn, sg.fix, sg.choices, null, "inventory W-Engine: unknown name \"{s}\"", .{n});
            };
            if (c.field(w, "refine")) |r| if (c.int(r)) |v| if (v < 1 or v > 5)
                try c.add(.err, r, .{ .refine = .{ .line = c.loc(r).line } }, "inventory W-Engine: refine has to be 1-5 (\"invalid refine value\")", .{});
        };
        if (c.items(c.field(root, "equipment_undressed"))) |el| for (0..el.len) |i| {
            const d = el.at(@intCast(i));
            const nm = c.str(if (c.field(d, "id")) |id| c.field(id, "name") else null) orelse "";
            const slot: u8 = if (nm.len >= 3 and nm[nm.len - 1] == ']' and nm[nm.len - 3] == '[') nm[nm.len - 2] -% '0' else 0;
            try c.disc(d, if (slot >= 1 and slot <= 6) slot else 0, "inventory");
        };
    }

    pub fn avatar(c: *Checker, a: Zoir.Node.Index, seen: *std.StringHashMapUnmanaged(u32)) !void {
        if (a.get(c.zoir) != .struct_literal) {
            const sp = c.span(a);
            return c.addFull(.err, a, .{ .replace_range = .{ .first = sp.first, .last = sp.last, .text = "" } }, &.{}, "Remove this entry", "each character has to be a .{{ ... }} block", .{});
        }
        const nm_node = c.field(a, "name");
        const who = c.str(nm_node) orelse {
            const sp = c.span(a);
            return c.addFull(.err, a, .{ .replace_range = .{ .first = sp.first, .last = sp.last, .text = "" } }, &.{}, "Remove this character block", "character block has no .name", .{});
        };
        if (!zc.strIn(zc.lists.characters, who)) {
            // never suggest a character that's already in the file (that would make a duplicate)
            var free: std.ArrayList([]const u8) = .empty;
            for (zc.lists.characters) |n| if (!c.present.contains(n)) try free.append(c.a, n);
            const sg = try c.suggest(free.items, who, c.lineOf(nm_node.?), 0);
            if (zc.strIn(zc.lists.avatar_texts, who))
                try c.addFull(.check, nm_node.?, null, sg.choices, null, "character \"{s}\" isn't in the app's list, but your remielle.exe has this name - if it's a new character it's fine", .{who})
            else
                try c.addFull(.err, nm_node.?, sg.fix, sg.choices, null, "unknown character \"{s}\" (not in Remielle's character list)", .{who});
        }
        const gop = try seen.getOrPut(c.a, who);
        if (gop.found_existing) {
            // the server rejects the file; keep the first copy, remove this one
            const sp = c.span(a);
            try c.addFull(.err, nm_node.?, .{ .replace_range = .{ .first = sp.first, .last = sp.last, .text = "" } }, &.{}, "Remove this copy", "duplicated avatar {s} (also on line {d}) - the first copy is kept", .{ who, gop.value_ptr.* });
        } else gop.value_ptr.* = c.loc(nm_node.?).line;

        const lv = c.int(c.field(a, "level"));
        const rk = c.int(c.field(a, "rank"));
        if (lv == null or lv.? < 1 or lv.? > 60) {
            const ln = c.field(a, "level");
            const fx: ?zc.Fix = if (ln) |x| try c.setValue(x, "level", try std.fmt.allocPrint(c.a, "{d}", .{std.math.clamp(lv orelse 60, 1, 60)})) else null;
            try c.addFull(.err, ln orelse a, fx, &.{}, "Set a valid level", "{s}: level has to be 1-60", .{who});
        }
        if (rk == null or rk.? < 0 or rk.? > 6) {
            const rn2 = c.field(a, "rank");
            const fx: ?zc.Fix = if (rn2) |x| try c.setValue(x, "rank", "6") else null;
            try c.addFull(.err, rn2 orelse a, fx, &.{}, "Set rank 6", "{s}: rank has to be 0-6", .{who});
        } else if (lv != null and (lv.? != 60 or rk.? != 6)) {
            const rn = c.field(a, "rank").?;
            const both = try c.a.dupe(zc.Fix, &.{ (try c.setValue(c.field(a, "level").?, "level", "60")) orelse zc.Fix{ .rank6 = .{ .line = c.loc(rn).line } }, zc.Fix{ .rank6 = .{ .line = c.loc(rn).line } } });
            try c.addFull(.check, rn, if (lv.? == 60) zc.Fix{ .rank6 = .{ .line = c.loc(rn).line } } else zc.Fix{ .multi = both }, &.{}, if (lv.? == 60) null else "Set level 60, rank 6", "{s}: level {d} with rank {d} - the server rejects some level/rank combinations (\"invalid rank and level combination\"); level 60 with rank 6 always works", .{ who, lv.?, rk.? });
        }

        const um_node = c.field(a, "unlocked_mindscape");
        const ts_node = c.field(a, "mindscape_tab_state");
        const um = c.int(um_node);
        if (um == null or um.? < 0 or um.? > 6) {
            const fx: ?zc.Fix = if (um_node) |x| try c.setValue(x, "unlocked_mindscape", try std.fmt.allocPrint(c.a, "{d}", .{std.math.clamp(um orelse 0, 0, 6)})) else null;
            try c.addFull(.err, um_node orelse a, fx, &.{}, "Set a valid Mindscape", "{s}: unlocked_mindscape has to be 0-6", .{who});
        } else if (c.items(ts_node)) |ts| {
            var ok = ts.len == 6;
            var have: [6]bool = undefined;
            if (ok) for (0..6) |k| switch (ts.at(@intCast(k)).get(c.zoir)) {
                .true => have[k] = true,
                .false => have[k] = false,
                else => ok = false,
            };
            if (!ok) {
                const fx = try c.setValue(ts_node.?, "mindscape_tab_state", try sch.tabsInline(c.a, @intCast(um.?)));
                try c.addFull(.err, ts_node.?, fx, &.{}, "Fix tab state", "{s}: mindscape_tab_state has to be 6 true/false values", .{who});
            } else {
                const want = sch.tabState(@intCast(um.?));
                if (!std.mem.eql(bool, &want, &have)) {
                    var wb: [6]u8 = undefined;
                    var hb: [6]u8 = undefined;
                    for (0..6) |k| {
                        wb[k] = if (want[k]) 'T' else 'F';
                        hb[k] = if (have[k]) 'T' else 'F';
                    }
                    try c.add(.err, ts_node.?, .{ .tabs = .{ .line = c.loc(ts_node.?).line, .m = @intCast(um.?) } }, "{s}: Mindscape M{d} needs tab state {s} but the file has {s} (\"invalid mindscape unlock and tab combination\")", .{ who, um.?, &wb, &hb });
                }
            }
        } else {
            const fx: ?zc.Fix = if (ts_node) |x| try c.setValue(x, "mindscape_tab_state", try sch.tabsInline(c.a, @intCast(std.math.clamp(um orelse 0, 0, 6)))) else null;
            try c.addFull(.err, ts_node orelse a, fx, &.{}, "Fix tab state", "{s}: mindscape_tab_state has to be 6 true/false values", .{who});
        }

        if (c.field(a, "weapon")) |w| switch (w.get(c.zoir)) {
            .null => {},
            .struct_literal => {
                const wn = c.field(w, "name");
                if (c.str(wn)) |n| {
                    if (!zc.strIn(zc.lists.w_engines, n)) {
                        const sg = try c.suggest(zc.lists.w_engines, n, c.lineOf(wn.?), 0);
                        try c.addFull(.err, wn.?, sg.fix, sg.choices, null, "{s}: unknown W-Engine \"{s}\" (not in Remielle's W-Engine list)", .{ who, n });
                    }
                } else try c.addFull(.err, w, try c.setValue(w, "weapon", "null"), &.{}, "Remove the W-Engine (null)", "{s}: W-Engine has no .name", .{who});
                const wr = c.field(w, "refine");
                const v = c.int(wr);
                if (v == null or v.? < 1 or v.? > 5) try c.add(.err, wr orelse w, if (v != null) zc.Fix{ .refine = .{ .line = c.loc(wr.?).line } } else null, "{s}: W-Engine refine has to be 1-5 (\"invalid refine value\")", .{who});
            },
            else => try c.addFull(.err, w, try c.setValue(w, "weapon", "null"), &.{}, "Set to null", "{s}: .weapon has to be null or .{{ .name = ..., .refine = ... }}", .{who}),
        };

        const eq = c.field(a, "equipment");
        if (eq == null or eq.?.get(c.zoir) != .struct_literal) {
            const fx: ?zc.Fix = if (eq) |x| try c.setValue(x, "equipment", ".{ .@\"1\" = null, .@\"2\" = null, .@\"3\" = null, .@\"4\" = null, .@\"5\" = null, .@\"6\" = null }") else null;
            try c.addFull(.err, eq orelse a, fx, &.{}, "Set empty slots", "{s}: .equipment has to be a block with slots .@\"1\" to .@\"6\"", .{who});
        } else {
            var odd_keys = false;
            for (eq.?.get(c.zoir).struct_literal.names) |n| {
                const k = n.get(c.zoir);
                if (!(k.len == 1 and k[0] >= '1' and k[0] <= '6')) odd_keys = true;
            }
            for (1..7) |s| {
                const key = [_]u8{@intCast('0' + s)};
                if (c.field(eq.?, &key)) |d| {
                    try c.disc(d, @intCast(s), who);
                } else if (!odd_keys) try c.add(.err, eq.?, .{ .add_null = .{ .line = c.closeLine(eq.?), .k = @intCast(s) } }, "{s}: equipment is missing slot .@\"{d}\" (write .@\"{d}\" = null, for an empty slot)", .{ who, s, s });
            }
            const st = eq.?.get(c.zoir).struct_literal;
            for (st.names, 0..) |n, i| {
                const k = n.get(c.zoir);
                if (!(k.len == 1 and k[0] >= '1' and k[0] <= '6')) {
                    const v = st.vals.at(@intCast(i));
                    // rename it to a missing slot if there is one, otherwise remove it
                    var missing: ?u8 = null;
                    for (1..7) |s2| {
                        const key2 = [_]u8{@intCast('0' + s2)};
                        if (c.field(eq.?, &key2) == null) {
                            missing = @intCast(s2);
                            break;
                        }
                    }
                    const fsp = c.fieldSpan(v);
                    const fx: zc.Fix = if (missing) |m| .{ .rename_field = .{ .line = c.nameLoc(v).line, .from = try sch.fieldText(c.a, k), .to = try sch.fieldText(c.a, &[_]u8{'0' + m}) } } else .{ .replace_range = .{ .first = fsp.first, .last = fsp.last, .text = "" } };
                    try c.addFull(.err, v, fx, &.{}, if (missing != null) "Move it to the empty slot" else "Remove it", "{s}: equipment slot \"{s}\" doesn't exist (slots are 1-6)", .{ who, k });
                }
            }
        }

        // skin_id: 0 (no skin) or one of this character's skins
        if (c.field(a, "skin_id")) |sk| if (c.int(sk)) |id| if (id != 0) {
            const mine: []const u32 = for (zc.skins_data) |e| {
                if (std.mem.eql(u8, e.name, who)) break e.skins;
            } else &.{};
            const ok = for (mine) |x| {
                if (x == id) break true;
            } else false;
            if (!ok) {
                var list: std.ArrayList(u8) = .empty;
                for (mine, 0..) |x, k| {
                    if (k > 0) try list.appendSlice(c.a, ", ");
                    try list.print(c.a, "{d}", .{x});
                }
                const owner: ?[]const u8 = for (zc.skins_data) |e| {
                    if (std.mem.indexOfScalar(u32, e.skins, @intCast(@max(0, @min(id, std.math.maxInt(u32)))))) |_| break e.name;
                } else null;
                try c.addFull(.err, sk, try c.setValue(sk, "skin_id", "0"), &.{}, "Set to 0 (no skin)", "{s}: skin_id {d} {s} ({s}: {s})", .{
                    who,                                                                                    id,
                    if (owner) |o| try std.fmt.allocPrint(c.a, "is {s}'s skin, not {s}'s", .{ o, who }) else "isn't a skin in remielle.exe",
                    who,
                    if (mine.len > 0) try std.fmt.allocPrint(c.a, "0 or {s}", .{list.items}) else "only 0 - no skins",
                });
            }
        };

        // form: one of this character's form names, or null
        if (c.field(a, "form")) |fm| if (fm.get(c.zoir) == .string_literal) {
            const v = fm.get(c.zoir).string_literal;
            const known: ?[]const []const u8 = for (sch.forms) |f| {
                if (std.mem.eql(u8, f.who, who)) break f.names;
            } else null;
            if (known) |names_| {
                if (!zc.strIn(names_, v)) {
                    var list: std.ArrayList(u8) = .empty;
                    var best: ?[]const u8 = null;
                    var bd: usize = 99;
                    for (names_, 0..) |x, k| {
                        if (k > 0) try list.appendSlice(c.a, ", ");
                        try list.print(c.a, "\"{s}\"", .{x});
                        const d = sch.editDistance(v, x);
                        if (d < bd) {
                            bd = d;
                            best = x;
                        }
                    }
                    if (bd > @max(@as(usize, 2), v.len / 3)) best = null;
                    const fx: ?zc.Fix = if (best) |b_| zc.Fix{ .replace_text = .{ .line = c.loc(fm).line, .from = try std.fmt.allocPrint(c.a, "\"{s}\"", .{v}), .to = try std.fmt.allocPrint(c.a, "\"{s}\"", .{b_}) } } else try c.setValue(fm, "form", "null");
                    try c.addFull(.err, fm, fx, &.{}, if (best != null) "Use the closest form" else "Set to null", "{s}: form \"{s}\" isn't one of {s}'s forms ({s}, or null)", .{ who, v, who, list.items });
                }
            } else if (!zc.strIn(&sch.forms_unchecked, who)) {
                // not confirmed what the server does here, so only a check
                try c.addFull(.check, fm, try c.setValue(fm, "form", "null"), &.{}, "Set to null", "{s}: form \"{s}\" - {s} has no forms (only Sunbringer, Aria and Robin do)", .{ who, v, who });
            }
        };

        if (c.field(a, "awake")) |aw| {
            const al_node = c.field(aw, "level");
            const al = c.int(al_node);
            const en_node = c.field(aw, "enabled");
            const enabled = if (en_node) |en| en.get(c.zoir) == .true else false;
            const pm = zc.potMax(who);
            const can = pm != null;
            const max: i64 = pm orelse 0;
            var who_list: std.ArrayList(u8) = .empty;
            for (zc.potentials, 0..) |p, k| {
                if (k > 0) try who_list.appendSlice(c.a, ", ");
                try who_list.appendSlice(c.a, if (std.mem.eql(u8, p.name, "Nekomata")) "Neko" else p.name);
            }
            if (al == null or al.? < 0 or al.? > max) {
                const fix: ?zc.Fix = if (al != null and al_node != null) zc.Fix{ .replace_text = .{ .line = c.loc(al_node.?).line, .from = try std.fmt.allocPrint(c.a, ".level = {d}", .{al.?}), .to = try std.fmt.allocPrint(c.a, ".level = {d}", .{std.math.clamp(al.?, 0, max)}) } } else null;
                try c.add(.err, al_node orelse aw, fix, "avatar {s} has an invalid awake level ({d}, expected 0-{d}){s}", .{ who, al orelse -1, max, if (can) "" else try std.fmt.allocPrint(c.a, " - only {d} characters have Potential ({s})", .{ zc.potentials.len, who_list.items }) });
            }
            if (enabled and !can) {
                const l = c.loc(en_node.?);
                try c.add(.err, en_node.?, .{ .replace_text = .{ .line = l.line, .from = ".enabled = true", .to = ".enabled = false" } }, "avatar {s} awake cannot be enabled - {s} has no Potential", .{ who, who });
            } else if (enabled and al != null and al.? == 0) {
                const l = c.loc(en_node.?);
                try c.addFull(.check, en_node.?, .{ .replace_text = .{ .line = l.line, .from = ".enabled = true", .to = ".enabled = false" } }, &.{}, "Disable it", "{s}: Potential is enabled at level 0", .{who});
            }
            if (en_node) |en| switch (en.get(c.zoir)) {
                .true, .false => {},
                else => try c.addFull(.err, en, try c.setValue(en, "enabled", "false"), &.{}, "Set to false", "{s}: awake .enabled has to be true or false", .{who}),
            };
        }
    }

    /// "too many ... encountered, the limit is 123": counts copies of each disc piece (name + rarity),
    /// equipped and in the inventory. Per piece is an error; per set is only a check (not confirmed).
    pub fn limits(c: *Checker, root: Zoir.Node.Index) error{OutOfMemory}!void {
        var per_piece: std.StringHashMapUnmanaged(u32) = .empty;
        var per_set: std.StringHashMapUnmanaged(u32) = .empty;
        var first_at: std.StringHashMapUnmanaged(Zoir.Node.Index) = .empty;
        // inventory blocks per piece, so extra copies can be removed
        var inv_blocks: std.StringHashMapUnmanaged(std.ArrayList(Zoir.Node.Index)) = .empty;
        const Visit = struct {
            fn disc(cc: *Checker, d: Zoir.Node.Index, pp: *std.StringHashMapUnmanaged(u32), ps: *std.StringHashMapUnmanaged(u32), fa: *std.StringHashMapUnmanaged(Zoir.Node.Index)) error{OutOfMemory}!void {
                if (d.get(cc.zoir) != .struct_literal) return;
                const id = cc.field(d, "id") orelse return;
                const nm = cc.str(cc.field(id, "name")) orelse return;
                const rr = if (cc.field(id, "rarity")) |r| (if (r.get(cc.zoir) == .enum_literal) r.get(cc.zoir).enum_literal.get(cc.zoir) else "?") else "?";
                const key = try std.fmt.allocPrint(cc.a, "{s} .{s}", .{ nm, rr });
                const set_name = if (nm.len > 3 and nm[nm.len - 1] == ']') std.mem.trimEnd(u8, nm[0 .. nm.len - 3], " ") else nm;
                const skey = try std.fmt.allocPrint(cc.a, "{s} .{s}", .{ set_name, rr });
                const g1 = try pp.getOrPut(cc.a, key);
                g1.value_ptr.* = if (g1.found_existing) g1.value_ptr.* + 1 else 1;
                if (!g1.found_existing) try fa.put(cc.a, key, d);
                const g2 = try ps.getOrPut(cc.a, skey);
                g2.value_ptr.* = if (g2.found_existing) g2.value_ptr.* + 1 else 1;
                if (!g2.found_existing) try fa.put(cc.a, skey, d);
            }
        };
        if (c.items(c.field(root, "avatars"))) |al| for (0..al.len) |i| {
            const eq = c.field(al.at(@intCast(i)), "equipment") orelse continue;
            for (1..7) |s| {
                const key = [_]u8{@intCast('0' + s)};
                if (c.field(eq, &key)) |d| try Visit.disc(c, d, &per_piece, &per_set, &first_at);
            }
        };
        if (c.items(c.field(root, "equipment_undressed"))) |el| for (0..el.len) |i| {
            const d = el.at(@intCast(i));
            try Visit.disc(c, d, &per_piece, &per_set, &first_at);
            if (d.get(c.zoir) == .struct_literal) if (c.field(d, "id")) |id| if (c.str(c.field(id, "name"))) |nm| {
                const rr = if (c.field(id, "rarity")) |r| (if (r.get(c.zoir) == .enum_literal) r.get(c.zoir).enum_literal.get(c.zoir) else "?") else "?";
                const g = try inv_blocks.getOrPut(c.a, try std.fmt.allocPrint(c.a, "{s} .{s}", .{ nm, rr }));
                if (!g.found_existing) g.value_ptr.* = .empty;
                try g.value_ptr.append(c.a, d);
            };
        };
        var it = per_piece.iterator();
        while (it.next()) |e| if (e.value_ptr.* >= sch.server_limit) {
            // remove inventory copies (never equipped ones) until the count is under the limit
            var dels: std.ArrayList(zc.Fix) = .empty;
            var extra = e.value_ptr.* - (sch.server_limit - 1);
            if (inv_blocks.get(e.key_ptr.*)) |blocks| {
                var k = blocks.items.len;
                while (k > 0 and extra > 0) : (extra -= 1) {
                    k -= 1;
                    const sp = c.span(blocks.items[k]);
                    try dels.append(c.a, .{ .replace_range = .{ .first = sp.first, .last = sp.last, .text = "" } });
                }
            }
            try c.addFull(.err, first_at.get(e.key_ptr.*).?, if (dels.items.len > 0) zc.Fix{ .multi = dels.items } else null, &.{}, "Remove the extra inventory copies", "too many {s} encountered, the limit is {d} (this file has {d})", .{ e.key_ptr.*, sch.server_limit, e.value_ptr.* });
        };
        var it2 = per_set.iterator();
        while (it2.next()) |e| if (e.value_ptr.* >= sch.server_limit)
            try c.add(.check, first_at.get(e.key_ptr.*).?, null, "{d} discs of {s} - the server has a limit of {d} somewhere for discs; if packing says \"too many ... encountered\", remove some", .{ e.value_ptr.*, e.key_ptr.*, sch.server_limit });
    }

    pub fn disc(c: *Checker, d: Zoir.Node.Index, slot: u8, who: []const u8) !void {
        if (c.isNull(d)) return;
        if (d.get(c.zoir) != .struct_literal) return c.addFull(.err, d, try c.setValue(d, &[_]u8{'0' + @max(slot, 1)}, "null"), &.{}, "Empty this slot (null)", "{s} slot {d}: has to be null or a disc block", .{ who, slot });
        const id = c.field(d, "id");
        const nm_node = if (id) |x| c.field(x, "name") else null;
        if (c.str(nm_node)) |v| {
            if (!zc.strIn(zc.lists.discs, v)) {
                // the server spells some slots with no space before the bracket, others with one
                var alt_buf: [128]u8 = undefined;
                const alt: ?[]const u8 = blk: {
                    if (v.len < 4 or v[v.len - 1] != ']' or v[v.len - 3] != '[') break :blk null;
                    const base = v[0 .. v.len - 3];
                    const tail = v[v.len - 3 ..];
                    if (base.len > 0 and base[base.len - 1] == ' ')
                        break :blk std.fmt.bufPrint(&alt_buf, "{s}{s}", .{ base[0 .. base.len - 1], tail }) catch null
                    else
                        break :blk std.fmt.bufPrint(&alt_buf, "{s} {s}", .{ base, tail }) catch null;
                };
                if (alt != null and zc.strIn(zc.lists.discs, alt.?)) {
                    const to = try c.a.dupe(u8, alt.?);
                    try c.add(.err, nm_node.?, .{ .rename = .{ .line = c.loc(nm_node.?).line, .from = try c.a.dupe(u8, v), .to = to } }, "{s} slot {d}: invalid equipment name \"{s}\" - the server spells it \"{s}\"", .{ who, slot, v, to });
                } else {
                    const sg = try c.suggest(zc.lists.discs, v, c.lineOf(nm_node.?), slot);
                    try c.addFull(.err, nm_node.?, sg.fix, sg.choices, null, "{s} slot {d}: invalid equipment name \"{s}\" (not in Remielle's disc list)", .{ who, slot, v });
                }
            }
            if (slot != 0 and v.len >= 3 and v[v.len - 1] == ']' and v[v.len - 2] != '0' + slot) {
                // same set, right slot, spelled the server's way
                const base = std.mem.trimEnd(u8, v[0 .. v.len - 3], " ");
                var b1: [160]u8 = undefined;
                var b2: [160]u8 = undefined;
                const s1 = std.fmt.bufPrint(&b1, "{s} [{d}]", .{ base, slot }) catch v;
                const s2 = std.fmt.bufPrint(&b2, "{s}[{d}]", .{ base, slot }) catch v;
                const right: ?[]const u8 = if (zc.strIn(zc.lists.discs, s1)) s1 else if (zc.strIn(zc.lists.discs, s2)) s2 else null;
                const fx: ?zc.Fix = if (right) |r| zc.Fix{ .rename = .{ .line = c.lineOf(nm_node.?), .from = try c.a.dupe(u8, v), .to = try c.a.dupe(u8, r) } } else null;
                try c.addFull(.err, nm_node.?, fx, &.{}, if (right != null) "Use the slot's piece of this set" else null, "{s} slot {d}: \"{s}\" is a slot {c} disc", .{ who, slot, v, v[v.len - 2] });
            }
        } else try c.addFull(.err, d, try c.setValue(d, &[_]u8{'0' + @max(slot, 1)}, "null"), &.{}, "Empty this slot (null)", "{s} slot {d}: disc has no .id .name", .{ who, slot });

        if (id) |x| if (c.field(x, "rarity")) |r| switch (r.get(c.zoir)) {
            .enum_literal => |e| {
                const s = e.get(c.zoir);
                if (!(std.mem.eql(u8, s, "s") or std.mem.eql(u8, s, "a") or std.mem.eql(u8, s, "b")))
                    try c.addFull(.err, r, .{ .replace_text = .{ .line = c.lineOf(r), .from = try std.fmt.allocPrint(c.a, ".rarity = .{s}", .{s}), .to = ".rarity = .s" } }, &.{}, "Set rarity .s", "{s} slot {d}: rarity has to be .s, .a or .b", .{ who, slot });
            },
            else => try c.add(.err, r, null, "{s} slot {d}: rarity has to be .s, .a or .b", .{ who, slot }),
        };

        const mk_node = if (c.field(d, "main_property")) |mp| c.field(mp, "key") else null;
        const mk = c.str(mk_node);
        if (mk == null) {
            // offer every main stat this slot can have; slots 1-3 have only one
            var ch: std.ArrayList(zc.Choice) = .empty;
            const mp_node = c.field(d, "main_property");
            if (slot != 0) if (mp_node) |mp| for (zc.main_by_slot[slot - 1]) |k| {
                if (try c.setValue(mp, "main_property", try std.fmt.allocPrint(c.a, ".{{ .key = \"{s}\" }}", .{k}))) |fx| try ch.append(c.a, .{ .label = k, .fix = fx });
            };
            try c.addFull(.err, d, if (slot != 0 and slot <= 3 and ch.items.len > 0) ch.items[0].fix else null, ch.items, null, "{s} slot {d}: disc has no main stat key{s}", .{ who, slot, if (ch.items.len > 0 and slot > 3) " - pick one" else "" });
        } else if (slot != 0 and !zc.strIn(zc.main_by_slot[slot - 1], mk.?)) {
            const sev: zc.Severity = if (slot > 3) .check else .err;
            var ch: std.ArrayList(zc.Choice) = .empty;
            // In the inventory the slot comes from the name. HP/ATK/DEF only roll on slots 1/2/3,
            // so for those the name is the part that's wrong: offer the right piece of the set first.
            const implied: u8 = if (std.mem.eql(u8, mk.?, "HP")) 1 else if (std.mem.eql(u8, mk.?, "ATK")) 2 else if (std.mem.eql(u8, mk.?, "DEF")) 3 else 0;
            if (std.mem.eql(u8, who, "inventory") and implied != 0) if (c.str(nm_node)) |v| if (v.len >= 3 and v[v.len - 1] == ']') {
                const base = std.mem.trimEnd(u8, v[0 .. v.len - 3], " ");
                var b1: [160]u8 = undefined;
                var b2: [160]u8 = undefined;
                const s1 = std.fmt.bufPrint(&b1, "{s} [{d}]", .{ base, implied }) catch v;
                const s2 = std.fmt.bufPrint(&b2, "{s}[{d}]", .{ base, implied }) catch v;
                if (if (zc.strIn(zc.lists.discs, s1)) s1 else if (zc.strIn(zc.lists.discs, s2)) s2 else null) |right|
                    try ch.append(c.a, .{ .label = try std.fmt.allocPrint(c.a, "It's a slot {d} disc: {s}", .{ implied, right }), .fix = .{ .rename = .{ .line = c.lineOf(nm_node.?), .from = try c.a.dupe(u8, v), .to = try c.a.dupe(u8, right) } } });
            };
            // If a substat already has this main stat, the disc can't really be that slot: fix the main stat instead.
            var sub_has_main = false;
            if (c.field(d, "sub_properties")) |spp| for (1..5) |k| {
                const key = [_]u8{@intCast('0' + k)};
                if (c.field(spp, &key)) |sx| if (c.str(c.field(sx, "key"))) |sk| if (std.mem.eql(u8, sk, mk.?)) {
                    sub_has_main = true;
                };
            };
            if (sub_has_main and ch.items.len > 0) ch.items.len = 0;
            for (zc.main_by_slot[slot - 1]) |k| try ch.append(c.a, .{ .label = k, .fix = .{ .rename = .{ .line = c.lineOf(mk_node.?), .from = try c.a.dupe(u8, mk.?), .to = k } } });
            try c.addFull(sev, mk_node.?, if (slot <= 3) ch.items[0].fix else null, ch.items, null, "{s} slot {d}: main stat \"{s}\" can't roll on slot {d}{s}", .{ who, slot, mk.?, slot, if (slot > 3) " - pick one" else "" });
        }

        const sp = c.field(d, "sub_properties") orelse {
            const dsp = c.span(d);
            const ind = rep.indentOf(zc.lineText(c.tree.source, dsp.last)) + 4;
            const fx: ?zc.Fix = if (dsp.first != dsp.last) zc.Fix{ .insert_line = .{ .line = dsp.last, .text = try std.fmt.allocPrint(c.a, "{s}.sub_properties = .{{ .@\"1\" = null, .@\"2\" = null, .@\"3\" = null, .@\"4\" = null }},", .{try rep.spaces(c.a, ind)}) } } else null;
            return c.addFull(.err, d, fx, &.{}, "Add empty substats", "{s} slot {d}: disc has no .sub_properties block", .{ who, slot });
        };
        if (sp.get(c.zoir) != .struct_literal and sp.get(c.zoir) != .empty_literal) return c.addFull(.err, sp, try c.setValue(sp, "sub_properties", ".{ .@\"1\" = null, .@\"2\" = null, .@\"3\" = null, .@\"4\" = null }"), &.{}, "Set empty substats", "{s} slot {d}: .sub_properties has to be a block", .{ who, slot });
        var keys: [4][]const u8 = undefined;
        var nk: usize = 0;
        var plus: i64 = 0;
        for (1..5) |k| {
            const key = [_]u8{@intCast('0' + k)};
            const s = c.field(sp, &key) orelse {
                try c.add(.err, sp, .{ .add_null = .{ .line = c.closeLine(sp), .k = @intCast(k) } }, "{s} slot {d}: substat .@\"{d}\" is missing - write .@\"{d}\" = null, for an empty one", .{ who, slot, k, k });
                continue;
            };
            if (c.isNull(s)) continue;
            const sk_node = c.field(s, "key");
            if (c.str(sk_node)) |sk| {
                const bad_key = !zc.strIn(&zc.sub_keys, sk);
                const same_main = mk != null and std.mem.eql(u8, sk, mk.?);
                const dup = zc.strIn(keys[0..nk], sk);
                // only build the pick list when this substat has a problem (it scans the file)
                var other: std.ArrayList(zc.Choice) = .empty;
                if (bad_key or same_main or dup) {
                    // substats this disc doesn't have yet (and that aren't its main stat), plus "empty it"
                    for (zc.sub_keys) |x| {
                        if (mk != null and std.mem.eql(u8, x, mk.?)) continue;
                        if (zc.strIn(keys[0..nk], x) or std.mem.eql(u8, x, sk)) continue;
                        try other.append(c.a, .{ .label = x, .fix = .{ .rename = .{ .line = c.lineOf(sk_node.?), .from = try c.a.dupe(u8, sk), .to = x } } });
                    }
                    if (try c.setValue(s, &key, "null")) |tn| try other.append(c.a, .{ .label = "Empty it (null)", .fix = tn });
                }
                if (bad_key) {
                    const sg = try c.suggest(&zc.sub_keys, sk, c.lineOf(sk_node.?), 0);
                    try c.addFull(.err, sk_node.?, sg.fix, other.items, null, "{s} slot {d}: \"{s}\" isn't a substat", .{ who, slot, sk });
                }
                if (same_main) try c.addFull(.check, sk_node.?, null, other.items, null, "{s} slot {d}: substat {d} is the same as the main stat ({s}) - the game never rolls that; pick another", .{ who, slot, k, sk });
                if (dup) try c.addFull(.check, sk_node.?, null, other.items, null, "{s} slot {d}: substat {s} appears twice - the game never rolls that; pick another", .{ who, slot, sk });
                keys[nk] = sk;
                nk += 1;
            } else try c.addFull(.err, s, try c.setValue(s, &key, "null"), &.{}, "Empty it (null)", "{s} slot {d}: substat {d} has no .key", .{ who, slot, k });
            const pn = c.field(s, "+");
            const pv = c.int(pn);
            if (pv == null or pv.? < 0 or pv.? > 5) {
                try c.add(.err, pn orelse s, if (pv != null) zc.Fix{ .plus = .{ .line = c.loc(pn.?).line } } else null, "{s} slot {d}: substat {d} .@\"+\" has to be 0-5", .{ who, slot, k });
            } else plus += pv.?;
        }
        if (plus > 5) {
            // lower the biggest upgrades until the total is 5
            var pl: [4]i64 = .{ 0, 0, 0, 0 };
            var pnodes: [4]?Zoir.Node.Index = .{ null, null, null, null };
            for (1..5) |k| {
                const key = [_]u8{@intCast('0' + k)};
                if (c.field(sp, &key)) |s| if (c.field(s, "+")) |pn| if (c.int(pn)) |pv| {
                    pl[k - 1] = pv;
                    pnodes[k - 1] = pn;
                };
            }
            var total = plus;
            const orig = pl;
            while (total > 5) {
                var bi: usize = 0;
                for (0..4) |k| if (pl[k] > pl[bi]) {
                    bi = k;
                };
                pl[bi] -= 1;
                total -= 1;
            }
            var edits: std.ArrayList(zc.Fix) = .empty;
            for (0..4) |k| if (pl[k] != orig[k]) if (pnodes[k]) |pn| try edits.append(c.a, .{ .replace_text = .{ .line = c.lineOf(pn), .from = try std.fmt.allocPrint(c.a, ".@\"+\" = {d}", .{orig[k]}), .to = try std.fmt.allocPrint(c.a, ".@\"+\" = {d}", .{pl[k]}) } });
            try c.addFull(.check, sp, if (edits.items.len > 0) zc.Fix{ .multi = edits.items } else null, &.{}, "Lower to 5 upgrades", "{s} slot {d}: substats have {d} upgrades in total - a max-level disc only gets 5", .{ who, slot, plus });
        }
    }
};
