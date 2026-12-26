//! Reads SVG files, and draws them at any size. A file is read once, into words that say its
//! shapes, and drawing them again at another size cannot fail. Nothing asks for memory: the caller
//! gives the place for the words, and the room where a drawing is made.
//!
//! It draws what icons and simple drawings use: every shape, lines with their joins and dashes,
//! gradients, groups with opacity, `use`, clips, and style sheets that name tags, classes and
//! identifiers. A file that asks for something else, such as text, filters, masks or patterns, is
//! refused, so that nobody sees half of a drawing (ADR 0049).

const std = @import("std");
const stdx = @import("stdx");
const draw_zig = @import("svg_draw.zig");
const path = @import("svg_path.zig");
const read_zig = @import("svg_read.zig");
const text = @import("svg_text.zig");
const assert = stdx.assert;

pub const Error = read_zig.Error;
pub const Size = read_zig.Size;
pub const Words = path.Words;

/// Writes the shapes of a file into `words`, which have to be empty. Returns the size that the file
/// says, in points.
pub fn read(bytes: []const u8, words: *Words) Error!Size {
    assert(words.used == 0);
    return read_zig.read(bytes, words);
}

/// How many words `draw` needs besides the pixels.
pub const room_size = draw_zig.room_size;

/// `words` are the ones that `read` wrote. The drawing fills the whole picture, in red, green, blue
/// and alpha, with its colors multiplied by their alpha.
pub const draw = draw_zig.draw;

/// Whether a file may be an SVG: they are text, and start with a tag.
pub fn is_likely(bytes: []const u8) bool {
    const mark = "\xef\xbb\xbf";
    const start = if (std.mem.startsWith(u8, bytes, mark)) bytes[mark.len..] else bytes;
    for (start) |byte| if (!text.is_space(byte)) return byte == '<';
    return false;
}

fn pixel_of(bytes: []const u8) ![4]u8 {
    var words_room: [512]u32 = undefined;
    var words: Words = .{ .all = &words_room };
    _ = try read(bytes, &words);
    var room: [room_size(1)]u32 = undefined;
    var pixel: [4]u8 = undefined;
    draw(words.all[0..words.used], &room, &pixel, 1, 1);
    return pixel;
}

fn expect_alpha(wanted: u8, inside: []const u8) !void {
    var file: [512]u8 = undefined;
    const start = "<svg width='1' height='1'>";
    const pixel = try pixel_of(try std.fmt.bufPrint(&file, "{s}{s}</svg>", .{ start, inside }));
    try std.testing.expectApproxEqAbs(@as(f32, @floatFromInt(wanted)), pixel[3], 1);
}

test "svg: a pixel is covered as much as it should, also with several edges in it" {
    try expect_alpha(255, "<path d='M0 0h1v1H0z'/>");
    try expect_alpha(51, "<path d='M0 0h.2v1H0z'/>");
    try expect_alpha(128, "<path d='M0 0h1L0 1z'/>");
    try expect_alpha(64, "<rect x='-3' y='.75' width='9' height='9'/>");
    // A frame of a quarter of a pixel around half of one, both in the same direction.
    const frame = "d='M0 0h1v1H0zM.25 .25h.5v.5h-.5z'/>";
    try expect_alpha(191, "<path fill-rule='evenodd' " ++ frame);
    try expect_alpha(255, "<path " ++ frame);
    // The inside of the two boxes that share a side has no line between them.
    try expect_alpha(255, "<path d='M0 0h.6v1H0zM.6 0H1v1H.6z'/>");
    try expect_alpha(128, "<path d='M0 .5h1' stroke='red' stroke-width='.5'/>");
    // A layer has its opacity once, over two boxes of half a pixel that cover three quarters.
    try expect_alpha(96, "<g opacity='.5'><path d='M0 0h.5v1H0z'/><path d='M0 0h.5v1H0z'/></g>");
}

test "svg: the color of a stop is the one around its gradient, not around what uses it" {
    const shape = "<g color='blue'><path fill='url(#a)' d='M0 0h1v1H0z'/></g></svg>";
    const stop = "<stop stop-color='currentColor'/></linearGradient></g></defs>";
    const root = "<svg width='1' height='1' color='red'><defs>";
    const red = [4]u8{ 255, 0, 0, 255 };
    const lime = [4]u8{ 0, 255, 0, 255 };
    const Case = struct { wanted: [4]u8, bytes: []const u8 };
    for ([_]Case{
        .{ .wanted = red, .bytes = root ++ "<g/><g><linearGradient id='a'>" ++ stop ++ shape },
        .{
            .wanted = lime,
            .bytes = root ++ "<g color='lime'><linearGradient id='a'>" ++ stop ++ shape,
        },
        .{
            .wanted = lime,
            .bytes = root ++ "<g color='red'></g><g>" ++
                "<linearGradient id='a' color='lime'>" ++ stop ++ shape,
        },
        // With the prefix that the file chose for what it points at.
        .{
            .wanted = lime,
            .bytes = root ++ "<linearGradient id='a' x:href='#b'/><g color='lime'>" ++
                "<linearGradient id='b'>" ++ stop ++ shape,
        },
    }) |case| try std.testing.expectEqual(case.wanted, try pixel_of(case.bytes));
}

test "svg: what is hidden cuts nothing, and what is seen inside of it does" {
    const start = "<clipPath id='a'>";
    const end = "</clipPath><path clip-path='url(#a)' d='M0 0h1v1H0z'/>";
    const box = "<path d='M0 0h1v1H0z'/>";
    try expect_alpha(255, start ++ box ++ end);
    try expect_alpha(0, start ++ "<path visibility='hidden' d='M0 0h1v1H0z'/>" ++ end);
    try expect_alpha(128, start ++ "<path visibility='hidden' d='M0 0h1v1H0z'/>" ++
        "<path d='M0 0h.5v1H0z'/>" ++ end);
    try expect_alpha(255, "<clipPath id='a' visibility='hidden'>" ++
        "<path visibility='visible' d='M0 0h1v1H0z'/>" ++ end);
}

test "svg: the color around a gradient is looked for once, however many stops ask for it" {
    const allocator = std.testing.allocator;
    var file: std.ArrayList(u8) = .empty;
    defer file.deinit(allocator);
    const Piece = struct { []const u8, u32 };
    for ([_]Piece{
        .{ "<svg width='1' height='1' color='red'><defs>", 1 },
        .{ "<g></g>", 2_000 },
        .{ "<linearGradient id='a'>", 1 },
        .{ "<stop stop-color='currentColor'/>", 200 },
        .{ "</linearGradient></defs><path fill='url(#a)' d='M0 0h1v1H0z'/></svg>", 1 },
    }) |piece| {
        for (0..piece[1]) |_| try file.appendSlice(allocator, piece[0]);
    }
    try std.testing.expectEqual([4]u8{ 255, 0, 0, 255 }, try pixel_of(file.items));
}

test {
    _ = draw_zig;
    _ = path;
    _ = read_zig;
    _ = text;
    _ = @import("svg_style.zig");
}
