//! The path of something that another program made for the app, for as long as it is needed.

const is_path = @import("reader.zig").is_path;

pub const KeptPath = struct {
    bytes: [256]u8 = undefined,
    size: u16 = 0,

    /// What another program calls a path may be any text. With one that is none, or that does not
    /// fit, nothing can be asked of what it names.
    pub fn keep(path: *KeptPath, text: []const u8) error{NotSent}!void {
        path.size = 0;
        if (text.len > path.bytes.len or !is_path(text)) return error.NotSent;
        @memcpy(path.bytes[0..text.len], text);
        path.size = @intCast(text.len);
    }

    pub fn slice(path: *const KeptPath) []const u8 {
        return path.bytes[0..path.size];
    }
};
