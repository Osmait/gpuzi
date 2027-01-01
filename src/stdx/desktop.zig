//! What an app and the desktop say to each other besides the window (ADR 0053). It is here
//! because both the core and the platform use it, and neither knows the other.

const std = @import("std");

/// What the person prefers in the whole desktop.
pub const ColorScheme = enum(u8) {
    /// They did not say, or there is nobody to ask.
    unknown,
    dark,
    light,
};

/// Whether the desktop shows the notices of the app. The person may still have them silenced.
pub const NoticeAccess = enum(u8) {
    /// Nobody said it yet. A Mac asks the person with the first notice.
    unknown,
    allowed,
    /// The person said no, or nothing on this computer shows them.
    blocked,
};

/// How hot the computer is. An app that draws a lot does less from `serious` on.
pub const Heat = enum(u8) { usual, fair, serious, critical };

/// The buttons that the person wants in a title bar, and at which side. For an app that draws its
/// own.
pub const TitleButtons = struct {
    left: Side = @splat(.none),
    right: Side = .{ .minimize, .maximize, .close },

    pub const Button = enum(u8) { none, minimize, maximize, close };
    /// From left to right. The ones that are not there are `none`, at the end.
    pub const Side = [3]Button;

    /// As GNOME writes it: "close:minimize,maximize". What is no button of a window is passed by.
    pub fn parse(text: []const u8) TitleButtons {
        const colon = std.mem.findScalar(u8, text, ':') orelse text.len;
        const after = text[@min(colon + 1, text.len)..];
        return .{ .left = side(text[0..colon]), .right = side(after) };
    }

    fn side(text: []const u8) Side {
        var found: Side = @splat(.none);
        var count: usize = 0;
        var names = std.mem.splitScalar(u8, text, ',');
        while (names.next()) |name| {
            const button = std.meta.stringToEnum(Button, name) orelse continue;
            if (button == .none or std.mem.findScalar(Button, &found, button) != null) continue;
            // Three buttons, each one once, have room for all.
            found[count] = button;
            count += 1;
        }
        return found;
    }
};

test "desktop: the buttons of a title bar, as they are written" {
    const none: TitleButtons.Side = @splat(.none);
    for ([_]struct { []const u8, TitleButtons }{
        .{ "appmenu:minimize,maximize,close", .{} },
        .{ ":minimize,maximize,close", .{} },
        .{ "close,minimize:", .{ .left = .{ .close, .minimize, .none }, .right = none } },
        .{ "close", .{ .left = .{ .close, .none, .none }, .right = none } },
        .{ ":close,close,none,spacer", .{ .right = .{ .close, .none, .none } } },
        .{ "", .{ .right = none } },
    }) |case| try std.testing.expectEqual(case[1], TitleButtons.parse(case[0]));
}

/// A dialog of the desktop to choose files.
pub const FilesAsked = struct {
    kind: Kind = .open,
    title: []const u8,
    /// Proposed for a file that is saved.
    name: []const u8 = "",
    /// Where the dialog starts. Empty to leave it to the desktop.
    folder: []const u8 = "",
    /// The person chooses one of them. All the files, without any.
    filters: []const Filter = &.{},

    pub const Kind = enum { open, open_many, save, folder };

    /// Such as "Images" with `*.png` and `*.svg`.
    pub const Filter = struct { name: []const u8, patterns: []const []const u8 };
};

pub const FilesAnswer = enum(u8) {
    chosen,
    /// The person closed the dialog.
    cancelled,
    /// There was no dialog, or what was chosen cannot be told: too much, or not of this computer.
    failed,
};

/// What a Mac does with a file that the app names. Other desktops do nothing.
pub const FileWish = enum {
    /// Among the last ones that were opened: in the Dock, and in the menu of Apple.
    recent,
    /// Seen over the window without opening it. An empty path closes that.
    preview,
    /// The one that the window shows. It can be dragged from its title bar. Empty for none.
    document,
};

/// The paths of an answer, one after another.
pub const Paths = struct {
    /// Each one ends with a zero, which no path can have inside.
    rest: []const u8,

    pub fn next(paths: *Paths) ?[]const u8 {
        const end = std.mem.findScalar(u8, paths.rest, 0) orelse return null;
        defer paths.rest = paths.rest[end + 1 ..];
        return paths.rest[0..end];
    }
};

/// Something that the system gave the app to open.
pub const Link = union(enum) {
    /// The whole path of a file of this computer.
    file: []const u8,
    /// Anything else, as it was written, such as `notes://one`.
    link: []const u8,
};

/// What the system gave to open, one after another.
pub const Links = struct {
    /// Each one ends with a zero. A path has `file_mark` before it.
    rest: []const u8,

    /// No link starts with it.
    pub const file_mark = 1;

    pub fn next(links: *Links) ?Link {
        const end = std.mem.findScalar(u8, links.rest, 0) orelse return null;
        defer links.rest = links.rest[end + 1 ..];
        const one = links.rest[0..end];
        if (one.len == 0 or one[0] != file_mark) return .{ .link = one };
        return .{ .file = one[1..] };
    }
};

