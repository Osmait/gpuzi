//! Writes some files as a squashfs, version 4.0: the kind of disk, compressed and only to be read,
//! that an AppImage has inside. Only what such a file needs: small tables that are not compressed,
//! no fragments, and nothing of who made it or when. The same files give the same bytes.

const std = @import("std");

/// What each block of a file has before it is compressed.
const block_size = 128 << 10;
/// The same for a block of the tables, which are written as they are, after their size.
const table_block_size = 8 << 10;
/// Says of a block of the tables that it is not compressed.
const table_plain: u16 = 0x8000;
/// The same of a block of a file.
const block_plain: u32 = 1 << 24;
const nothing = std.math.maxInt(u64);
/// The table of nodes is not compressed, and there are no fragments and no attributes.
const flags = 0x0001 | 0x0010 | 0x0200;
const superblock_size = 96;
/// Whoever mounts it reads whole blocks of this.
const disk_block_size = 4 << 10;

pub const Entry = struct {
    /// From the root, without a `/` at its start. The folders on the way are made.
    path: []const u8,
    what: union(enum) {
        file: struct { bytes: []const u8, runs: bool = false },
        /// Where it points to, from the folder that it is in.
        link: []const u8,
    },
};

const Kind = enum(u16) { folder = 1, file = 2, link = 3 };

const Node = struct {
    path: []const u8,
    /// Null for a folder.
    entry: ?*const Entry,
    number: u32,
    kind: Kind,
    /// Where it is in the table of nodes.
    place: Place = .{ .block = 0, .offset = 0 },
};

/// In a table: where its block starts, and where in that block before anything is written.
const Place = struct { block: u32, offset: u16 };

/// Bytes that are cut in blocks at the end.
const Table = struct {
    bytes: std.Io.Writer.Allocating,

    fn place(table: *const Table) Place {
        const at = table.bytes.writer.end;
        return .{
            .block = @intCast(at / table_block_size * (table_block_size + @sizeOf(u16))),
            .offset = @intCast(at % table_block_size),
        };
    }

    fn put(table: *Table, comptime T: type, value: T) !void {
        try table.bytes.writer.writeInt(T, value, .little);
    }

    fn write_to(table: *const Table, writer: *std.Io.Writer) !void {
        var left = table.bytes.writer.buffered();
        while (left.len > 0) {
            const part = left[0..@min(left.len, table_block_size)];
            try writer.writeInt(u16, table_plain | @as(u16, @intCast(part.len)), .little);
            try writer.writeAll(part);
            left = left[part.len..];
        }
    }
};

/// No two of `entries` may have the same path, and none may be inside of a file.
pub fn write(arena: std.mem.Allocator, entries: []const Entry) ![]const u8 {
    const nodes = try nodes_of(arena, entries);
    var disk: std.Io.Writer.Allocating = .init(arena);
    const writer = &disk.writer;
    try writer.splatByteAll(0, superblock_size);
    var table: Table = .{ .bytes = .init(arena) };
    var names: Table = .{ .bytes = .init(arena) };
    // What is in a folder comes after it in the list, and has to be written before.
    var index = nodes.len;
    while (index > 0) {
        index -= 1;
        const node = &nodes[index];
        if (node.kind == .folder) {
            try write_folder(&table, &names, nodes, node);
        } else try write_entry(arena, writer, &table, node);
    }
    const table_start = writer.end;
    try table.write_to(writer);
    const names_start = writer.end;
    try names.write_to(writer);
    // The only person here is the first one of every system, for all of the files.
    const people_start = writer.end;
    try writer.writeInt(u16, table_plain | @sizeOf(u32), .little);
    try writer.writeInt(u32, 0, .little);
    const list_start = writer.end;
    try writer.writeInt(u64, people_start, .little);
    const size = writer.end;
    try writer.splatByteAll(0, std.mem.alignForward(usize, size, disk_block_size) - size);
    const root = nodes[0].place;
    var superblock: std.Io.Writer = .fixed(disk.written()[0..superblock_size]);
    try superblock.writeAll("hsqs");
    // How many there are, the time, the size of a block and the fragments.
    for ([_]u32{ @intCast(nodes.len), 0, block_size, 0 }) |word| {
        try superblock.writeInt(u32, word, .little);
    }
    // Compressed as in zlib, the size again as a power of two, the people and the version.
    for ([_]u16{ 1, std.math.log2_int(u32, block_size), flags, 1, 4, 0 }) |half| {
        try superblock.writeInt(u16, half, .little);
    }
    for ([_]u64{
        @as(u64, root.block) << 16 | root.offset,
        size,
        list_start,
        // No attributes, and after the tables no fragments and nothing for a server of files.
        nothing,
        table_start,
        names_start,
        people_start,
        nothing,
    }) |long| try superblock.writeInt(u64, long, .little);
    if (superblock.end != superblock_size) unreachable;
    return disk.written();
}

