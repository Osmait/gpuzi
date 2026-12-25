//! What an app and the desktop say to each other about a window. It is here because the layer that
//! talks to the desktop and the one of the views do not know each other.

const std = @import("std");
const ColorScheme = @import("desktop.zig").ColorScheme;
const DropKind = @import("desktop.zig").DropKind;
const Layer = @import("layer.zig").Layer;

/// Which window of the app, of those that `Options.windows` reserved. It is a type of its own so
/// that nothing else that is counted can take its place (ADR 0096).
pub const WindowIndex = enum(u8) {
    /// The one that the app opens with. Closing it ends the app.
    main = 0,
    _,

    pub fn of(number: usize) WindowIndex {
        return @fromBackingInt(@intCast(number));
    }

    pub fn index(window: WindowIndex) u8 {
        return @backingInt(window);
    }
};

/// How the desktop shows a window now. It arrives with its size, so a frame is never drawn with one
/// of them old.
pub const WindowState = struct {
    is_maximized: bool = false,
    is_full_screen: bool = false,
    /// The person writes in it. `Ui` knows it by the focus, and a platform leaves it out.
    is_active: bool = false,
    /// What it measures, in units of the app. `Ui` knows it by the frame, and a platform leaves it
    /// out. Of one element alone it is `Context.size_of`.
    size: [2]f32 = .{ 0, 0 },
    /// The desktop draws a title bar around the window, or the window is of a kind without one.
    /// Otherwise the app draws its own, as with `gpuzi.TitleBar`.
    has_title_bar: bool = true,
    /// Its edges are of the app, so pulling them has to be asked for. `Ui` does it.
    has_own_edges: bool = false,
    /// What the buttons of the system take in the corner at the top left, over what the app draws.
    /// A Mac has them there when the app draws its title bar. Nothing of the app goes below them,
    /// and it draws none of its own. Zero where there are none, as on Linux.
    system_buttons: Size = .{ .width = 0, .height = 0 },
    /// Nobody sees any of it: it is minimized, in another workspace, or behind others. Not every
    /// desktop says so. What costs much and is only looked at may stop.
    is_hidden: bool = false,
    /// The screen that most of it is in, for `Context.display`. Null when nobody knows.
    display: ?DisplayIndex = null,
};

/// More screens than these are not told.
pub const displays_max = 16;
/// The number of a screen, below `displays_max`. It is a name and not an enum as `WindowIndex`,
/// because apps write and compare it as a number.
pub const DisplayIndex = u8;

/// A screen of the computer.
pub const Display = struct {
    /// As the desktop calls it, such as "DP-1". It is what `Layer.output` asks for.
    name: ShortName = .{},
    /// Its first corner among the other screens, and what it measures, in units of the app.
    place: [2]i32 = .{ 0, 0 },
    size: Size,
    /// How many pixels a unit has.
    scale: f32 = 1,
    /// How many times it is drawn in 1,000 seconds. Zero when nobody knows.
    rate_millihertz: u32 = 0,

    pub const bytes_max = numbers_size + ShortName.bytes_max;
    const numbers_size = 24;

    /// As it travels in an event, which has no room for a whole one. The name goes last.
    pub fn write(display: *const Display, to: *[bytes_max]u8) []const u8 {
        const numbers = [_]u32{
            @bitCast(display.place[0]), @bitCast(display.place[1]),
            display.size.width,         display.size.height,
            @bitCast(display.scale),    display.rate_millihertz,
        };
        for (numbers, 0..) |number, index| {
            std.mem.writeInt(u32, to[index * 4 ..][0..4], number, .little);
        }
        const name = display.name.slice();
        @memcpy(to[numbers_size..][0..name.len], name);
        return to[0 .. numbers_size + name.len];
    }

    /// Null when nobody could have written it.
    pub fn parse(bytes: []const u8) ?Display {
        if (bytes.len < numbers_size or bytes.len > bytes_max) return null;
        var numbers: [numbers_size / 4]u32 = undefined;
        for (&numbers, 0..) |*number, index| {
            number.* = std.mem.readInt(u32, bytes[index * 4 ..][0..4], .little);
        }
        const scale: f32 = @bitCast(numbers[4]);
        if (!std.math.isFinite(scale) or scale <= 0) return null;
        return .{
            .name = .of(bytes[numbers_size..]),
            .place = .{ @bitCast(numbers[0]), @bitCast(numbers[1]) },
            .size = .{ .width = numbers[2], .height = numbers[3] },
            .scale = scale,
            .rate_millihertz = numbers[5],
        };
    }
};

