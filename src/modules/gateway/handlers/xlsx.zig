//! Minimal XLSX reader/writer for the user-import surface (Phase 120).
//!
//! Reader: ZIP container (stored/deflate entries) -> xl/workbook.xml +
//! xl/_rels/workbook.xml.rels sheet selection (sheet named "user", fallback
//! xl/worksheets/sheet1.xml) -> sharedStrings.xml -> sheetData rows.
//! Columns are mapped by header name, mirroring Go pkg/common/xlsx/model
//! (`column:"..."` tags) and the "rows until first fully-empty row" rule.
//!
//! Writer: stored (uncompressed) ZIP with inline-string cells — enough for
//! the downloadable import template (any spreadsheet app opens it).

const std = @import("std");
const flate = std.compress.flate;

pub const UserRow = struct {
    user_id: []const u8 = "",
    nickname: []const u8 = "",
    face_url: []const u8 = "",
    birth: []const u8 = "",
    gender: []const u8 = "",
    area_code: []const u8 = "",
    phone_number: []const u8 = "",
    email: []const u8 = "",
    account: []const u8 = "",
    password: []const u8 = "",
};

pub const header_names = [_][]const u8{
    "nickname",     "face_url", "birth",   "gender",   "area_code",
    "phone_number", "email",    "account", "password", "user_id",
};

const max_rows: usize = 10_000;
const max_entry_size: usize = 32 * 1024 * 1024;

// ============================================================
// ZIP reading
// ============================================================

const ZipEntry = struct {
    name: []const u8,
    method: u16,
    comp_size: u32,
    local_offset: u32,
};

fn readU16(data: []const u8, off: usize) u16 {
    return std.mem.readInt(u16, data[off..][0..2], .little);
}

fn readU32(data: []const u8, off: usize) u32 {
    return std.mem.readInt(u32, data[off..][0..4], .little);
}

/// Find a central-directory entry by name and return its inflated bytes.
fn zipEntryData(allocator: std.mem.Allocator, data: []const u8, want_name: []const u8) anyerror!?[]u8 {
    if (data.len < 22) return error.InvalidZip;
    // End Of Central Directory: scan back for the signature.
    var eocd: ?usize = null;
    var i: usize = data.len - 22;
    while (true) : (i -|= 1) {
        if (readU32(data, i) == 0x06054b50) {
            eocd = i;
            break;
        }
        if (i == 0) break;
    }
    const eocd_pos = eocd orelse return error.InvalidZip;
    const cd_count = readU16(data, eocd_pos + 10);
    var pos: usize = readU32(data, eocd_pos + 16);

    var found: ?ZipEntry = null;
    var n: u16 = 0;
    while (n < cd_count) : (n += 1) {
        if (pos + 46 > data.len or readU32(data, pos) != 0x02014b50) return error.InvalidZip;
        const name_len = readU16(data, pos + 28);
        const extra_len = readU16(data, pos + 30);
        const comment_len = readU16(data, pos + 32);
        const name = data[pos + 46 .. pos + 46 + name_len];
        if (std.mem.eql(u8, name, want_name)) {
            found = .{
                .name = name,
                .method = readU16(data, pos + 10),
                .comp_size = readU32(data, pos + 20),
                .local_offset = readU32(data, pos + 42),
            };
            break;
        }
        pos += 46 + name_len + extra_len + comment_len;
    }
    const entry = found orelse return null;

    const lo: usize = entry.local_offset;
    if (lo + 30 > data.len or readU32(data, lo) != 0x04034b50) return error.InvalidZip;
    const data_off = lo + 30 + readU16(data, lo + 26) + readU16(data, lo + 28);
    if (data_off + entry.comp_size > data.len) return error.InvalidZip;
    const comp = data[data_off .. data_off + entry.comp_size];

    if (entry.method == 0) return try allocator.dupe(u8, comp); // stored
    if (entry.method == 8) return try inflateRaw(allocator, comp); // deflate
    return error.UnsupportedCompression;
}