/// The entries and all of their folders, each one after the folder that it is in, and those of one
/// folder in the order of their names. The first one is the root.
fn nodes_of(arena: std.mem.Allocator, entries: []const Entry) ![]Node {
    var nodes: std.ArrayList(Node) = .empty;
    try nodes.append(arena, .{ .path = "", .entry = null, .number = 0, .kind = .folder });
    for (entries) |*entry| {
        const kind: Kind = if (entry.what == .file) .file else .link;
        try nodes.append(arena, .{ .path = entry.path, .entry = entry, .number = 0, .kind = kind });
        var folder = folder_of(entry.path);
        while (folder.len > 0) : (folder = folder_of(folder)) {
            const is_known = for (nodes.items) |node| {
                if (std.mem.eql(u8, node.path, folder)) break true;
            } else false;
            if (is_known) break;
            const made: Node = .{ .path = folder, .entry = null, .number = 0, .kind = .folder };
            try nodes.append(arena, made);
        }
    }
    std.mem.sort(Node, nodes.items, {}, struct {
        fn less(_: void, left: Node, right: Node) bool {
            return std.mem.lessThan(u8, left.path, right.path);
        }
    }.less);
    for (nodes.items, 1..) |*node, number| node.number = @intCast(number);
    return nodes.items;
}

fn folder_of(path: []const u8) []const u8 {
    return std.fs.path.dirnamePosix(path) orelse "";
}

fn write_common(table: *Table, node: *Node, runs: bool) !void {
    node.place = table.place();
    try table.put(u16, @backingInt(node.kind));
    try table.put(u16, if (runs) 0o755 else 0o644);
    // Who it is of, twice, and the time.
    try table.put(u32, 0);
    try table.put(u32, 0);
    try table.put(u32, node.number);
}

fn write_entry(
    arena: std.mem.Allocator,
    writer: *std.Io.Writer,
    table: *Table,
    node: *Node,
) !void {
    switch (node.entry.?.what) {
        .link => |target| {
            try write_common(table, node, true);
            try table.put(u32, 1);
            try table.put(u32, @intCast(target.len));
            try table.bytes.writer.writeAll(target);
        },
        .file => |file| {
            const start = std.math.cast(u32, writer.end) orelse return error.TooLarge;
            const size = std.math.cast(u32, file.bytes.len) orelse return error.TooLarge;
            try write_common(table, node, file.runs);
            try table.put(u32, start);
            // No fragment.
            try table.put(u32, std.math.maxInt(u32));
            try table.put(u32, 0);
            try table.put(u32, size);
            var left = file.bytes;
            while (left.len > 0) {
                const part = left[0..@min(left.len, block_size)];
                const smaller = try compressed(arena, part);
                const kept = smaller orelse part;
                try writer.writeAll(kept);
                const mark = if (smaller == null) block_plain else 0;
                try table.put(u32, mark | @as(u32, @intCast(kept.len)));
                left = left[part.len..];
            }
        },
    }
}

/// Null when it does not get smaller.
fn compressed(arena: std.mem.Allocator, part: []const u8) !?[]const u8 {
    const flate = std.compress.flate;
    var file: std.Io.Writer.Allocating = try .initCapacity(arena, part.len + 1024);
    const room = try arena.alloc(u8, flate.max_window_len);
    var compress: flate.Compress = try .init(&file.writer, room, .zlib, .default);
    try compress.writer.writeAll(part);
    try compress.finish();
    return if (file.written().len < part.len) file.written() else null;
}

