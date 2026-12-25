//! The path of something that another program made for the app, for as long as it is needed.

pub const KeptPath = struct {
    bytes: [256]u8 = undefined,
    size: u16 = 0,

    pub fn keep(path: *KeptPath, text: []const u8) error{NotSent}!void {
        if (text.len > path.bytes.len) return error.NotSent;
        @memcpy(path.bytes[0..text.len], text);
        path.size = @intCast(text.len);
    }

    pub fn slice(path: *const KeptPath) []const u8 {
        return path.bytes[0..path.size];
    }
};
