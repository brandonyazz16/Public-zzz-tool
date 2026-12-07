//! The server exe's game tables, read by their real layout.
//!
//! The server (Remielle / Cecilia - open source) builds its game tables into the exe in one
//! format: [row count][one offset per column][the columns, one after another][strings]. Its
//! source says which tables there are and what each column is (src/templates.zig), and how a
//! player .zon looks (src/Player/Zon.zig). With that "layout" every table is found in the exe
//! by its header and every column is read by name - no guessing from shapes.
//!
//! Where the layout comes from, first that works:
//!   1. the source folder the owner picked (newest; row counts from its assets)
//!   2. the copy saved the last time a source folder was read (source-layout.json)
//!   3. the copy built into the app (layout_builtin.json, from the source at build time)
//! A table none of them fits stays with the old shape-based reading (exe_data.zig).

const std = @import("std");
const exe_data = @import("exe_data.zig");

pub const Field = struct { name: []const u8, size: u32, @"align": u32 };

pub const Table = struct {
    name: []const u8,
    file: []const u8,
    key: []const u8,
    fields: []const Field,
    /// rows: from the source folder's asset, or as found in the exe last time (0 = not known)
    count: u32 = 0,
    /// the first row's first two columns as found in the exe last time (hex), to tell tables
    /// with the same shape apart when the row count changed
    first: []const u8 = "",
};

/// The .zon fields the server reads for one kind of block (the checker's names for blocks).
pub const ZonBlock = struct { kind: []const u8, fields: []const []const u8 };

pub const Layout = struct {
    version: u32 = 1,
    /// "source folder", "saved copy" or "built in"
    from: []const u8 = "",
    tables: []const Table,
    zon: []const ZonBlock = &.{},
};

// ---------------------------------------------------------------- reading the source

fn indentOf(l: []const u8) usize {
    var i: usize = 0;
    while (i < l.len and l[i] == ' ') i += 1;
    return i;
}

/// `name: Type,` (a field, not a declaration) - returns name and type.
fn fieldLine(l: []const u8) ?struct { name: []const u8, ty: []const u8 } {
    const t = std.mem.trim(u8, l, " \t\r");
    if (t.len < 4 or t[t.len - 1] != ',') return null;
    if (std.mem.startsWith(u8, t, "pub ") or std.mem.startsWith(u8, t, "const ") or std.mem.startsWith(u8, t, "//")) return null;
    const colon = std.mem.indexOf(u8, t, ": ") orelse return null;
    const name = t[0..colon];
    if (name.len == 0) return null;
    if (name[0] == '@') {
        if (name.len < 4 or name[1] != '"' or name[name.len - 1] != '"') return null;
    } else for (name) |ch| if (!(std.ascii.isAlphanumeric(ch) or ch == '_')) return null;
    const ty = std.mem.trim(u8, t[colon + 2 .. t.len - 1], " ");
    if (ty.len == 0 or std.mem.indexOfScalar(u8, ty, '=') != null or std.mem.indexOfScalar(u8, ty, '(') != null) return null;
    return .{ .name = if (name[0] == '@') name[2 .. name.len - 1] else name, .ty = ty };
}

const Size = struct { size: u32, @"align": u32 };

/// Byte size of a column type, from the source (0 = unknown).
fn typeSize(src: []const u8, ty: []const u8, depth: u8) Size {
    if (depth > 6) return .{ .size = 0, .@"align" = 1 };
    if (ty.len > 2 and ty[0] == '[') {
        const close = std.mem.indexOfScalar(u8, ty, ']') orelse return .{ .size = 0, .@"align" = 1 };
        const n = std.fmt.parseInt(u32, ty[1..close], 10) catch return .{ .size = 0, .@"align" = 1 };
        const e = typeSize(src, ty[close + 1 ..], depth + 1);
        return .{ .size = e.size * n, .@"align" = e.@"align" };
    }
    const base = [_]struct { n: []const u8, s: Size }{
        .{ .n = "u8", .s = .{ .size = 1, .@"align" = 1 } },   .{ .n = "i8", .s = .{ .size = 1, .@"align" = 1 } },
        .{ .n = "bool", .s = .{ .size = 1, .@"align" = 1 } }, .{ .n = "u16", .s = .{ .size = 2, .@"align" = 2 } },
        .{ .n = "i16", .s = .{ .size = 2, .@"align" = 2 } },  .{ .n = "u32", .s = .{ .size = 4, .@"align" = 4 } },
        .{ .n = "i32", .s = .{ .size = 4, .@"align" = 4 } },  .{ .n = "f32", .s = .{ .size = 4, .@"align" = 4 } },
        .{ .n = "u64", .s = .{ .size = 8, .@"align" = 8 } },  .{ .n = "i64", .s = .{ .size = 8, .@"align" = 8 } },
        .{ .n = "f64", .s = .{ .size = 8, .@"align" = 8 } },  .{ .n = "String", .s = .{ .size = 4, .@"align" = 4 } },
    };
    for (base) |b| if (std.mem.eql(u8, b.n, ty)) return b.s;
    // a named type: its last part ("PropertyValue.Optional" -> "Optional"), defined in the source
    const last = if (std.mem.lastIndexOfScalar(u8, ty, '.')) |d| ty[d + 1 ..] else ty;
    var lines = std.mem.splitScalar(u8, src, '\n');
    while (lines.next()) |l| {
        const t = std.mem.trim(u8, l, " \t\r");
        if (!std.mem.startsWith(u8, t, "pub const ")) continue;
        const rest = t["pub const ".len..];
        if (!std.mem.startsWith(u8, rest, last) or rest.len <= last.len + 3 or !std.mem.startsWith(u8, rest[last.len..], " = ")) continue;
        const def = rest[last.len + 3 ..];
        if (std.mem.startsWith(u8, def, "enum(")) {
            const close = std.mem.indexOfScalar(u8, def, ')') orelse continue;
            const s = typeSize(src, def[5..close], depth + 1);
            if (s.size > 0) return s;
        } else if (std.mem.startsWith(u8, def, "extern struct {")) {
            // its fields: the lines right after, one level deeper
            const ind = indentOf(l);
            var off: u32 = 0;
            var al: u32 = 1;
            while (lines.next()) |fl| {
                if (std.mem.trim(u8, fl, " \t\r").len == 0) break;
                if (indentOf(fl) != ind + 4) break;
                const f = fieldLine(fl) orelse break;
                const s = typeSize(src, f.ty, depth + 1);
                if (s.size == 0) return .{ .size = 0, .@"align" = 1 };
                off = std.mem.alignForward(u32, off, s.@"align") + s.size;
                al = @max(al, s.@"align");
            }
            if (off > 0) return .{ .size = std.mem.alignForward(u32, off, al), .@"align" = al };
        }
    }
    return .{ .size = 0, .@"align" = 1 };
}