fn inflateRaw(allocator: std.mem.Allocator, comp: []const u8) anyerror![]u8 {
    if (comp.len > max_entry_size) return error.EntryTooLarge;
    var source: std.Io.Reader = .fixed(comp);
    var window: [flate.max_window_len]u8 = undefined;
    var decompressor = flate.Decompress.init(&source, .raw, &window);
    var out: std.Io.Writer.Allocating = try .initCapacity(allocator, @max(comp.len * 3, 1024));
    defer out.deinit();
    _ = decompressor.reader.streamRemaining(&out.writer) catch return error.InvalidDeflate;
    if (out.written().len > max_entry_size) return error.EntryTooLarge;
    return try out.toOwnedSlice();
}

// ============================================================
// XML helpers (deliberately small scanners, not a DOM)
// ============================================================

fn unescapeXml(allocator: std.mem.Allocator, text: []const u8) ![]u8 {
    var out: std.Io.Writer.Allocating = try .initCapacity(allocator, text.len);
    defer out.deinit();
    var i: usize = 0;
    while (i < text.len) {
        if (text[i] == '&') {
            if (std.mem.startsWith(u8, text[i..], "&lt;")) {
                try out.writer.writeByte('<');
                i += 4;
            } else if (std.mem.startsWith(u8, text[i..], "&gt;")) {
                try out.writer.writeByte('>');
                i += 4;
            } else if (std.mem.startsWith(u8, text[i..], "&amp;")) {
                try out.writer.writeByte('&');
                i += 5;
            } else if (std.mem.startsWith(u8, text[i..], "&quot;")) {
                try out.writer.writeByte('"');
                i += 6;
            } else if (std.mem.startsWith(u8, text[i..], "&apos;")) {
                try out.writer.writeByte('\'');
                i += 6;
            } else if (std.mem.startsWith(u8, text[i..], "&#x") or std.mem.startsWith(u8, text[i..], "&#X")) {
                const end = std.mem.indexOfScalar(u8, text[i..], ';') orelse {
                    try out.writer.writeByte('&');
                    i += 1;
                    continue;
                };
                const hex = text[i + 3 .. i + end];
                const cp = std.fmt.parseInt(u21, hex, 16) catch 0;
                var buf: [4]u8 = undefined;
                const n = std.unicode.utf8Encode(cp, &buf) catch 1;
                if (n == 1 and cp == 0) {
                    try out.writer.writeByte('?');
                } else {
                    try out.writer.writeAll(buf[0..n]);
                }
                i += end + 1;
            } else if (std.mem.startsWith(u8, text[i..], "&#")) {
                const end = std.mem.indexOfScalar(u8, text[i..], ';') orelse {
                    try out.writer.writeByte('&');
                    i += 1;
                    continue;
                };
                const dec = text[i + 2 .. i + end];
                const cp = std.fmt.parseInt(u21, dec, 10) catch 0;
                var buf: [4]u8 = undefined;
                const n = std.unicode.utf8Encode(cp, &buf) catch 1;
                if (n == 1 and cp == 0) {
                    try out.writer.writeByte('?');
                } else {
                    try out.writer.writeAll(buf[0..n]);
                }
                i += end + 1;
            } else {
                try out.writer.writeByte('&');
                i += 1;
            }
        } else {
            try out.writer.writeByte(text[i]);
            i += 1;
        }
    }
    return try out.toOwnedSlice();
}

/// Text of the first `<tag>...</tag>` inside `xml` (raw, still escaped).
fn tagText(xml: []const u8, tag: []const u8) ?[]const u8 {
    const open = std.mem.indexOf(u8, xml, tag) orelse return null;
    const after_open = open + tag.len;
    const text_start = std.mem.indexOfScalar(u8, xml[after_open..], '>') orelse return null;
    const content_start = after_open + text_start + 1;
    const close = std.mem.indexOf(u8, xml[content_start..], "</") orelse return null;
    return xml[content_start..][0..close];
}

