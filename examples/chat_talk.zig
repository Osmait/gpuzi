//! What was said: messages of words, photos and a chart. The older ones come when somebody asks.

const std = @import("std");

pub const Message = struct {
    is_mine: bool,
    what: union(enum) {
        /// In the store of the talk, or in the program.
        words: []const u8,
        /// In `chat_view.photos`.
        photo: u32,
        chart,
    },
};

/// With room for messages before the first one and after the last one.
pub const Talk = struct {
    all: []Message,
    first: u32,
    end: u32,
    /// The words that were written here, one message after another.
    written: []u8,
    written_size: u32 = 0,
    /// The number of the first one. It goes down as older ones come, so the numbers of the others
    /// stay.
    numbered_from: i64 = 0,

    pub fn init(allocator: std.mem.Allocator, older: u32, newer: u32, bytes: u32) !Talk {
        const all = try allocator.alloc(Message, older + newer);
        errdefer allocator.free(all);
        return .{
            .all = all,
            .first = older,
            .end = older,
            .written = try allocator.alloc(u8, bytes),
        };
    }

    pub fn deinit(talk: *Talk, allocator: std.mem.Allocator) void {
        allocator.free(talk.written);
        allocator.free(talk.all);
        talk.* = undefined;
    }

    pub fn messages(talk: *const Talk) []const Message {
        return talk.all[talk.first..talk.end];
    }

    /// False when there is no room for it.
    pub fn add(talk: *Talk, message: Message) bool {
        if (talk.end == talk.all.len) return false;
        talk.all[talk.end] = message;
        talk.end += 1;
        return true;
    }

    /// Keeps a copy of the words.
    pub fn write(talk: *Talk, words: []const u8) bool {
        if (words.len > talk.written.len - talk.written_size) return false;
        const kept = talk.written[talk.written_size..][0..words.len];
        @memcpy(kept, words);
        if (!talk.add(.{ .is_mine = true, .what = .{ .words = kept } })) return false;
        talk.written_size += @intCast(words.len);
        return true;
    }

    /// The last one of `older` is the one before the first.
    pub fn put_before(talk: *Talk, older: []const Message) u32 {
        const count: u32 = @intCast(@min(older.len, talk.first));
        talk.first -= count;
        @memcpy(talk.all[talk.first..][0..count], older[older.len - count ..]);
        talk.numbered_from -= count;
        return count;
    }
};