/// The tables in the source's src/templates.zig. Tables with a column of a type this can't size
/// are left out (they're read the old way).
pub fn parseTemplates(a: std.mem.Allocator, src: []const u8) ![]Table {
    var out: std.ArrayList(Table) = .empty;
    var lines: std.ArrayList([]const u8) = .empty;
    var it = std.mem.splitScalar(u8, src, '\n');
    while (it.next()) |l| try lines.append(a, std.mem.trimEnd(u8, l, "\r"));
    const L = lines.items;
    var i: usize = 0;
    while (i + 1 < L.len) : (i += 1) {
        const t = std.mem.trim(u8, L[i + 1], " ");
        if (!std.mem.startsWith(u8, std.mem.trim(u8, L[i], " "), "pub const ") or !std.mem.startsWith(u8, t, "pub const Table = TemplateTb(")) continue;
        // pub const Table = TemplateTb(Name, "File", .key);
        const q1 = std.mem.indexOfScalar(u8, t, '"') orelse continue;
        const q2 = std.mem.indexOfScalarPos(u8, t, q1 + 1, '"') orelse continue;
        const dot = std.mem.indexOfScalarPos(u8, t, q2, '.') orelse continue;
        const close = std.mem.indexOfScalarPos(u8, t, dot, ')') orelse continue;
        const comma = std.mem.indexOfScalar(u8, t, ',') orelse continue;
        const name = std.mem.trim(u8, t["pub const Table = TemplateTb(".len..comma], " ");
        var file = t[q1 + 1 .. q2];
        if (std.mem.lastIndexOfScalar(u8, file, '/')) |s| file = file[s + 1 ..];
        if (std.mem.endsWith(u8, file, ".bin")) file = file[0 .. file.len - 4];
        const key = t[dot + 1 .. close];
        // the columns: the field lines after the `table` line (and a blank line)
        var j = i + 2;
        while (j < L.len and !std.mem.startsWith(u8, std.mem.trim(u8, L[j], " "), "pub const table")) : (j += 1) {}
        j += 1;
        while (j < L.len and std.mem.trim(u8, L[j], " ").len == 0) j += 1;
        var fields: std.ArrayList(Field) = .empty;
        var ok = true;
        while (j < L.len) : (j += 1) {
            if (indentOf(L[j]) != indentOf(L[i]) + 4) break;
            const f = fieldLine(L[j]) orelse break;
            const s = typeSize(src, f.ty, 0);
            if (s.size == 0) ok = false;
            try fields.append(a, .{ .name = try a.dupe(u8, f.name), .size = s.size, .@"align" = s.@"align" });
        }
        if (!ok or fields.items.len == 0) continue;
        try out.append(a, .{ .name = try a.dupe(u8, name), .file = try a.dupe(u8, file), .key = try a.dupe(u8, key), .fields = fields.items });
    }
    return out.items;
}