/// Concatenated `<t>..</t>` texts inside a fragment (shared-string items and
/// inline strings may carry rich-text runs).
fn concatTTexts(allocator: std.mem.Allocator, xml: []const u8) ![]u8 {
    var out: std.Io.Writer.Allocating = try .initCapacity(allocator, 64);
    defer out.deinit();
    var rest = xml;
    while (std.mem.indexOf(u8, rest, "<t")) |pos| {
        const after = rest[pos + 2 ..];
        const gt = std.mem.indexOfScalar(u8, after, '>') orelse break;
        if (gt > 0 and after[gt - 1] == '/') { // <t/>
            rest = after[gt + 1 ..];
            continue;
        }
        const content_start = gt + 1;
        const close = std.mem.indexOf(u8, after[content_start..], "</t>") orelse break;
        const raw = after[content_start..][0..close];
        const un = try unescapeXml(allocator, raw);
        defer allocator.free(un);
        try out.writer.writeAll(un);
        rest = after[content_start + close + 4 ..];
    }
    return try out.toOwnedSlice();
}

/// Attribute value inside one tag fragment: `attr="value"` (either quote).
fn attrValue(tag: []const u8, attr: []const u8) ?[]const u8 {
    const pos = std.mem.indexOf(u8, tag, attr) orelse return null;
    var i = pos + attr.len;
    while (i < tag.len and (tag[i] == ' ' or tag[i] == '\t')) i += 1;
    if (i >= tag.len or tag[i] != '=') return null;
    i += 1;
    while (i < tag.len and (tag[i] == ' ' or tag[i] == '\t')) i += 1;
    if (i >= tag.len or (tag[i] != '"' and tag[i] != '\'')) return null;
    const quote = tag[i];
    i += 1;
    const end = std.mem.indexOfScalar(u8, tag[i..], quote) orelse return null;
    return tag[i..][0..end];
}

// ============================================================
// Sheet parsing
// ============================================================

fn parseSharedStrings(allocator: std.mem.Allocator, xml: []const u8) ![][]const u8 {
    var items: std.ArrayList([]const u8) = .empty;
    errdefer {
        for (items.items) |it| allocator.free(it);
        items.deinit(allocator);
    }
    var rest = xml;
    while (true) {
        const pos = (std.mem.indexOf(u8, rest, "<si>") orelse std.mem.indexOf(u8, rest, "<si ")) orelse break;
        const seg_start = blk: {
            if (std.mem.startsWith(u8, rest[pos..], "<si>")) break :blk pos + 4;
            const gt = std.mem.indexOfScalar(u8, rest[pos..], '>') orelse break;
            // self-closing <si/> carries an empty string
            if (gt >= 1 and rest[pos + gt - 1] == '/') {
                try items.append(allocator, try allocator.dupe(u8, ""));
                rest = rest[pos + gt + 1 ..];
                continue;
            }
            break :blk pos + gt + 1;
        };
        const seg = rest[seg_start..];
        const close = std.mem.indexOf(u8, seg, "</si>") orelse break;
        try items.append(allocator, try concatTTexts(allocator, seg[0..close]));
        rest = seg[close + 5 ..];
    }
    return try items.toOwnedSlice(allocator);
}

/// Column index (0-based) from a cell reference letter run like "AB".
fn colIndexFromRef(ref: []const u8) ?usize {
    var col: usize = 0;
    var any = false;
    for (ref) |c| {
        if (c >= 'A' and c <= 'Z') {
            col = col * 26 + (c - 'A' + 1);
            any = true;
        } else if (c >= 'a' and c <= 'z') {
            col = col * 26 + (c - 'a' + 1);
            any = true;
        } else {
            break;
        }
    }
    if (!any) return null;
    return col - 1;
}