test "display: it is read as it was written, and what is not one is refused" {
    const display: Display = .{
        .name = .of("DP-1"),
        .place = .{ -1920, 40 },
        .size = .{ .width = 1920, .height = 1080 },
        .scale = 1.5,
        .rate_millihertz = 59_940,
    };
    var room: [Display.bytes_max]u8 = undefined;
    const written = display.write(&room);
    try std.testing.expectEqual(display, Display.parse(written).?);
    try std.testing.expectEqual(null, Display.parse(""));
    try std.testing.expectEqual(null, Display.parse(written[0..23]));
    // A scale that is not a number.
    @memset(room[16..20], 0xff);
    try std.testing.expectEqual(null, Display.parse(written));
}

/// A copy of a name that fits in an event, cut if it is longer.
pub const ShortName = struct {
    bytes: [bytes_max]u8 = @splat(0),
    size: u8 = 0,

    pub const bytes_max = 39;

    pub fn of(text: []const u8) ShortName {
        var name: ShortName = .{};
        var size = @min(text.len, bytes_max);
        // Not in the middle of a letter.
        while (size > 0 and size < text.len and text[size] & 0xc0 == 0x80) size -= 1;
        @memcpy(name.bytes[0..size], text[0..size]);
        name.size = @intCast(size);
        return name;
    }

    pub fn slice(name: *const ShortName) []const u8 {
        return name.bytes[0..name.size];
    }
};

/// A copy of the title of a window, cut if it is longer.
pub const WindowTitle = struct {
    bytes: [bytes_max:0]u8 = @splat(0),
    size: u8 = 0,

    pub const bytes_max = 255;

    pub fn of(text: []const u8) WindowTitle {
        var title: WindowTitle = .{};
        var size = @min(text.len, bytes_max);
        // Not in the middle of a letter, which would be no text for the desktop.
        while (size > 0 and size < text.len and text[size] & 0xc0 == 0x80) size -= 1;
        @memcpy(title.bytes[0..size], text[0..size]);
        title.size = @intCast(size);
        return title;
    }

    pub fn slice(title: *const WindowTitle) [:0]const u8 {
        return title.bytes[0..title.size :0];
    }
};

/// What is seen of the desktop through a window, where the app paints nothing or something with
/// little alpha.
pub const Backdrop = enum {
    /// Nothing. The desktop does not have to paint what is under the window.
    solid,
    /// What is under it.
    clear,
    /// The same, blurred by the desktop. Where it cannot, it is `clear`.
    blurred,
};

/// How the edges of letters are made soft.
pub const Smoothing = enum {
    /// With grays. It is right on every screen.
    gray,
    /// With the red, the green and the blue stripes of each pixel, which are a third of it wide.
    /// Letters are sharper on a screen whose stripes stand in that order, and have colored edges on
    /// any other, such as one that is turned. A Mac has grays anyway, and so has a window that is
    /// not solid.
    stripes,
};

/// Who draws the title bar.
pub const TitleBarBy = enum {
    /// The desktop, where it does. GNOME does not, for example, and there it is of the app.
    desktop,
    /// Always the app, which has something more to put in it.
    app,
};

/// The edge or the corner that is pulled.
pub const WindowEdge = enum {
    top,
    bottom,
    left,
    right,
    top_left,
    top_right,
    bottom_left,
    bottom_right,
};

/// In units of the app, which are pixels only at scale 1.
pub const Size = struct { width: u32, height: u32 };

/// The picture of a window that somebody asked to paint: how large it is, in pixels.
pub const WindowPicture = packed struct(u64) {
    /// Zero for one that could not be painted, and then there are no pixels.
    width: u16 = 0,
    height: u16 = 0,
    /// The numbers of its colors are those of Display P3, and not those of sRGB.
    is_display_p3: bool = false,
    _: u31 = 0,

    pub fn is_painted(picture: WindowPicture) bool {
        return picture.width > 0;
    }
};