/// The checker's block names and the source's struct for each (src/Player/Zon.zig).
const zon_structs = [_]struct { kind: []const u8, path: []const u8 }{
    .{ .kind = "root", .path = "" },                          .{ .kind = "role", .path = "Role" },
    .{ .kind = "time", .path = "Time" },                      .{ .kind = "main_city", .path = "MainCity" },
    .{ .kind = "avatar", .path = "Avatar" },                  .{ .kind = "weapon", .path = "Weapon" },
    .{ .kind = "awake", .path = "Avatar.Awake" },             .{ .kind = "equipment", .path = "Avatar.EquipmentSlots" },
    .{ .kind = "disc", .path = "Equipment" },                 .{ .kind = "disc_id", .path = "Equipment.Id" },
    .{ .kind = "main_prop", .path = "Equipment.MainProperty" }, .{ .kind = "subs", .path = "Equipment.SubProperties" },
    .{ .kind = "sub", .path = "Equipment.SubProperty" },
};

/// The .zon fields per block, from the source's src/Player/Zon.zig.
pub fn parseZon(a: std.mem.Allocator, src: []const u8) ![]ZonBlock {
    // struct path -> fields
    var paths: std.ArrayList([]const u8) = .empty;
    var fields: std.ArrayList(std.ArrayList([]const u8)) = .empty;
    try paths.append(a, "");
    try fields.append(a, .empty);
    const Open = struct { indent: usize, idx: usize };
    var stack: std.ArrayList(Open) = .empty;
    var it = std.mem.splitScalar(u8, src, '\n');
    while (it.next()) |raw| {
        const l = std.mem.trimEnd(u8, raw, "\r");
        const t = std.mem.trim(u8, l, " ");
        const ind = indentOf(l);
        // closes
        while (stack.items.len > 0 and ind == stack.items[stack.items.len - 1].indent and std.mem.startsWith(u8, t, "}")) _ = stack.pop();
        if (std.mem.startsWith(u8, t, "pub const ") and std.mem.endsWith(u8, t, "= struct {")) {
            const name = std.mem.trim(u8, t["pub const ".len .. t.len - "= struct {".len], " ");
            // only structs nested in structs we track (or top level) have a path
            const parent: ?usize = if (stack.items.len == 0) (if (ind == 0) @as(?usize, 0) else null) else if (ind == stack.items[stack.items.len - 1].indent + 4) stack.items[stack.items.len - 1].idx else null;
            if (parent) |p| {
                const path = if (p == 0) try a.dupe(u8, name) else try std.fmt.allocPrint(a, "{s}.{s}", .{ paths.items[p], name });
                try paths.append(a, path);
                try fields.append(a, .empty);
                try stack.append(a, .{ .indent = ind, .idx = paths.items.len - 1 });
            }
            continue;
        }
        if (std.mem.startsWith(u8, t, "pub const ") or std.mem.startsWith(u8, t, "const ")) continue;
        const f = fieldLine(l) orelse continue;
        if (stack.items.len > 0) {
            const top = stack.items[stack.items.len - 1];
            if (ind == top.indent + 4) try fields.items[top.idx].append(a, try a.dupe(u8, f.name));
        } else if (ind == 0) {
            try fields.items[0].append(a, try a.dupe(u8, f.name));
        }
    }
    var out: std.ArrayList(ZonBlock) = .empty;
    for (zon_structs) |z| for (paths.items, 0..) |p, k| if (std.mem.eql(u8, p, z.path) and fields.items[k].items.len > 0) {
        try out.append(a, .{ .kind = z.kind, .fields = fields.items[k].items });
        break;
    };
    return out.items;
}

/// Rows in one of the source's table assets (assets/TemplateTb/<file>.bin - a FlatBuffer whose
/// root's first field is the list of rows), or in an already converted table (textmap.bin).
pub fn assetCount(bytes: []const u8) ?u32 {
    if (bytes.len < 16) return null;
    const rd = struct {
        fn u(b: []const u8, at: usize) ?u32 {
            return if (at + 4 <= b.len) std.mem.readInt(u32, b[at..][0..4], .little) else null;
        }
    }.u;
    const root = rd(bytes, 0) orelse return null;
    const so = rd(bytes, root) orelse return null;
    const vt = @as(i64, root) - @as(i64, @as(i32, @bitCast(so)));
    if (vt < 0 or vt + 6 > bytes.len) return null;
    const v: usize = @intCast(vt);
    const vsz = std.mem.readInt(u16, bytes[v..][0..2], .little);
    if (vsz < 6) return null;
    const f0 = std.mem.readInt(u16, bytes[v + 4 ..][0..2], .little);
    if (f0 == 0) return 0;
    const rel = rd(bytes, root + f0) orelse return null;
    return rd(bytes, root + f0 + rel);
}