const Cell = struct {
    col: usize,
    value: []const u8,
    /// true when `value` is a fresh allocation owned by this cell (numeric
    /// and inline-string cells); false for shared-string table references.
    owned: bool = false,
};

fn parseRowCells(allocator: std.mem.Allocator, row_xml: []const u8, shared: []const []const u8) ![]Cell {
    var cells: std.ArrayList(Cell) = .empty;
    errdefer cells.deinit(allocator);
    var rest = row_xml;
    while (std.mem.indexOf(u8, rest, "<c")) |pos| {
        // Guard against look-alike tags (<col>, <cols>, <cNvPr>...): a real
        // cell tag is `<c>` or `<c ` followed by attributes.
        const after_c = rest[pos + 2 ..];
        if (after_c.len == 0) break;
        if (after_c[0] != ' ' and after_c[0] != '\t' and after_c[0] != '>' and after_c[0] != '/') {
            rest = after_c;
            continue;
        }
        const gt = std.mem.indexOfScalar(u8, after_c, '>') orelse break;
        const tag = after_c[0..gt];
        const self_closing = gt > 0 and after_c[gt - 1] == '/';
        const inner_start = pos + 2 + gt + 1;
        var inner: []const u8 = "";
        var advance: usize = inner_start;
        if (!self_closing) {
            const close = std.mem.indexOf(u8, rest[inner_start..], "</c>") orelse break;
            inner = rest[inner_start..][0..close];
            advance = inner_start + close + 4;
        }
        rest = rest[advance..];

        const ref = attrValue(tag, "r") orelse continue;
        const col = colIndexFromRef(ref) orelse continue;
        const t = attrValue(tag, "t") orelse "";
        var value: []const u8 = "";
        var owned = false;
        if (std.mem.eql(u8, t, "s")) {
            if (tagText(inner, "<v>")) |vraw| {
                const idx = std.fmt.parseInt(usize, std.mem.trim(u8, vraw, " \t\r\n"), 10) catch std.math.maxInt(usize);
                if (idx < shared.len) value = shared[idx];
            }
        } else if (std.mem.eql(u8, t, "inlineStr")) {
            value = try concatTTexts(allocator, inner);
            owned = true;
        } else if (tagText(inner, "<v>")) |vraw| {
            value = try unescapeXml(allocator, vraw);
            owned = true;
        }
        try cells.append(allocator, .{ .col = col, .value = value, .owned = owned });
    }
    return try cells.toOwnedSlice(allocator);
}

fn sheetEntryName(allocator: std.mem.Allocator, data: []const u8) ![]const u8 {
    // Prefer the sheet named "user" (Go SheetName()), via workbook + rels.
    if (try zipEntryData(allocator, data, "xl/workbook.xml")) |wb| {
        defer allocator.free(wb);
        if (try zipEntryData(allocator, data, "xl/_rels/workbook.xml.rels")) |rels| {
            defer allocator.free(rels);
            var rest = wb;
            while (std.mem.indexOf(u8, rest, "<sheet ")) |pos| {
                const gt = std.mem.indexOfScalar(u8, rest[pos..], '>') orelse break;
                const tag = rest[pos .. pos + gt];
                rest = rest[pos + gt + 1 ..];
                const name = attrValue(tag, "name") orelse continue;
                if (!std.mem.eql(u8, name, "user")) continue;
                const rid = attrValue(tag, "r:id") orelse attrValue(tag, "id") orelse continue;
                // Find the relationship target for this r:id.
                var rrest = rels;
                while (std.mem.indexOf(u8, rrest, "<Relationship")) |rpos| {
                    const rgt = std.mem.indexOfScalar(u8, rrest[rpos..], '>') orelse break;
                    const rtag = rrest[rpos .. rpos + rgt];
                    rrest = rrest[rpos + rgt + 1 ..];
                    const id = attrValue(rtag, "Id") orelse continue;
                    if (!std.mem.eql(u8, id, rid)) continue;
                    const target = attrValue(rtag, "Target") orelse continue;
                    return try normalizeSheetTarget(allocator, target);
                }
            }
        }
    }
    return try allocator.dupe(u8, "xl/worksheets/sheet1.xml");
}

