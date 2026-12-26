//! Whether the person of Windows prefers light or dark. It is in the registry, and reading it takes
//! too long to do it in each turn of the app, so Windows says when something there changes.

const std = @import("std");
const stdx = @import("stdx");
const win32 = @import("win32.zig");
const literal = std.unicode.utf8ToUtf16LeStringLiteral;

const Key = ?*opaque {};

extern "advapi32" fn RegOpenKeyExW(usize, win32.Text, u32, u32, *Key) callconv(.winapi) i32;
extern "advapi32" fn RegCloseKey(Key) callconv(.winapi) i32;
extern "advapi32" fn RegNotifyChangeKeyValue(
    Key,
    with_inner: i32,
    what: u32,
    win32.Handle,
    returns_at_once: i32,
) callconv(.winapi) i32;
extern "advapi32" fn RegGetValueW(
    Key,
    inner: ?win32.Text,
    name: win32.Text,
    flags: u32,
    kind: ?*u32,
    *anyopaque,
    *u32,
) callconv(.winapi) i32;

/// HKEY_CURRENT_USER is a number whose sign goes up to the last bit.
const root: usize = 0xffffffff80000001;
const name = literal("AppsUseLightTheme");

pub const SchemeWatch = struct {
    /// Null before Windows 10, which has no such thing.
    key: Key = null,
    /// It rings when something of the key changed.
    bell: win32.Handle = null,

    pub const of_person = literal(
        "Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize",
    );

    pub fn start(place: win32.Text) SchemeWatch {
        const reads_and_hears = 0x0001 | 0x0010;
        var watch: SchemeWatch = .{};
        if (RegOpenKeyExW(root, place, 0, reads_and_hears, &watch.key) != 0) return .{};
        // It has rung already, so that the first `news` reads what there is.
        watch.bell = win32.CreateEventW(null, 0, 1, null);
        return watch;
    }

    pub fn deinit(watch: *SchemeWatch) void {
        if (watch.key != null) _ = RegCloseKey(watch.key);
        if (watch.bell != null) _ = win32.CloseHandle(watch.bell);
        watch.* = undefined;
    }

    /// Null when nothing changed since the last time.
    pub fn news(watch: *SchemeWatch) ?stdx.ColorScheme {
        if (watch.key == null) return null;
        // Without a bell to have, it is read each time.
        if (watch.bell != null) {
            const rang = 0;
            if (win32.WaitForSingleObject(watch.bell, 0) != rang) return null;
            // Before reading, or a change between both would not be heard. Any thread may end.
            const values_of_any_thread = 0x0000_0004 | 0x1000_0000;
            _ = RegNotifyChangeKeyValue(watch.key, 0, values_of_any_thread, watch.bell, 1);
        }
        const only_number = 0x10;
        var said: u32 = 0;
        var size: u32 = @sizeOf(u32);
        if (RegGetValueW(watch.key, null, name, only_number, null, &said, &size) != 0) return null;
        return if (said != 0) .light else .dark;
    }
};

extern "advapi32" fn RegSetKeyValueW(
    usize,
    win32.Text,
    name: win32.Text,
    kind: u32,
    *const anyopaque,
    size: u32,
) callconv(.winapi) i32;
extern "advapi32" fn RegDeleteKeyW(usize, win32.Text) callconv(.winapi) i32;

test "windows scheme: it is read when it changed, and not in each turn" {
    // One of its own, and not what the person chose.
    const place = literal("Software\\gpuzi-test-scheme");
    defer _ = RegDeleteKeyW(root, place);
    var before: SchemeWatch = .start(place);
    try std.testing.expectEqual(null, before.news());
    before.deinit();
    const number = 4;
    var is_light: u32 = 1;
    try std.testing.expectEqual(0, RegSetKeyValueW(root, place, name, number, &is_light, 4));
    var watch: SchemeWatch = .start(place);
    defer watch.deinit();
    try std.testing.expectEqual(.light, watch.news());
    for (0..3) |_| try std.testing.expectEqual(null, watch.news());
    is_light = 0;
    try std.testing.expectEqual(0, RegSetKeyValueW(root, place, name, number, &is_light, 4));
    // Windows rings from another place, a little later.
    const long_enough_ms = 5_000;
    try std.testing.expectEqual(0, win32.WaitForSingleObject(watch.bell, long_enough_ms));
    _ = win32.SetEvent(watch.bell);
    try std.testing.expectEqual(.dark, watch.news());
    try std.testing.expectEqual(null, watch.news());
}