/// Reads a source folder: its table layouts with row counts, and its .zon fields.
/// error.NotSourceFolder when it doesn't look like the server's source.
pub fn fromFolder(a: std.mem.Allocator, io: std.Io, dir: []const u8) !Layout {
    const tpl = std.Io.Dir.cwd().readFileAlloc(io, try std.fs.path.join(a, &.{ dir, "src", "templates.zig" }), a, .limited(8 << 20)) catch return error.NotSourceFolder;
    const zon = std.Io.Dir.cwd().readFileAlloc(io, try std.fs.path.join(a, &.{ dir, "src", "Player", "Zon.zig" }), a, .limited(8 << 20)) catch return error.NotSourceFolder;
    const tables = try parseTemplates(a, tpl);
    if (tables.len == 0) return error.NotSourceFolder;
    for (tables) |*t| {
        const p = if (std.mem.eql(u8, t.file, "textmap"))
            try std.fs.path.join(a, &.{ dir, "assets", "textmap.bin" })
        else
            try std.fs.path.join(a, &.{ dir, "assets", "TemplateTb", try std.fmt.allocPrint(a, "{s}.bin", .{t.file}) });
        const bytes = std.Io.Dir.cwd().readFileAlloc(io, p, a, .limited(64 << 20)) catch continue;
        t.count = if (std.mem.eql(u8, t.file, "textmap"))
            (if (bytes.len >= 4) std.mem.readInt(u32, bytes[0..4], .little) else 0)
        else
            assetCount(bytes) orelse 0;
    }
    return .{ .from = "source folder", .tables = tables, .zon = try parseZon(a, zon) };
}

// ---------------------------------------------------------------- finding tables in the exe

pub const Found = struct {
    table: Table,
    /// where the table starts in the exe (its row count)
    at: usize,
    count: u32,
    /// how it was found: its known row count, its first row, or its layout alone
    how: enum { count, first_row, layout },

    fn dataStart(f: Found) usize {
        return std.mem.alignForward(usize, f.at + 4 + 4 * f.table.fields.len, f.table.fields[0].@"align");
    }

    /// A column's bytes (count * size), by name.
    pub fn column(f: Found, bytes: []const u8, name: []const u8) ?[]const u8 {
        for (f.table.fields, 0..) |fd, k| if (std.mem.eql(u8, fd.name, name)) {
            const off = std.mem.readInt(u32, bytes[f.at + 4 + 4 * k ..][0..4], .little);
            const s = f.dataStart() + off;
            const e = s + @as(usize, fd.size) * f.count;
            return if (e <= bytes.len) bytes[s..e] else null;
        };
        return null;
    }

    pub fn size(f: Found, name: []const u8) u32 {
        for (f.table.fields) |fd| if (std.mem.eql(u8, fd.name, name)) return fd.size;
        return 0;
    }

    /// A 4-byte column value at a row (u32 / i32 / String / enum).
    pub fn word(f: Found, bytes: []const u8, name: []const u8, row: usize) ?u32 {
        const c = f.column(bytes, name) orelse return null;
        const s = f.size(name);
        if (row >= f.count or s < 4) return null;
        return std.mem.readInt(u32, c[row * s ..][0..4], .little);
    }

    /// A 1-byte column value at a row (bool).
    pub fn byte(f: Found, bytes: []const u8, name: []const u8, row: usize) ?u8 {
        const c = f.column(bytes, name) orelse return null;
        if (row >= f.count or f.size(name) != 1) return null;
        return c[row];
    }

    /// A String column's text at a row.
    pub fn string(f: Found, bytes: []const u8, name: []const u8, row: usize) ?[]const u8 {
        const v = f.word(bytes, name, row) orelse return null;
        if (v == std.math.maxInt(u32)) return "";
        const last = f.table.fields[f.table.fields.len - 1];
        const loff = std.mem.readInt(u32, bytes[f.at + 4 + 4 * (f.table.fields.len - 1) ..][0..4], .little);
        const st = f.dataStart() + loff + @as(usize, last.size) * f.count + v;
        if (st >= bytes.len) return null;
        const e = std.mem.indexOfScalarPos(u8, bytes, st, 0) orelse return null;
        return bytes[st..e];
    }
};

fn rd32(bytes: []const u8, at: usize) u32 {
    return std.mem.readInt(u32, bytes[at..][0..4], .little);
}

/// The header a table with `count` rows has: does the exe have it at `at`?
fn headerAt(bytes: []const u8, at: usize, t: Table, count: u32) bool {
    const n = t.fields.len;
    if (at + 8 + 4 * n > bytes.len) return false;
    var off: u64 = 0;
    for (t.fields, 0..) |f, k| {
        off = std.mem.alignForward(u64, off, f.@"align");
        if (rd32(bytes, at + 4 + 4 * k) != off) return false;
        off += @as(u64, f.size) * count;
    }
    // one more matching offset means a table with more columns
    if (rd32(bytes, at + 4 + 4 * n) == std.mem.alignForward(u64, off, 4)) return false;
    // the columns fit in the exe
    return std.mem.alignForward(u64, at + 4 + 4 * n, t.fields[0].@"align") + off <= bytes.len;
}

/// The first row's first two columns, as hex (what a saved copy remembers).
pub fn firstRow(a: std.mem.Allocator, bytes: []const u8, f: Found) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (f.table.fields[0..@min(2, f.table.fields.len)], 0..) |fd, k| {
        if (k > 0) try out.append(a, '|');
        const c = f.column(bytes, fd.name) orelse return "";
        const n = @min(fd.size, 8);
        if (c.len < n) return "";
        for (c[0..n]) |b| try out.print(a, "{x:0>2}", .{b});
    }
    return out.items;
}