/// Something about the passwords that the desktop keeps for the app.
pub const SecretAsked = struct {
    kind: Kind,
    /// Of what it is, such as `https://example.org`. It has one account and one secret.
    place: []const u8,
    account: []const u8 = "",
    secret: []const u8 = "",

    pub const Kind = enum { find, keep, forget };

    /// Whether it can be asked at all. The secret may be any bytes, and the others are texts.
    pub fn is_good(asked: *const SecretAsked) bool {
        if (asked.place.len == 0 or asked.place.len > secret_place_max) return false;
        if (asked.account.len > secret_account_max or asked.secret.len > secret_max) return false;
        for ([_][]const u8{ asked.place, asked.account }) |text| {
            if (!std.unicode.utf8ValidateSlice(text)) return false;
            if (std.mem.findScalar(u8, text, 0) != null) return false;
        }
        return true;
    }
};

pub const secret_place_max = 512;
pub const secret_account_max = 256;
pub const secret_max = 4 << 10;
/// Both of them, and the zero between.
pub const secret_told_max = secret_account_max + 1 + secret_max;

pub const SecretAnswer = enum(u8) {
    /// It was found, it is kept, or it is not there any more.
    done,
    /// Nothing is kept for that place.
    nothing,
    /// The person did not let the app have it.
    refused,
    /// There is nobody to ask, it is too long, or the app waits for another answer.
    failed,
};

/// What was found. It is wiped when the function that hears it returns.
pub const Secret = struct {
    account: []const u8,
    secret: []const u8,

    pub fn parse(told: []const u8) Secret {
        const end = std.mem.findScalar(u8, told, 0) orelse return .{ .account = "", .secret = "" };
        return .{ .account = told[0..end], .secret = told[end + 1 ..] };
    }
};

test "desktop: an account ends where its secret starts, which may be any bytes" {
    const found: Secret = .parse("ana\x00a\x00b");
    try std.testing.expectEqualStrings("ana", found.account);
    try std.testing.expectEqualStrings("a\x00b", found.secret);
    try std.testing.expectEqual(0, Secret.parse("").secret.len);
    for ([_]struct { bool, SecretAsked }{
        .{ false, .{ .kind = .find, .place = "" } },
        .{ false, .{ .kind = .keep, .place = "a", .account = "\xff" } },
        .{ true, .{ .kind = .keep, .place = "a", .secret = "\xff\x00" } },
    }) |case| try std.testing.expectEqual(case[0], case[1].is_good());
}

/// What is dragged from one program to another.
pub const DropKind = enum(u8) { files, text };

/// Something that is dragged may be both: a file, and its name as a text.
pub const DropKinds = packed struct(u8) {
    files: bool = false,
    text: bool = false,
    _: u6 = 0,

    pub fn has(kinds: DropKinds, kind: DropKind) bool {
        return switch (kind) {
            .files => kinds.files,
            .text => kinds.text,
        };
    }
};

/// What an app lets others take. It may go away afterwards.
pub const Dragging = union(DropKind) {
    /// Whole paths, which start with `/`.
    files: []const []const u8,
    text: []const u8,
};

/// Something that the desktop shows for a while, also when the app is not in sight.
pub const Notice = struct {
    title: []const u8,
    body: []const u8 = "",
    /// What its buttons say: up to 8 of them.
    buttons: []const []const u8 = &.{},
    urgency: Urgency = .normal,
    /// What to ask of the desktop. The person may have turned sounds off.
    sound: Sound = .automatic,

    pub const Sound = enum(u8) {
        /// Leave it to the desktop, as for a notice without this option.
        automatic,
        /// Ask for one short sound of the system.
        system,
        /// Ask the desktop to stay quiet.
        silent,
    };

    pub const Urgency = enum(u8) { low, normal, critical };
    pub const buttons_max = 8;
};

/// What became of a notice.
pub const NoticeNews = packed struct(u64) {
    /// The number that showing it returned. It has no type of its own, because apps keep it in a
    /// `u32`.
    ticket: u32,
    what: enum(u8) {
        /// The person pressed the notice itself.
        opened,
        /// Or one of its buttons.
        pressed,
        /// It is not there any more. Nothing else is heard of it.
        closed,
    },
    button: u8 = 0,
    unused: u16 = 0,
};

test "desktop: the paths of an answer" {
    var paths: Paths = .{ .rest = "/a b\x00/c\x00" };
    try std.testing.expectEqualStrings("/a b", paths.next().?);
    try std.testing.expectEqualStrings("/c", paths.next().?);
    try std.testing.expectEqual(null, paths.next());
}