/// What an app asks of the desktop for one of its windows. The desktop may not do it: a tiling one
/// does not minimize, for example. What it did is seen in `WindowState`.
pub const WindowCommand = union(enum) {
    /// It is copied, and cut after 255 bytes.
    title: [:0]const u8,
    /// What it measures from now on, in units of the app. A desktop that puts windows side by side
    /// may leave it as it is, and one as large as the screen has it when it goes back.
    size: Size,
    /// In units of the app. Zero for no limit.
    size_min: Size,
    /// Whether it hears the pointer. Without it the clicks go to what is behind, as in something
    /// that only shows.
    takes_input: bool,
    /// Of a window that is part of the desktop on Linux: where it is and what it takes from now on.
    /// Its screen stays the one that it has. Others do nothing.
    layer: Layer,
    /// What the desktop shows for this window in its lists. It is copied. Not every desktop has
    /// one for each window, and a Mac shows it when the window is minimized.
    icon: WindowIcon,
    /// Whether what is behind is seen through it from now on, where its background is clear.
    backdrop: Backdrop,
    /// To this screen, as `Context.display` counts them: in the middle of it. On Linux the desktop
    /// places the windows, and it only says in which one it takes the whole screen.
    display: DisplayIndex,
    minimize,
    maximize: bool,
    full_screen: bool,
    /// As when the user closes it: closing the first one ends the app.
    close,
    /// The window follows the pointer until the button that is held is let go.
    move,
    /// The same, for an edge.
    pull: WindowEdge,
    /// The menu of the desktop for a window, at a point of it.
    show_menu: [2]i32,
    /// Shows that something here waits for the person, who is in another window. How, the desktop
    /// says: a color in its bar, an icon that jumps, or nothing.
    ask_attention,
    /// The sound of the desktop for something that cannot be done. It may also be a flash, or
    /// nothing.
    ring_bell,
    /// While it is so and the window is seen, the screen does not go dark because nobody touches
    /// anything: a video, or a page to read from far away. It ends with the window.
    stay_awake: bool,
    /// Whether what is dragged over the window may be let go where it is now, and as what.
    take_drop: ?DropKind,
    /// The rest are of a Mac, and other desktops do nothing. Whether something here is not saved,
    /// which the button that closes shows.
    edited: bool,
    /// Dark or light for what the system draws, such as the title bar. `unknown` is as the person
    /// has all of them.
    system_scheme: ColorScheme,
    /// The first pixel of the three buttons, in a window whose title bar is of the app.
    system_buttons: [2]i32,
    /// Emoji and symbols to choose from, which are written where the caret is.
    show_symbols,
    /// Of an app whose windows may be tabs, as `App.Options.mac` says.
    tab: TabCommand,
    /// All the windows of the app, until the person comes back to it.
    hide,
};

/// What stands for a window where all of them are listed, as the picture of who is in a chat.
pub const WindowIcon = union(enum) {
    /// The one of the app, as its `.desktop` file says.
    app,
    /// One of the theme of the person, such as "folder". Only on Linux.
    name: [:0]const u8,
    pixels: Pixels,

    /// As many wide as tall.
    pub const Pixels = struct {
        /// From 1 to 512. Desktops like 64 or more.
        side: u32,
        /// Red, green, blue and alpha of each pixel, by rows. The colors are not multiplied by the
        /// alpha.
        bytes: []const u8,
    };

    pub const side_max = 512;

    /// A wrong one is not shown.
    pub fn is_right(icon: WindowIcon) bool {
        return switch (icon) {
            .app => true,
            .name => |name| name.len > 0,
            .pixels => |pixels| pixels.side > 0 and pixels.side <= side_max and
                pixels.bytes.len == @as(usize, pixels.side) * pixels.side * 4,
        };
    }
};

pub const TabCommand = enum {
    next,
    previous,
    /// All the windows as tabs of this one.
    merge,
    /// This one as a window of its own.
    separate,
    /// All of them, small.
    show_all,
    /// The bar with the tabs, also when there is only one.
    toggle_bar,
};

/// What only a Mac has.
pub const MacOptions = struct {
    /// Without it the app has no icon in the Dock and no menus, as one that lives in the corner.
    in_dock: bool = true,
    /// The windows may be tabs of one, as the person says in the settings of the system.
    tabs: bool = false,
};

test "window: a title is copied, and cut between two letters" {
    var room = "notes".*;
    const short: WindowTitle = .of(&room);
    room[0] = 'x';
    try std.testing.expectEqualStrings("notes", short.slice());
    try std.testing.expectEqualStrings("", WindowTitle.of("").slice());
    // 128 letters of 2 bytes are one byte too many.
    const letters: [128][2]u8 = @splat("ñ".*);
    const long: WindowTitle = .of(std.mem.asBytes(&letters));
    try std.testing.expectEqualStrings(std.mem.asBytes(letters[0..127]), long.slice());
}
