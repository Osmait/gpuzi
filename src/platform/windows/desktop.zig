//! What the desktop does for an app on Windows: it opens links and files, says what the person
//! prefers and when the computer sleeps, and keeps the books of the rest. As on a Mac, the books
//! are the ones of `../desktop.zig` with no bus behind, so whatever is not here is answered as not
//! there (ADR 0141).

const std = @import("std");
const stdx = @import("stdx");
const win32 = @import("win32.zig");
const Books = @import("../desktop.zig").Desktop;
const DesktopNews = @import("../desktop.zig").DesktopNews;
const EventQueue = @import("../event.zig").EventQueue;
const PollList = @import("../poll_list.zig").PollList;
const PowerNews = @import("../power.zig").PowerNews;
const RegistryWatch = registry.RegistryWatch;
const WindowIndex = stdx.WindowIndex;
const registry = @import("registry_watch.zig");
const literal = std.unicode.utf8ToUtf16LeStringLiteral;

extern "shell32" fn ShellExecuteW(
    ?win32.Window,
    verb: ?win32.Text,
    file: win32.Text,
    arguments: ?win32.Text,
    folder: ?win32.Text,
    show: i32,
) callconv(.winapi) isize;

const path_units_max = 32 << 10;

pub const WinDesktop = struct {
    books: Books,
    /// False with a script, and with a bus that a test brings. Then the books do everything.
    is_own: bool,
    is_scripted: bool,
    scheme: RegistryWatch = .{},
    text_size: RegistryWatch = .{},
    /// Another one is for a test, which leaves this computer as the person has it.
    wants_motion: *const fn () bool = &system_moves,
    play_sound: *const fn () void = &system_sound,

    pub const Options = Books.Options;

    pub fn init(allocator: std.mem.Allocator, options: Options) error{OutOfMemory}!WinDesktop {
        const is_own = !options.is_scripted and options.address == null;
        var asked = options;
        if (is_own) {
            asked.address = "";
            asked.hears_power = false;
        }
        return .{
            .books = try .init(allocator, asked),
            .is_own = is_own,
            .is_scripted = options.is_scripted,
            .scheme = if (is_own) .start(registry.scheme) else .{},
            .text_size = if (is_own) .start(registry.text_size) else .{},
        };
    }

    pub fn deinit(desktop: *WinDesktop, allocator: std.mem.Allocator) void {
        desktop.scheme.deinit();
        desktop.text_size.deinit();
        desktop.books.deinit(allocator);
        desktop.* = undefined;
    }

    // What the app asks for.

    /// There is no dialog yet, and the app hears it.
    pub fn choose_files(
        desktop: *WinDesktop,
        window: WindowIndex,
        parent: []const u8,
        asked: stdx.FilesAsked,
    ) bool {
        return desktop.books.choose_files(window, parent, asked);
    }

    pub fn forget(desktop: *WinDesktop, window: WindowIndex) void {
        desktop.books.forget(window);
    }

    pub fn ask_secret(desktop: *WinDesktop, asked: stdx.SecretAsked) bool {
        return desktop.books.ask_secret(asked);
    }

    pub fn close_secret(desktop: *WinDesktop) void {
        desktop.books.close_secret();
    }

    pub fn show_screen(desktop: *WinDesktop, parent: []const u8, asked: stdx.ScreenAsked) bool {
        return desktop.books.show_screen(parent, asked);
    }

    pub fn stop_screen(desktop: *WinDesktop, video: stdx.VideoIndex) void {
        desktop.books.stop_screen(video);
    }

    pub fn screen_frame(desktop: *const WinDesktop, video: stdx.VideoIndex) ?stdx.VideoFrame {
        return desktop.books.screen_frame(video);
    }

    /// Only what is a link. Windows would start a program for what is the path of one.
    pub fn open_link(desktop: *WinDesktop, parent: []const u8, link: []const u8) void {
        if (!desktop.is_own) return desktop.books.open_link(parent, link);
        if (is_link(link)) open(parent, link, null);
    }

    /// With the app that the person has for it. A program is not started: its folder is shown.
    pub fn open_file(desktop: *WinDesktop, parent: []const u8, path: []const u8) void {
        if (!desktop.is_own) return desktop.books.open_file(parent, path);
        if (!is_path(path)) return;
        if (starts_program(path)) return desktop.show_in_folder(parent, path);
        open(parent, path, null);
    }

    pub fn show_in_folder(desktop: *WinDesktop, parent: []const u8, path: []const u8) void {
        if (!desktop.is_own) return desktop.books.show_in_folder(parent, path);
        if (!is_path(path)) return;
        var room: [path_units_max]u8 = undefined;
        const chosen = std.fmt.bufPrint(&room, "/select,\"{s}\"", .{path}) catch return;
        open(parent, "explorer.exe", chosen);
    }

    pub fn tell_file(
        desktop: *WinDesktop,
        parent: []const u8,
        wish: stdx.FileWish,
        path: []const u8,
    ) void {
        desktop.books.tell_file(parent, wish, path);
    }

    pub fn show_notice(desktop: *WinDesktop, notice: stdx.Notice) u32 {
        // Windows has the sound even though it cannot show the notice here yet.
        if (desktop.is_own and notice.sound == .system) desktop.play_sound();
        return desktop.books.show_notice(notice);
    }

    /// Only a test with a bus has a dock that takes a count.
    pub fn set_badge(desktop: *WinDesktop, count: u32) void {
        if (!desktop.is_own) desktop.books.set_badge(count);
    }

    pub fn close_notice(desktop: *WinDesktop, ticket: u32) void {
        desktop.books.close_notice(ticket);
    }

    pub fn has_tray(desktop: *const WinDesktop) bool {
        return desktop.books.has_tray();
    }

    pub fn shown_tray(desktop: *const WinDesktop) ?stdx.Tray {
        return desktop.books.shown_tray();
    }

    pub fn show_tray(desktop: *WinDesktop, tray: ?stdx.Tray) error{TrayFull}!void {
        return desktop.books.show_tray(tray);
    }

    pub fn asked_shortcuts(desktop: *const WinDesktop) []const stdx.GlobalShortcut {
        return desktop.books.asked_shortcuts();
    }

    pub fn ask_global_shortcuts(
        desktop: *WinDesktop,
        asked: []const stdx.GlobalShortcut,
    ) error{ShortcutsFull}!void {
        return desktop.books.ask_global_shortcuts(asked);
    }

    pub fn give_to_first(
        desktop: *WinDesktop,
        arguments: []const [:0]const u8,
    ) error{LinksRefused}!bool {
        return desktop.books.give_to_first(arguments);
    }

    /// The system has what the app asked for as soon as it was asked.
    pub fn leave(desktop: *WinDesktop) void {
        desktop.books.leave();
    }

    pub fn take_token(desktop: *WinDesktop) ?[:0]const u8 {
        return desktop.books.take_token();
    }

    pub fn take_call(desktop: *WinDesktop) ?[:0]const u8 {
        return desktop.books.take_call();
    }

    // The loop of the app.

    pub fn is_behind(desktop: *const WinDesktop) bool {
        return desktop.books.is_behind();
    }

    /// A change of what the person prefers wakes every window up, so it is read again here.
    pub fn prepare_wait(desktop: *WinDesktop, list: *PollList) void {
        if (desktop.is_own) desktop.read_person();
        desktop.books.prepare_wait(list);
    }

    fn read_person(desktop: *WinDesktop) void {
        const books = &desktop.books;
        if (desktop.scheme.news()) |is_light| {
            books.scheme.hear(if (is_light != 0) .light else .dark);
        }
        if (desktop.text_size.news()) |percent| books.text_scale.hear(text_scale_of(percent));
        books.reduces_motion.hear(!desktop.wants_motion());
    }

    /// What the first window heard of it, which has it no more afterwards.
    pub fn hear_power(desktop: *WinDesktop, heard: *PowerNews) void {
        if (!desktop.is_own) return;
        const news = &desktop.books.power_news;
        if (heard.fell_asleep) news.sleep(true);
        if (heard.woke) news.sleep(false);
        news.save(heard.is_saving);
        heard.* = .{ .is_saving = heard.is_saving };
    }

    pub fn after_wait(desktop: *WinDesktop, list: *const PollList) void {
        desktop.books.after_wait(list);
    }

    pub fn pump(desktop: *WinDesktop, time_ns: u64, queue: *EventQueue) void {
        desktop.books.pump(time_ns, queue);
    }

    pub fn deliver(desktop: *const WinDesktop, time_ns: u64, queue: *EventQueue) void {
        desktop.books.deliver(time_ns, queue);
    }

    pub fn hears(desktop: *WinDesktop, news: DesktopNews) bool {
        return desktop.books.hears(news);
    }

    pub fn is_choosing(desktop: *const WinDesktop, window: WindowIndex) bool {
        return desktop.books.is_choosing(window);
    }
};