fn normalizeSheetTarget(allocator: std.mem.Allocator, target: []const u8) ![]const u8 {
    if (std.mem.startsWith(u8, target, "/")) return try allocator.dupe(u8, target[1..]);
    if (std.mem.startsWith(u8, target, "xl/")) return try allocator.dupe(u8, target);
    return try std.fmt.allocPrint(allocator, "xl/{s}", .{target});
}

fn fieldIndexForHeader(header: []const u8) ?usize {
    inline for (header_names, 0..) |name, idx| {
        if (std.mem.eql(u8, header, name)) return idx;
    }
    return null;
}

fn setRowField(row: *UserRow, idx: usize, value: []const u8) void {
    switch (idx) {
        0 => row.nickname = value,
        1 => row.face_url = value,
        2 => row.birth = value,
        3 => row.gender = value,
        4 => row.area_code = value,
        5 => row.phone_number = value,
        6 => row.email = value,
        7 => row.account = value,
        8 => row.password = value,
        9 => row.user_id = value,
        else => unreachable,
    }
}

/// Parse the "user" sheet of an xlsx workbook into rows, mirroring Go's
/// xlsx.ParseAll + xlsx2user column mapping (header-named columns, first
/// fully-empty row terminates the data).
pub fn parseUserSheet(allocator: std.mem.Allocator, data: []const u8) ![]UserRow {
    if (data.len < 4 or data[0] != 'P' or data[1] != 'K') return error.InvalidXlsx;

    var shared: [][]const u8 = &.{};
    if (try zipEntryData(allocator, data, "xl/sharedStrings.xml")) |ss| {
        defer allocator.free(ss);
        shared = try parseSharedStrings(allocator, ss);
    }
    defer {
        for (shared) |s| allocator.free(s);
        allocator.free(shared);
    }

    const sheet_name = try sheetEntryName(allocator, data);
    defer allocator.free(sheet_name);
    const sheet = (try zipEntryData(allocator, data, sheet_name)) orelse return error.InvalidXlsx;
    defer allocator.free(sheet);

    var rows: std.ArrayList(UserRow) = .empty;
    errdefer {
        for (rows.items) |*r| freeUserRow(allocator, r);
        rows.deinit(allocator);
    }

    // Column map from the header row (row 1): header name -> column index.
    var col_for_field: [header_names.len]?usize = @splat(null);
    var first_row = true;
    var any_mapped = false;

    var rest = sheet;
    while (rows.items.len < max_rows) {
        const row_pos = std.mem.indexOf(u8, rest, "<row") orelse break;
        const after = rest[row_pos + 4 ..];
        if (after.len == 0) break;
        if (after[0] != ' ' and after[0] != '\t' and after[0] != '>' and after[0] != '/') {
            rest = after;
            continue;
        }
        const gt = std.mem.indexOfScalar(u8, after, '>') orelse break;
        const self_closing = gt > 0 and after[gt - 1] == '/';
        const row_start = row_pos + 4 + gt + 1;
        var row_xml: []const u8 = "";
        if (self_closing) {
            rest = after[gt + 1 ..];
        } else {
            const close = std.mem.indexOf(u8, rest[row_start..], "</row>") orelse break;
            row_xml = rest[row_start..][0..close];
            rest = rest[row_start + close + 6 ..];
        }

        const cells = try parseRowCells(allocator, row_xml, shared);
        defer {
            for (cells) |cell| {
                if (cell.owned) allocator.free(cell.value);
            }
            allocator.free(cells);
        }

        if (first_row) {
            first_row = false;
            for (cells) |cell| {
                const trimmed = std.mem.trim(u8, cell.value, " \t\r\n");
                if (fieldIndexForHeader(trimmed)) |fidx| {
                    col_for_field[fidx] = cell.col;
                    any_mapped = true;
                }
            }
            if (!any_mapped) return error.SheetColumnEmpty;
            continue;
        }

        var row = UserRow{};
        var not_empty: usize = 0;
        for (col_for_field, 0..) |maybe_col, fidx| {
            const col = maybe_col orelse continue;
            for (cells) |cell| {
                if (cell.col == col and cell.value.len > 0) {
                    setRowField(&row, fidx, try allocator.dupe(u8, cell.value));
                    not_empty += 1;
                    break;
                }
            }
        }
        if (not_empty == 0) break; // Go: stop at the first empty row
        try rows.append(allocator, row);
    }

    if (first_row) return error.SheetColumnEmpty; // no rows at all
    return try rows.toOwnedSlice(allocator);
}