/// Finds one table in the exe. null when it isn't there, or not only once.
pub fn locate(a: std.mem.Allocator, bytes: []const u8, t: Table) ?Found {
    if (t.fields.len < 2) return null; // one column: too many look-alikes
    const s0: u64 = t.fields[0].size;
    var hit: ?Found = null;
    var hits: usize = 0;
    // 1. its known row count
    if (t.count > 0) {
        var i: usize = 0;
        while (i + 12 <= bytes.len) : (i += 4) {
            if (rd32(bytes, i) != t.count or rd32(bytes, i + 4) != 0) continue;
            if (!headerAt(bytes, i, t, t.count)) continue;
            hits += 1;
            hit = .{ .table = t, .at = i, .count = t.count, .how = .count };
        }
        if (hits == 1) return hit;
    }
    // 2. any row count, the same first row as last time (or 3. the layout alone)
    for ([_]bool{ true, false }) |by_first| {
        if (by_first and t.first.len == 0) continue;
        hits = 0;
        hit = null;
        var i: usize = 0;
        while (i + 12 <= bytes.len) : (i += 4) {
            if (rd32(bytes, i + 4) != 0) continue;
            const c = rd32(bytes, i);
            if (c == 0 or c > 2_000_000) continue;
            if (t.fields.len > 1 and rd32(bytes, i + 8) != std.mem.alignForward(u64, s0 * c, t.fields[1].@"align")) continue;
            if (!headerAt(bytes, i, t, c)) continue;
            const f: Found = .{ .table = t, .at = i, .count = c, .how = if (by_first) .first_row else .layout };
            if (by_first) {
                const fr = firstRow(a, bytes, f) catch continue;
                if (!std.mem.eql(u8, fr, t.first)) continue;
            }
            hits += 1;
            hit = f;
        }
        if (hits == 1) return hit;
    }
    return null;
}

/// Every table of the layout that's in the exe once.
pub fn locateAll(a: std.mem.Allocator, bytes: []const u8, layout: Layout) ![]Found {
    var out: std.ArrayList(Found) = .empty;
    for (layout.tables) |t| if (locate(a, bytes, t)) |f| try out.append(a, f);
    return out.items;
}

pub fn get(found: []const Found, name: []const u8) ?Found {
    for (found) |f| if (std.mem.eql(u8, f.table.name, name)) return f;
    return null;
}

/// The layout to save: what was found in this exe (row counts and first rows) for next time.
pub fn remember(a: std.mem.Allocator, bytes: []const u8, layout: Layout, found: []const Found) !Layout {
    const ts = try a.alloc(Table, layout.tables.len);
    for (layout.tables, 0..) |t, k| {
        ts[k] = t;
        if (get(found, t.name)) |f| {
            ts[k].count = f.count;
            ts[k].first = try firstRow(a, bytes, f);
        }
    }
    return .{ .version = layout.version, .from = layout.from, .tables = ts, .zon = layout.zon };
}

// ---------------------------------------------------------------- what the app reads from them

/// An agent id (1011 Anby ... 9999); a look-alike table from another version usually has others.
fn agentId(v: u32) bool {
    return v >= 1000 and v < 10_000;
}

/// Which entrance each battle zone belongs to (ZoneInfo: id, entrance_id): 9-11 = Deadly
/// Assault floors (normal), 16-19 = Deadly Assault adversity, 1-4 / 13-14 = Shiyu Defense.
/// One pair per zone id (the first row of each).
pub fn zoneEntrances(a: std.mem.Allocator, bytes: []const u8, found: []const Found) ?[]exe_data.Zone {
    const f = get(found, "ZoneInfo") orelse return null;
    var out: std.ArrayList(exe_data.Zone) = .empty;
    for (0..f.count) |r| {
        const id = f.word(bytes, "id", r) orelse return null;
        const e = f.word(bytes, "entrance_id", r) orelse return null;
        if (out.items.len > 0 and out.items[out.items.len - 1].id == id) continue;
        out.append(a, .{ .entrance = e, .id = id }) catch return null;
    }
    return out.items;
}

/// The characters a .zon can name, exactly as the server builds the list: every unlockable row of
/// AvatarBase, named by the exe's text for its code name, or by the code name itself when the exe
/// has no text for it (Avatar_Female_Size03_Kafka_En). Null when the table can't be read.
pub fn characterNames(a: std.mem.Allocator, bytes: []const u8, found: []const Found) ?[]const []const u8 {
    const f = get(found, "AvatarBase") orelse return null;
    var out: std.ArrayList([]const u8) = .empty;
    for (0..f.count) |r| {
        const unlock = f.byte(bytes, "unlockable", r) orelse return null;
        if (unlock == 0) continue;
        const code = f.string(bytes, "code_name", r) orelse return null;
        if (code.len == 0) continue;
        out.append(a, exe_data.textFor(bytes, code) orelse code) catch return null;
    }
    return out.items;
}

/// Skins (AvatarSkinBase: id, avatar_id).
pub fn skins(a: std.mem.Allocator, bytes: []const u8, found: []const Found) ?[]exe_data.Skin {
    const f = get(found, "AvatarSkinBase") orelse return null;
    const out = a.alloc(exe_data.Skin, f.count) catch return null;
    for (0..f.count) |r| out[r] = .{ .id = f.word(bytes, "id", r) orelse return null, .owner = f.word(bytes, "avatar_id", r) orelse return null };
    for (out) |k| if (!agentId(k.owner)) return null;
    return out;
}