fn open(parent: []const u8, what: []const u8, arguments: ?[]const u8) void {
    var room: [path_units_max]u16 = undefined;
    var room_of_arguments: [path_units_max]u16 = undefined;
    const said = if (arguments) |some| win32.wide(some, &room_of_arguments).ptr else null;
    const shown = 1;
    const number = std.fmt.parseInt(usize, parent, 16) catch 0;
    const window: ?win32.Window = @ptrFromInt(number);
    const verb = literal("open");
    _ = ShellExecuteW(window, verb, win32.wide(what, &room), said, null, shown);
}

fn system_sound() void {
    // MB_ICONINFORMATION uses the sound the person chose for a notice.
    _ = win32.MessageBeep(0x40);
}

/// "Animation effects" in the settings of the system.
fn system_moves() bool {
    const asks_whether_it_moves = 0x1042;
    var moves: i32 = 1;
    _ = win32.SystemParametersInfoW(asks_whether_it_moves, 0, &moves, 0);
    return moves != 0;
}

/// From the percents of the system, which gives no others.
fn text_scale_of(percent: u32) f32 {
    return @as(f32, @floatFromInt(std.math.clamp(percent, 100, 225))) / 100;
}

/// A word, two dots and something. With one letter it is a disk, and `file:` may be a program.
fn is_link(text: []const u8) bool {
    if (!std.unicode.utf8ValidateSlice(text) or text.len >= path_units_max) return false;
    const end = std.mem.findScalar(u8, text, ':') orelse return false;
    if (end < 2 or end + 1 == text.len or !std.ascii.isAlphabetic(text[0])) return false;
    for (text[0..end]) |letter| {
        const is_right = std.ascii.isAlphanumeric(letter) or
            std.mem.findScalar(u8, "+-.", letter) != null;
        if (!is_right) return false;
    }
    for (text) |letter| if (letter < ' ') return false;
    return !std.ascii.eqlIgnoreCase(text[0..end], "file") and
        !std.ascii.eqlIgnoreCase(text[0..end], "shell");
}

