//! The notes themselves, each one with room for the longest. There is always one that is chosen.

const std = @import("std");

pub const Book = struct {
    /// `bytes_max` for each note, one after the other.
    room: []u8,
    /// How long the note in each place is.
    sizes: []u32,
    /// The places, in the order of the list. After `count` come the free ones.
    order: []u32,
    count: u32 = 0,
    /// In the order of the list.
    chosen: u32 = 0,
    bytes_max: u32,

    pub fn init(allocator: std.mem.Allocator, notes_max: u32, bytes_max: u32) !Book {
        const room = try allocator.alloc(u8, notes_max * bytes_max);
        errdefer allocator.free(room);
        const sizes = try allocator.alloc(u32, notes_max);
        errdefer allocator.free(sizes);
        // A free place says nothing, so that the same notes are always the same bytes.
        @memset(sizes, 0);
        const order = try allocator.alloc(u32, notes_max);
        for (order, 0..) |*place, index| place.* = @intCast(index);
        return .{ .room = room, .sizes = sizes, .order = order, .bytes_max = bytes_max };
    }

    pub fn deinit(book: *Book, allocator: std.mem.Allocator) void {
        allocator.free(book.order);
        allocator.free(book.sizes);
        allocator.free(book.room);
        book.* = undefined;
    }

    /// The notes that there are, in their places, to go back to them.
    pub fn snapshot(book: *const Book, room: []u8) ?usize {
        var used: usize = 0;
        for ([_][]const u8{
            std.mem.asBytes(&[2]u32{ book.count, book.chosen }),
            std.mem.sliceAsBytes(book.order),
            std.mem.sliceAsBytes(book.sizes),
        }) |part| {
            if (part.len > room.len - used) return null;
            @memcpy(room[used..][0..part.len], part);
            used += part.len;
        }
        for (0..book.count) |index| {
            const bytes = book.text(@intCast(index));
            if (bytes.len > room.len - used) return null;
            @memcpy(room[used..][0..bytes.len], bytes);
            used += bytes.len;
        }
        return used;
    }

    pub fn restore(book: *Book, bytes: []const u8) void {
        const said = std.mem.bytesToValue([2]u32, bytes[0..8]);
        book.count = said[0];
        book.chosen = said[1];
        var rest = bytes[8..];
        for ([_][]u32{ book.order, book.sizes }) |list| {
            const part = std.mem.sliceAsBytes(list);
            @memcpy(part, rest[0..part.len]);
            rest = rest[part.len..];
        }
        for (book.order[0..book.count]) |place| {
            const size = book.sizes[place];
            @memcpy(book.room[place * book.bytes_max ..][0..size], rest[0..size]);
            rest = rest[size..];
        }
    }

    pub fn text(book: *const Book, index: u32) []const u8 {
        if (index >= book.count) return "";
        const place = book.order[index];
        return book.room[place * book.bytes_max ..][0..book.sizes[place]];
    }

    pub fn chosen_text(book: *const Book) []const u8 {
        return book.text(book.chosen);
    }

    /// At the top of the list, and chosen. False when there is no room.
    pub fn add(book: *Book, bytes: []const u8) bool {
        if (book.count == book.order.len or bytes.len > book.bytes_max) return false;
        const place = book.order[book.count];
        std.mem.copyBackwards(u32, book.order[1 .. book.count + 1], book.order[0..book.count]);
        book.order[0] = place;
        book.count += 1;
        book.chosen = 0;
        book.write_chosen(bytes);
        return true;
    }

    pub fn write_chosen(book: *Book, bytes: []const u8) void {
        // Writing without any note starts one.
        if (book.count == 0) {
            book.count = 1;
            book.chosen = 0;
        }
        const place = book.order[book.chosen];
        @memcpy(book.room[place * book.bytes_max ..][0..bytes.len], bytes);
        book.sizes[place] = @intCast(bytes.len);
    }

    /// The next one is chosen, or the last one.
    pub fn remove_chosen(book: *Book) void {
        if (book.count == 0) return;
        const place = book.order[book.chosen];
        const after = book.order[book.chosen..book.count];
        std.mem.copyForwards(u32, after[0 .. after.len - 1], after[1..]);
        after[after.len - 1] = place;
        book.sizes[place] = 0;
        book.count -= 1;
        book.chosen = @min(book.chosen, book.count -| 1);
    }
};

test "notes_book: the same notes are the same bytes, whatever was written before" {
    const gpa = std.testing.allocator;
    var book: Book = try .init(gpa, 3, 16);
    defer book.deinit(gpa);
    try std.testing.expect(book.add("kept"));
    var rooms: [3][64]u8 = undefined;
    const first = rooms[0][0..book.snapshot(&rooms[0]).?];
    for ([_][]const u8{ "a", "longer" }, rooms[1..]) |other, *room| {
        try std.testing.expect(book.add(other));
        book.remove_chosen();
        try std.testing.expectEqualSlices(u8, first, room[0..book.snapshot(room).?]);
    }
    // And going back to them leaves the places free.
    try std.testing.expect(book.add("another"));
    book.restore(first);
    try std.testing.expectEqualStrings("kept", book.chosen_text());
    try std.testing.expect(book.add("one") and book.add("two") and !book.add("three"));
    try std.testing.expectEqualStrings("kept", book.text(2));
}