/// Potential (AvatarSpecialAwaken: avatar_id, index = level): the highest level per agent.
pub fn potential(a: std.mem.Allocator, bytes: []const u8, found: []const Found) ?[]exe_data.Potential {
    const f = get(found, "AvatarSpecialAwaken") orelse return null;
    var out: std.ArrayList(exe_data.Potential) = .empty;
    for (0..f.count) |r| {
        const av = f.word(bytes, "avatar_id", r) orelse return null;
        const lv = f.word(bytes, "index", r) orelse return null;
        if (!agentId(av) or lv < 1 or lv > 20) return null;
        if (out.items.len > 0 and out.items[out.items.len - 1].avatar == av) {
            out.items[out.items.len - 1].max = @max(out.items[out.items.len - 1].max, lv);
        } else out.append(a, .{ .avatar = av, .max = lv }) catch return null;
    }
    return out.items;
}

/// Core skill stats (AvatarPassiveSkill: avatar_id, min_passive_skill_level, two properties).
pub fn cores(a: std.mem.Allocator, bytes: []const u8, found: []const Found) ?[]exe_data.Core {
    const f = get(found, "AvatarPassiveSkill") orelse return null;
    // the properties column: [2]{ id, value }
    var prop_col: ?[]const u8 = null;
    for (f.table.fields) |fd| if (fd.size == 16) {
        prop_col = f.column(bytes, fd.name);
    };
    const pc = prop_col orelse return null;
    const out = a.alloc(exe_data.Core, f.count) catch return null;
    for (0..f.count) |r| out[r] = .{
        .id = f.word(bytes, "avatar_id", r) orelse return null,
        .level = @intCast((f.word(bytes, "min_passive_skill_level", r) orelse return null) & 0xff),
        .stat1 = rd32(pc, 16 * r),
        .val1 = rd32(pc, 16 * r + 4),
        .stat2 = rd32(pc, 16 * r + 8),
        .val2 = rd32(pc, 16 * r + 12),
    };
    for (out) |c| if (!agentId(c.id) or c.level < 1 or c.level > 20) return null;
    return out;
}

/// Level-60 stats (AvatarBattle + AvatarLevelAdvance rank 6): level 1 + growth * 59 / 10000 +
/// the rank-6 bonus, as the game does. Only the agents `ids` lists (the playable ones).
pub fn stats(a: std.mem.Allocator, bytes: []const u8, found: []const Found, ids: []const u32) ?[]exe_data.Stats {
    const b = get(found, "AvatarBattle") orelse return null;
    const adv = get(found, "AvatarLevelAdvance") orelse return null;
    var out: std.ArrayList(exe_data.Stats) = .empty;
    for (ids) |id| {
        const r = for (0..b.count) |k| {
            if (b.word(bytes, "id", k) == id) break k;
        } else continue;
        if ((b.word(bytes, "hp_max", r) orelse 0) == 0 or (b.word(bytes, "attack", r) orelse 0) == 0) return null;
        var add = [3]u32{ 0, 0, 0 };
        for (0..adv.count) |k| if (adv.word(bytes, "avatar_id", k) == id and adv.word(bytes, "id", k) == 6) {
            add = .{ adv.word(bytes, "hp_max", k) orelse 0, adv.word(bytes, "attack", k) orelse 0, adv.word(bytes, "defence", k) orelse 0 };
        };
        const w = struct {
            fn v(t: Found, by: []const u8, n: []const u8, row: usize) u32 {
                return t.word(by, n, row) orelse 0;
            }
            fn lv60(base: u32, growth: u32, plus: u32) u32 {
                return base + @as(u32, @intCast((@as(u64, growth) * 59) / 10_000)) + plus;
            }
        };
        out.append(a, .{
            .id = id,
            .hp = w.lv60(w.v(b, bytes, "hp_max", r), w.v(b, bytes, "health_growth", r), add[0]),
            .atk = w.lv60(w.v(b, bytes, "attack", r), w.v(b, bytes, "attack_growth", r), add[1]),
            .def = w.lv60(w.v(b, bytes, "defence", r), w.v(b, bytes, "defence_growth", r), add[2]),
            .impact = w.v(b, bytes, "break_stun", r),
            .crit_rate = w.v(b, bytes, "crit", r),
            .crit_dmg = w.v(b, bytes, "crit_damage", r),
            .anomaly_mastery = w.v(b, bytes, "element_abnormal_power", r),
            .anomaly_proficiency = w.v(b, bytes, "element_mystery", r),
            .energy_regen = w.v(b, bytes, "sp_bar_point", r),
        }) catch return null;
    }
    return out.items;
}