/// A whole one. No name on Windows has any of these letters, so nothing gets out of the quotes.
fn is_path(text: []const u8) bool {
    if (!std.unicode.utf8ValidateSlice(text) or text.len + 16 >= path_units_max) return false;
    for (text) |letter| {
        if (letter < ' ' or std.mem.findScalar(u8, "\"<>|?*", letter) != null) return false;
    }
    return std.fs.path.isAbsoluteWindows(text);
}

const programs = [_][]const u8{
    ".exe", ".com", ".bat", ".cmd", ".ps1", ".vbs", ".js", ".msi", ".lnk",
};
extern "shlwapi" fn AssocIsDangerous(win32.Text) callconv(.winapi) i32;

fn starts_program(path: []const u8) bool {
    var room: [256]u16 = undefined;
    // Windows forgets the dots and the spaces at the end of a name, and this must not.
    const name = std.mem.trimEnd(u8, path, ". ");
    const ending = std.fs.path.extension(name);
    if (ending.len == 0) return false;
    if (AssocIsDangerous(win32.wide(ending, &room)) != 0) return true;
    for (programs) |known| {
        if (std.ascii.eqlIgnoreCase(known, ending)) return true;
    }
    return false;
}

test "windows desktop: only a link is opened as one" {
    for ([_][]const u8{ "https://a.b", "mailto:a@b", "x-notes+1.2:one" }) |link| {
        try std.testing.expect(is_link(link));
    }
    for ([_][]const u8{
        "",     "C:\\a.exe", "calc.exe",    "file:///C:/a.exe", "shell:startup", "https:",
        "1a:b", "a b:c",     "https://a\n", "\xff:a",
    }) |other| try std.testing.expect(!is_link(other));
}

