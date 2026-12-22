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
    /// What its buttons say.
    buttons: []const []const u8 = &.{},
    urgency: Urgency = .normal,

    pub const Urgency = enum(u8) { low, normal, critical };
    pub const buttons_max = 8;
};

/// What became of a notice.
pub const NoticeNews = packed struct(u64) {
    /// The number that showing it returned.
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