/// What it takes to work out stats at any level (Game data's Level control), straight from the
/// tables: each agent's level-1 stats and growth and its promotion bonuses; each W-Engine's
/// base values and the level / modification rates.
pub const LevelData = struct {
    pub const Agent = struct { id: u32, hp: u32, hp_growth: u32, atk: u32, atk_growth: u32, def: u32, def_growth: u32, ranks: []const [4]u32 };
    pub const WEngine = struct { id: u32, rarity: u32, base: i32, adv: i32 };
    pub const Rate = struct { rarity: u32, level: u32, rate: u32 };
    pub const Star = struct { rarity: u32, star: u32, min_level: u32, max_level: u32, base_rate: u32, rand_rate: u32 };
    agents: []const Agent = &.{},
    wengines: []const WEngine = &.{},
    rates: []const Rate = &.{},
    stars: []const Star = &.{},
};

pub fn levelData(a: std.mem.Allocator, bytes: []const u8, found: []const Found, ids: []const u32) LevelData {
    var out: LevelData = .{};
    if (get(found, "AvatarBattle")) |b| if (get(found, "AvatarLevelAdvance")) |adv| {
        var ag: std.ArrayList(LevelData.Agent) = .empty;
        for (ids) |id| {
            const r = for (0..b.count) |k| {
                if (b.word(bytes, "id", k) == id) break k;
            } else continue;
            var ranks: std.ArrayList([4]u32) = .empty;
            for (0..adv.count) |k| if (adv.word(bytes, "avatar_id", k) == id) {
                ranks.append(a, .{ adv.word(bytes, "id", k) orelse 0, adv.word(bytes, "hp_max", k) orelse 0, adv.word(bytes, "attack", k) orelse 0, adv.word(bytes, "defence", k) orelse 0 }) catch {};
            };
            const v = struct {
                fn f(t: Found, by: []const u8, n: []const u8, row: usize) u32 {
                    return t.word(by, n, row) orelse 0;
                }
            }.f;
            ag.append(a, .{ .id = id, .hp = v(b, bytes, "hp_max", r), .hp_growth = v(b, bytes, "health_growth", r), .atk = v(b, bytes, "attack", r), .atk_growth = v(b, bytes, "attack_growth", r), .def = v(b, bytes, "defence", r), .def_growth = v(b, bytes, "defence_growth", r), .ranks = ranks.items }) catch {};
        }
        out.agents = ag.items;
    };
    if (get(found, "Weapon")) |w| if (get(found, "WeaponLevel")) |wl| if (get(found, "WeaponStar")) |ws| {
        const bp = w.column(bytes, "base_property");
        const rp = w.column(bytes, "rand_property");
        if (bp != null and rp != null and w.size("base_property") == 8 and w.size("rand_property") == 8) {
            var list: std.ArrayList(LevelData.WEngine) = .empty;
            for (0..w.count) |r| {
                const id = w.word(bytes, "id", r) orelse continue;
                list.append(a, .{ .id = id, .rarity = (id / 1000) % 10, .base = @bitCast(rd32(bp.?, 8 * r + 4)), .adv = @bitCast(rd32(rp.?, 8 * r + 4)) }) catch {};
            }
            out.wengines = list.items;
        }
        var rates: std.ArrayList(LevelData.Rate) = .empty;
        for (0..wl.count) |r| rates.append(a, .{ .rarity = wl.word(bytes, "rarity", r) orelse 0, .level = wl.word(bytes, "level", r) orelse 0, .rate = wl.word(bytes, "rate", r) orelse 0 }) catch {};
        out.rates = rates.items;
        var stars: std.ArrayList(LevelData.Star) = .empty;
        for (0..ws.count) |r| stars.append(a, .{
            .rarity = ws.word(bytes, "rarity", r) orelse 0,
            .star = ws.word(bytes, "star", r) orelse 0,
            .min_level = ws.word(bytes, "min_level", r) orelse 0,
            .max_level = ws.word(bytes, "max_level", r) orelse 0,
            .base_rate = ws.word(bytes, "base_rate", r) orelse 0,
            .rand_rate = ws.word(bytes, "rand_rate", r) orelse 0,
        }) catch {};
        out.stars = stars.items;
    };
    return out;
}

// ---------------------------------------------------------------- the built-in copy

pub const builtin_json = @embedFile("layout_builtin.json");

pub fn parseJson(a: std.mem.Allocator, text: []const u8) !Layout {
    return std.json.parseFromSliceLeaky(Layout, a, text, .{ .ignore_unknown_fields = true, .allocate = .alloc_always });
}

pub fn toJson(a: std.mem.Allocator, l: Layout) ![]u8 {
    return std.json.Stringify.valueAlloc(a, l, .{ .whitespace = .indent_1 });
}

// ---------------------------------------------------------------- tests

const tt = std.testing;

fn testBytes(a: std.mem.Allocator, path: []const u8) ?[]u8 {
    return std.Io.Dir.cwd().readFileAlloc(tt.io, path, a, .limited(64 << 20)) catch null;
}