test "windows desktop: a path is whole, and one of a program is told from a document" {
    try std.testing.expect(is_path("C:\\año\\a.txt"));
    for ([_][]const u8{ "", "a.txt", "C:\\a\" /b", "C:\\a\n" }) |other| {
        try std.testing.expect(!is_path(other));
    }
    for ([_][]const u8{ "C:\\a.exe", "C:\\a.EXE. ", "C:\\a.txt.bat" }) |path| {
        try std.testing.expect(starts_program(path));
    }
    for ([_][]const u8{ "C:\\a.txt", "C:\\a", "C:\\exe" }) |path| {
        try std.testing.expect(!starts_program(path));
    }
}

test "windows desktop: that the person wants less motion is said once, each time that it changes" {
    const Person = struct {
        var moves: bool = true;

        fn wants_motion() bool {
            return moves;
        }
    };
    const allocator = std.testing.allocator;
    var queue: EventQueue = try .init(allocator, 16);
    defer queue.deinit(allocator);
    queue.want(.{ .desktop = true });
    var desktop: WinDesktop = try .init(allocator, .{ .name = "test" });
    defer desktop.deinit(allocator);
    desktop.wants_motion = &Person.wants_motion;
    for ([_]bool{ true, false }) |reduces| {
        Person.moves = !reduces;
        var count: u32 = 0;
        for (0..6) |_| {
            var list: PollList = .{};
            desktop.prepare_wait(&list);
            desktop.after_wait(&list);
            desktop.deliver(1, &queue);
            const entry = queue.pop() orelse continue;
            if (!desktop.hears(entry.event.desktop)) continue;
            if (entry.event.desktop != .reduces_motion) continue;
            try std.testing.expectEqual(reduces, entry.event.desktop.reduces_motion);
            count += 1;
        }
        try std.testing.expectEqual(1, count);
    }
    // What this computer says has an answer, whatever it is.
    _ = system_moves();
}

test "windows desktop: the size of the texts goes from the percents of the system to a factor" {
    for ([_]u32{ 0, 100, 150, 225, 900 }, [_]f32{ 1, 1, 1.5, 2.25, 2.25 }) |percent, scale| {
        try std.testing.expectEqual(scale, text_scale_of(percent));
    }
}

test "windows desktop: only a notice that asks for a sound gets one" {
    const Heard = struct {
        var count: u32 = 0;
        fn sound() void {
            count += 1;
        }
    };
    const allocator = std.testing.allocator;
    var desktop: WinDesktop = try .init(allocator, .{ .name = "test" });
    defer desktop.deinit(allocator);
    desktop.play_sound = &Heard.sound;
    for ([_]stdx.Notice.Sound{ .automatic, .system, .silent }) |sound| {
        _ = desktop.show_notice(.{ .title = "News", .sound = sound });
    }
    try std.testing.expectEqual(1, Heard.count);
}