/// Its names, and then the folder itself. All that is in it has its place already.
fn write_folder(table: *Table, names: *Table, nodes: []const Node, node: *Node) !void {
    const start = names.place();
    const size_before = names.bytes.writer.end;
    var folders_inside: u32 = 0;
    var parent: u32 = @intCast(nodes.len + 1);
    for (nodes) |*other| {
        if (other.kind == .folder and node.path.len > 0) {
            if (std.mem.eql(u8, other.path, folder_of(node.path))) parent = other.number;
        }
        if (other.path.len == 0 or !std.mem.eql(u8, folder_of(other.path), node.path)) continue;
        folders_inside += @intFromBool(other.kind == .folder);
        const name = std.fs.path.basenamePosix(other.path);
        // One name after each header: how many there are less one, their block and their number.
        try names.put(u32, 0);
        try names.put(u32, other.place.block);
        try names.put(u32, other.number);
        try names.put(u16, other.place.offset);
        try names.put(u16, 0);
        try names.put(u16, @backingInt(other.kind));
        try names.put(u16, std.math.cast(u16, name.len - 1) orelse return error.TooLarge);
        try names.bytes.writer.writeAll(name);
    }
    const names_size = names.bytes.writer.end - size_before;
    try write_common(table, node, true);
    try table.put(u32, start.block);
    try table.put(u32, 2 + folders_inside);
    // As if it had the two names that every folder has.
    try table.put(u16, std.math.cast(u16, names_size + 3) orelse return error.TooLarge);
    try table.put(u16, start.offset);
    try table.put(u32, parent);
}

const Found = struct { bytes: []const u8, kind: Kind, runs: bool };

/// Only for the tests: it follows the disk as the system does, from its first bytes to one file.
pub fn read(arena: std.mem.Allocator, disk: []const u8, path: []const u8) !Found {
    if (!@import("builtin").is_test) @compileError("only for the tests");
    const reader: Reader = .{ .arena = arena, .disk = disk };
    var node = reader.word(u64, 32);
    var parts = std.mem.splitScalar(u8, path, '/');
    while (parts.next()) |name| node = try reader.find(node, name) orelse return error.NotFound;
    return reader.open(node);
}

const Reader = struct {
    arena: std.mem.Allocator,
    disk: []const u8,

    fn word(reader: Reader, comptime T: type, at: u64) T {
        return std.mem.readInt(T, reader.disk[@intCast(at)..][0..@sizeOf(T)], .little);
    }

    /// The table from one of its places on, without the size of each block.
    fn table(reader: Reader, start: u64, end: u64, place: u64) ![]const u8 {
        var bytes: std.ArrayList(u8) = .empty;
        var at = start + (place >> 16);
        while (at < end) {
            const size = reader.word(u16, at);
            try std.testing.expect(size & table_plain != 0);
            const part = reader.disk[@intCast(at + 2)..][0 .. size & ~table_plain];
            try bytes.appendSlice(reader.arena, part);
            at += 2 + part.len;
        }
        try std.testing.expectEqual(end, at);
        return bytes.items[@intCast(place & 0xffff)..];
    }

    fn node_at(reader: Reader, node: u64) !std.Io.Reader {
        return .fixed(try reader.table(reader.word(u64, 64), reader.word(u64, 72), node));
    }

    fn find(reader: Reader, node: u64, name: []const u8) !?u64 {
        var folder = try reader.node_at(node);
        try std.testing.expectEqual(1, try folder.takeInt(u16, .little));
        try folder.discardAll(14);
        const block: u64 = try folder.takeInt(u32, .little);
        try folder.discardAll(4);
        const size = try folder.takeInt(u16, .little) - 3;
        const place = block << 16 | try folder.takeInt(u16, .little);
        const names = try reader.table(reader.word(u64, 72), reader.word(u64, 80), place);
        var list: std.Io.Reader = .fixed(names[0..size]);
        var before: []const u8 = "";
        while (list.seek < size) {
            try std.testing.expectEqual(0, try list.takeInt(u32, .little));
            const start: u64 = try list.takeInt(u32, .little);
            try list.discardAll(4);
            const offset = try list.takeInt(u16, .little);
            try list.discardAll(4);
            const other = try list.take(try list.takeInt(u16, .little) + 1);
            // The system stops looking when it is past the place of a name.
            try std.testing.expect(std.mem.lessThan(u8, before, other));
            before = other;
            if (std.mem.eql(u8, other, name)) return start << 16 | offset;
        }
        return null;
    }

    fn open(reader: Reader, at: u64) !Found {
        var node = try reader.node_at(at);
        const kind: Kind = @fromBackingInt(try node.takeInt(u16, .little));
        const runs = try node.takeInt(u16, .little) & 0o111 != 0;
        try node.discardAll(12);
        if (kind == .folder) return .{ .bytes = "", .kind = kind, .runs = runs };
        if (kind == .link) {
            try node.discardAll(4);
            const target = try node.take(try node.takeInt(u32, .little));
            return .{ .bytes = target, .kind = kind, .runs = runs };
        }
        var start: usize = try node.takeInt(u32, .little);
        try std.testing.expectEqual(std.math.maxInt(u32), try node.takeInt(u32, .little));
        try node.discardAll(4);
        const size = try node.takeInt(u32, .little);
        var bytes: std.Io.Writer.Allocating = .init(reader.arena);
        while (bytes.writer.end < size) {
            const mark = try node.takeInt(u32, .little);
            const kept = reader.disk[start..][0 .. mark & ~block_plain];
            start += kept.len;
            // The system refuses a larger one.
            try std.testing.expect(kept.len <= block_size);
            if (mark & block_plain != 0) {
                try bytes.writer.writeAll(kept);
                continue;
            }
            var input: std.Io.Reader = .fixed(kept);
            var room: [std.compress.flate.max_window_len]u8 = undefined;
            var plain: std.compress.flate.Decompress = .init(&input, .zlib, &room);
            const count = try plain.reader.streamRemaining(&bytes.writer);
            try std.testing.expectEqual(@min(block_size, size - (bytes.writer.end - count)), count);
        }
        return .{ .bytes = bytes.written(), .kind = kind, .runs = runs };
    }
};