fn freeUserRow(allocator: std.mem.Allocator, row: *UserRow) void {
    const fields = [_]*[]const u8{
        &row.user_id,   &row.nickname,     &row.face_url, &row.birth,   &row.gender,
        &row.area_code, &row.phone_number, &row.email,    &row.account, &row.password,
    };
    for (fields) |f| {
        if (f.*.len > 0) allocator.free(f.*);
        f.* = "";
    }
}

pub fn freeUserRows(allocator: std.mem.Allocator, rows: []UserRow) void {
    for (rows) |*r| freeUserRow(allocator, r);
    allocator.free(rows);
}

// ============================================================
// ZIP writing + template generation (stored entries, inlineStr)
// ============================================================

fn crc32(data: []const u8) u32 {
    var h = std.hash.Crc32.init();
    h.update(data);
    return h.final();
}

fn writeU16(w: *std.Io.Writer.Allocating, v: u16) !void {
    var buf: [2]u8 = undefined;
    std.mem.writeInt(u16, &buf, v, .little);
    try w.writer.writeAll(&buf);
}

fn writeU32(w: *std.Io.Writer.Allocating, v: u32) !void {
    var buf: [4]u8 = undefined;
    std.mem.writeInt(u32, &buf, v, .little);
    try w.writer.writeAll(&buf);
}

const ZipWriteEntry = struct { name: []const u8, data: []const u8 };

fn writeStoredZip(allocator: std.mem.Allocator, entries: []const ZipWriteEntry) ![]u8 {
    var out: std.Io.Writer.Allocating = try .initCapacity(allocator, 4096);
    errdefer out.deinit();
    const CentralEntry = struct { name: []const u8, crc: u32, size: u32, offset: u32 };
    var central: std.ArrayList(CentralEntry) = .empty;
    defer central.deinit(allocator);

    for (entries) |e| {
        const offset: u32 = @intCast(out.written().len);
        const crc = crc32(e.data);
        try out.writer.writeAll("\x50\x4b\x03\x04"); // local header
        try writeU16(&out, 20); // version needed
        try writeU16(&out, 0x0800); // flags: UTF-8 names
        try writeU16(&out, 0); // method: stored
        try writeU16(&out, 0); // mod time
        try writeU16(&out, 0x21); // mod date (1980-01-01)
        try writeU32(&out, crc);
        try writeU32(&out, @intCast(e.data.len));
        try writeU32(&out, @intCast(e.data.len));
        try writeU16(&out, @intCast(e.name.len));
        try writeU16(&out, 0); // extra len
        try out.writer.writeAll(e.name);
        try out.writer.writeAll(e.data);
        try central.append(allocator, .{ .name = e.name, .crc = crc, .size = @intCast(e.data.len), .offset = offset });
    }

    const cd_offset: u32 = @intCast(out.written().len);
    for (central.items) |e| {
        try out.writer.writeAll("\x50\x4b\x01\x02"); // central header
        try writeU16(&out, 20); // version made by
        try writeU16(&out, 20); // version needed
        try writeU16(&out, 0x0800);
        try writeU16(&out, 0);
        try writeU16(&out, 0);
        try writeU16(&out, 0x21);
        try writeU32(&out, e.crc);
        try writeU32(&out, e.size);
        try writeU32(&out, e.size);
        try writeU16(&out, @intCast(e.name.len));
        try writeU16(&out, 0); // extra
        try writeU16(&out, 0); // comment
        try writeU16(&out, 0); // disk
        try writeU16(&out, 0); // internal attrs
        try writeU32(&out, 0); // external attrs
        try writeU32(&out, e.offset);
        try out.writer.writeAll(e.name);
    }
    const cd_size: u32 = @intCast(out.written().len - cd_offset);
    try out.writer.writeAll("\x50\x4b\x05\x06"); // EOCD
    try writeU16(&out, 0);
    try writeU16(&out, 0);
    try writeU16(&out, @intCast(central.items.len));
    try writeU16(&out, @intCast(central.items.len));
    try writeU32(&out, cd_size);
    try writeU32(&out, cd_offset);
    try writeU16(&out, 0);
    return try out.toOwnedSlice();
}