test "the source's layout: tables, columns and .zon fields" {
    var arena = std.heap.ArenaAllocator.init(tt.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const l = fromFolder(a, tt.io, "testdata/cecilia") catch return error.SkipZigTest;
    const battle = for (l.tables) |t| {
        if (std.mem.eql(u8, t.name, "AvatarBattle")) break t;
    } else return error.TestUnexpectedResult;
    try tt.expectEqual(@as(usize, 30), battle.fields.len);
    try tt.expectEqualStrings("hp_max", battle.fields[1].name);
    try tt.expectEqual(@as(u32, 245), battle.count);
    const ps = for (l.tables) |t| {
        if (std.mem.eql(u8, t.name, "AvatarPassiveSkill")) break t;
    } else return error.TestUnexpectedResult;
    try tt.expectEqual(@as(u32, 16), ps.fields[4].size);
    var root: []const []const u8 = &.{};
    var avatar: []const []const u8 = &.{};
    for (l.zon) |z| {
        if (std.mem.eql(u8, z.kind, "root")) root = z.fields;
        if (std.mem.eql(u8, z.kind, "avatar")) avatar = z.fields;
    }
    var has_big_scene = false;
    for (root) |f| has_big_scene = has_big_scene or std.mem.eql(u8, f, "big_scene");
    try tt.expect(has_big_scene);
    try tt.expectEqual(@as(usize, 12), avatar.len);
    // the built-in copy is this same source
    const b = try parseJson(a, builtin_json);
    try tt.expectEqual(l.tables.len, b.tables.len);
    for (l.tables, b.tables) |x, y| {
        try tt.expectEqualStrings(x.name, y.name);
        try tt.expectEqual(x.fields.len, y.fields.len);
    }
}

test "tables are found in the exe and read the same as the old reading" {
    var arena = std.heap.ArenaAllocator.init(tt.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const bytes = testBytes(a, "testdata/remielle-new.exe") orelse return error.SkipZigTest;
    const l = fromFolder(a, tt.io, "testdata/cecilia") catch try parseJson(a, builtin_json);
    const found = try locateAll(a, bytes, l);
    for ([_][]const u8{ "AvatarBattle", "AvatarLevelAdvance", "AvatarPassiveSkill", "AvatarSpecialAwaken", "AvatarSkinBase", "Weapon", "ZoneInfo" }) |n|
        if (get(found, n) == null) {
            std.debug.print("not found: {s}\n", .{n});
            return error.TestUnexpectedResult;
        };
    // same results as the shape-based reading (which was checked in game)
    const old_sk = try exe_data.decodeSkins(a, bytes);
    try tt.expectEqualSlices(exe_data.Skin, old_sk, skins(a, bytes, found).?);
    const old_pot = try exe_data.decodePotential(a, bytes);
    try tt.expectEqualSlices(exe_data.Potential, old_pot, potential(a, bytes, found).?);
    const old_core = try exe_data.decodeCores(a, bytes);
    try tt.expectEqualSlices(exe_data.Core, old_core, cores(a, bytes, found).?);
    const old_st = try exe_data.decode(a, bytes);
    var ids: std.ArrayList(u32) = .empty;
    for (old_st) |s| try ids.append(a, s.id);
    try tt.expectEqualSlices(exe_data.Stats, old_st, stats(a, bytes, found, ids.items).?);
    // a string column
    const sb = get(found, "AvatarSkinBase").?;
    const nm: []const u8 = sb.string(bytes, "name", 0) orelse "";
    try tt.expect(nm.len > 0);
    // the saved copy finds them again by row count
    const saved = try parseJson(a, try toJson(a, try remember(a, bytes, l, found)));
    const again = try locateAll(a, bytes, saved);
    try tt.expectEqual(found.len, again.len);
}

test "a source folder from another version: tables that changed aren't read by count" {
    var arena = std.heap.ArenaAllocator.init(tt.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const bytes = testBytes(a, "testdata/remielle.exe") orelse return error.SkipZigTest;
    const l = fromFolder(a, tt.io, "testdata/cecilia") catch return error.SkipZigTest;
    const found = try locateAll(a, bytes, l);
    var by_count: usize = 0;
    for (found) |f| if (f.how == .count) {
        by_count += 1;
    };
    try tt.expect(by_count < l.tables.len / 2);
}

test "the built-in layout on an older exe: what it finds reads the same as the old reading" {
    var arena = std.heap.ArenaAllocator.init(tt.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const bytes = testBytes(a, "testdata/remielle.exe") orelse return error.SkipZigTest;
    const l = try parseJson(a, builtin_json);
    const found = try locateAll(a, bytes, l);
    if (skins(a, bytes, found)) |ex| try tt.expectEqualSlices(exe_data.Skin, try exe_data.decodeSkins(a, bytes), ex);
    if (potential(a, bytes, found)) |ex| try tt.expectEqualSlices(exe_data.Potential, try exe_data.decodePotential(a, bytes), ex);
    if (cores(a, bytes, found)) |ex| try tt.expectEqualSlices(exe_data.Core, try exe_data.decodeCores(a, bytes), ex);
    const old_st = try exe_data.decode(a, bytes);
    var ids: std.ArrayList(u32) = .empty;
    for (old_st) |s| try ids.append(a, s.id);
    if (stats(a, bytes, found, ids.items)) |ex| try tt.expectEqualSlices(exe_data.Stats, old_st, ex);
}