test "squashfs: every file comes back, also one of many blocks and one that does not get smaller" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    const text = try allocator.alloc(u8, 3 * block_size + 7);
    for (text, 0..) |*letter, index| letter.* = @truncate(index / 100);
    const noise = try allocator.alloc(u8, block_size + 1);
    var random: std.Random.DefaultPrng = .init(1);
    random.random().bytes(noise);
    const entries = [_]Entry{
        .{ .path = "usr/bin/a", .what = .{ .file = .{ .bytes = text, .runs = true } } },
        .{ .path = "usr/lib/noise", .what = .{ .file = .{ .bytes = noise } } },
        .{ .path = "empty", .what = .{ .file = .{ .bytes = "" } } },
        .{ .path = "AppRun", .what = .{ .link = "usr/bin/a" } },
    };
    const disk = try write(allocator, &entries);
    try std.testing.expectEqualSlices(u8, disk, try write(allocator, &entries));
    try std.testing.expectEqual(0, disk.len % disk_block_size);
    try std.testing.expect(disk.len < noise.len + block_size);
    for (entries) |entry| {
        const found = try read(allocator, disk, entry.path);
        switch (entry.what) {
            .file => |file| {
                try std.testing.expectEqual(.file, found.kind);
                try std.testing.expectEqualSlices(u8, file.bytes, found.bytes);
                try std.testing.expectEqual(file.runs, found.runs);
            },
            .link => |target| {
                try std.testing.expectEqual(.link, found.kind);
                try std.testing.expectEqualStrings(target, found.bytes);
            },
        }
    }
    try std.testing.expectEqual(.folder, (try read(allocator, disk, "usr/lib")).kind);
    try std.testing.expectError(error.NotFound, read(allocator, disk, "usr/share"));
}

test "squashfs: tables of more than one block, with folders before and after others" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    var entries: [700]Entry = undefined;
    for (&entries, 0..) |*entry, index| {
        const names = .{ index % 7, index };
        const path = try std.fmt.allocPrint(allocator, "folder-{d}/file-{d}", names);
        entry.* = .{ .path = path, .what = .{ .file = .{ .bytes = path } } };
    }
    const disk = try write(allocator, &entries);
    for (entries) |entry| {
        const found = try read(allocator, disk, entry.path);
        try std.testing.expectEqualStrings(entry.path, found.bytes);
    }
}