fn xmlEscape(allocator: std.mem.Allocator, text: []const u8) ![]u8 {
    var out: std.Io.Writer.Allocating = try .initCapacity(allocator, text.len + 16);
    defer out.deinit();
    for (text) |c| {
        switch (c) {
            '<' => try out.writer.writeAll("&lt;"),
            '>' => try out.writer.writeAll("&gt;"),
            '&' => try out.writer.writeAll("&amp;"),
            '"' => try out.writer.writeAll("&quot;"),
            '\'' => try out.writer.writeAll("&apos;"),
            else => try out.writer.writeByte(c),
        }
    }
    return try out.toOwnedSlice();
}

fn colLetters(idx: usize, buf: []u8) []u8 {
    var n = idx + 1;
    var pos = buf.len;
    while (n > 0) {
        pos -= 1;
        const rem = (n - 1) % 26;
        buf[pos] = @intCast('A' + rem);
        n = (n - 1) / 26;
    }
    return buf[pos..];
}

/// Build a one-sheet ("user") workbook from rows of string cells. The
/// first row is the header. Used for the downloadable template and tests.
pub fn buildWorkbook(allocator: std.mem.Allocator, rows: []const []const []const u8) ![]u8 {
    var sheet: std.Io.Writer.Allocating = try .initCapacity(allocator, 2048);
    defer sheet.deinit();
    try sheet.writer.writeAll("<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n" ++
        "<worksheet xmlns=\"http://schemas.openxmlformats.org/spreadsheetml/2006/main\" " ++
        "xmlns:r=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships\">" ++
        "<sheetData>");
    for (rows, 1..) |row, r| {
        try sheet.writer.print("<row r=\"{d}\">", .{r});
        for (row, 0..) |value, c| {
            if (value.len == 0) continue;
            var refbuf: [8]u8 = undefined;
            const letters = colLetters(c, &refbuf);
            const escaped = try xmlEscape(allocator, value);
            defer allocator.free(escaped);
            try sheet.writer.print("<c r=\"{s}{d}\" t=\"inlineStr\"><is><t>{s}</t></is></c>", .{ letters, r, escaped });
        }
        try sheet.writer.writeAll("</row>");
    }
    try sheet.writer.writeAll("</sheetData></worksheet>");

    const content_types =
        "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n" ++
        "<Types xmlns=\"http://schemas.openxmlformats.org/package/2006/content-types\">" ++
        "<Default Extension=\"rels\" ContentType=\"application/vnd.openxmlformats-package.relationships+xml\"/>" ++
        "<Default Extension=\"xml\" ContentType=\"application/xml\"/>" ++
        "<Override PartName=\"/xl/workbook.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml\"/>" ++
        "<Override PartName=\"/xl/worksheets/sheet1.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml\"/>" ++
        "</Types>";
    const rels =
        "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n" ++
        "<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">" ++
        "<Relationship Id=\"rId1\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument\" Target=\"xl/workbook.xml\"/>" ++
        "</Relationships>";
    const workbook =
        "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n" ++
        "<workbook xmlns=\"http://schemas.openxmlformats.org/spreadsheetml/2006/main\" " ++
        "xmlns:r=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships\">" ++
        "<sheets><sheet name=\"user\" sheetId=\"1\" r:id=\"rId1\"/></sheets></workbook>";
    const workbook_rels =
        "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n" ++
        "<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">" ++
        "<Relationship Id=\"rId1\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet\" Target=\"worksheets/sheet1.xml\"/>" ++
        "</Relationships>";

    return writeStoredZip(allocator, &.{
        .{ .name = "[Content_Types].xml", .data = content_types },
        .{ .name = "_rels/.rels", .data = rels },
        .{ .name = "xl/workbook.xml", .data = workbook },
        .{ .name = "xl/_rels/workbook.xml.rels", .data = workbook_rels },
        .{ .name = "xl/worksheets/sheet1.xml", .data = sheet.written() },
    });
}

/// The downloadable import template: Go's headers plus one example row
/// (field set identical to pkg/common/config/template.xlsx).
pub fn buildTemplate(allocator: std.mem.Allocator) ![]u8 {
    const example = [_][]const u8{
        "test", // nickname
        "https://docs.openim.io/zh-Hans/favicon.ico", // face_url
        "2006-01-05", // birth
        "1", // gender
        "+86", // area_code
        "13800000000", // phone_number
        "123@qq.com", // email
        "testuser01", // account
        "123456", // password
        "", // user_id (server-generated when empty)
    };
    return buildWorkbook(allocator, &.{ &header_names, &example });
}

test "xlsx: template round-trip (stored entries, inlineStr)" {
    const allocator = std.testing.allocator;
    const bytes = try buildTemplate(allocator);
    defer allocator.free(bytes);
    try std.testing.expect(bytes[0] == 'P' and bytes[1] == 'K');

    const rows = try parseUserSheet(allocator, bytes);
    defer freeUserRows(allocator, rows);
    try std.testing.expectEqual(@as(usize, 1), rows.len);
    try std.testing.expectEqualStrings("test", rows[0].nickname);
    try std.testing.expectEqualStrings("+86", rows[0].area_code);
    try std.testing.expectEqualStrings("13800000000", rows[0].phone_number);
    try std.testing.expectEqualStrings("testuser01", rows[0].account);
}

test "xlsx: header-name column mapping + empty-row termination" {
    const allocator = std.testing.allocator;
    // Shuffled columns must still land in the right fields; the trailing
    // empty row terminates parsing (Go ParseSheet rule).
    const headers = [_][]const u8{ "password", "user_id", "nickname", "area_code", "phone_number" };
    const row1 = [_][]const u8{ "pw123456", "u1", "Alice & Bob", "+86", "13800000001" };
    const row2 = [_][]const u8{ "pw123456", "u2", "Carol", "+1", "2025550123" };
    const empty = [_][]const u8{ "", "", "", "", "" };
    const ghost = [_][]const u8{ "pw123456", "u3", "Ghost", "+86", "13800000003" };
    const bytes = try buildWorkbook(allocator, &.{ &headers, &row1, &row2, &empty, &ghost });
    defer allocator.free(bytes);

    const rows = try parseUserSheet(allocator, bytes);
    defer freeUserRows(allocator, rows);
    try std.testing.expectEqual(@as(usize, 2), rows.len);
    try std.testing.expectEqualStrings("u1", rows[0].user_id);
    try std.testing.expectEqualStrings("Alice & Bob", rows[0].nickname);
    try std.testing.expectEqualStrings("u2", rows[1].user_id);
}

test "xlsx: rejects non-zip input" {
    const allocator = std.testing.allocator;
    try std.testing.expectError(error.InvalidXlsx, parseUserSheet(allocator, "not a workbook"));
}
