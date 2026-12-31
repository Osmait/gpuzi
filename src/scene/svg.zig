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

test "svg: dashes without gaps are a whole line, and those of nothing with round ends are dots" {
    const line = "<path d='M-.5 .5h2' stroke='red' stroke-width='1' stroke-linecap='round' ";
    try expect_alpha(255, line ++ "stroke-dasharray='.5 0'/>");
    // One dot is in the middle. So small, a circle has six sides, which cover this.
    try expect_alpha(166, line ++ "stroke-dasharray='0 1'/>");
    try expect_alpha(0, line ++ "stroke-linecap='butt' stroke-dasharray='.1 9'/>");
}

test "svg: a corner that falls between two dashes is not drawn" {
    // A line and a curve that meet in the middle of the picture. The dash ends before, or after.
    const path_of = "<path fill='none' stroke='red' stroke-width='.5' " ++
        "d='M-3 .5H.5C.5 1 .5 3 .5 9' ";
    try expect_alpha(0, path_of ++ "stroke-dasharray='2.5 90'/>");
    var file: [512]u8 = undefined;
    const start = "<svg width='1' height='1'>";
    const text_of = path_of ++ "stroke-dasharray='5 90'/>";
    const pixel = try pixel_of(try std.fmt.bufPrint(&file, "{s}{s}</svg>", .{ start, text_of }));
    // With its tip: half of a line of a half, then the corner, and the rest of the curve.
    try std.testing.expect(pixel[3] > 120);
}

test "svg: a clip as deep as a file may have is read" {
    const allocator = std.testing.allocator;
    const box = "<clipPath id='a'><path d='M0 0h1v1H0z'/></clipPath>";
    const seen = "<path clip-path='url(#a)' d='M0 0h1v1H0z'/></svg>";
    // The first tag and the clip are two of the 64 levels.
    for ([_]struct { u32, bool }{ .{ 61, true }, .{ 62, true }, .{ 64, false } }) |case| {
        var file: std.ArrayList(u8) = .empty;
        defer file.deinit(allocator);
        try file.appendSlice(allocator, "<svg width='1' height='1'>");
        for (0..case[0]) |_| try file.appendSlice(allocator, "<g>");
        try file.appendSlice(allocator, box);
        for (0..case[0]) |_| try file.appendSlice(allocator, "</g>");
        try file.appendSlice(allocator, seen);
        if (case[1]) {
            try std.testing.expectEqual(255, (try pixel_of(file.items))[3]);
        } else try std.testing.expectError(error.TooLarge, pixel_of(file.items));
    }
}

test "svg: a tag that is closed with the name of another one is refused" {
    const box = "<path d='M0 0h1v1H0z'/>";
    const start = "<svg width='1' height='1'>";
    try std.testing.expectEqual(255, (try pixel_of(start ++ "<g>" ++ box ++ "</g></svg>"))[3]);
    for ([_][]const u8{ "</a></svg>", "</svg></g>", "</gg></svg>" }) |end| {
        var room: [128]u8 = undefined;
        const file = try std.fmt.bufPrint(&room, "{s}<g>{s}{s}", .{ start, box, end });
        try std.testing.expectError(error.Damaged, pixel_of(file));
    }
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

test "svg: what a paint falls back to may be the color of the text" {
    const start = "<svg width='1' height='1' color='red'><g ";
    const end = "><path d='M0 0h1v1H0z'/></g></svg>";
    const red = [4]u8{ 255, 0, 0, 255 };
    const lime = [4]u8{ 0, 255, 0, 255 };
    const Case = struct { [4]u8, []const u8 };
    for ([_]Case{
        .{ red, start ++ "fill='url(#a) currentColor'" ++ end },
        .{ lime, start ++ "color='lime' fill='url(#a) currentcolor'" ++ end },
        .{ red, start ++ "fill='none' stroke-width='9' stroke='url(#a) currentColor'" ++ end },
        .{ @splat(0), start ++ "fill='url(#a) none'" ++ end },
        // The gradient is there.
        .{ lime, start ++ "><linearGradient id='a'><stop stop-color='lime'/></linearGradient>" ++
            "</g><g fill='url(#a) currentColor'" ++ end },
    }) |case| try std.testing.expectEqual(case[0], try pixel_of(case[1]));
}

/// The color of each point of a drawing of four by two.
fn pixels_of(bytes: []const u8) ![8][4]u8 {
    var words_room: [512]u32 = undefined;
    var words: Words = .{ .all = &words_room };
    _ = try read(bytes, &words);
    var room: [room_size(4)]u32 = undefined;
    var pixels: [8][4]u8 = undefined;
    draw(words.all[0..words.used], &room, std.mem.asBytes(&pixels), 4, 2);
    return pixels;
}

test "svg: the first tag is moved, turned and hidden as any other one" {
    // Firefox and resvg put each of them there.
    const shape = "'><path d='M0 0h40v20H0z'/></svg>";
    const start = "<svg width='40' height='20' ";
    for ([_]struct { []const u8, *const [8]u8 }{
        .{ start ++ "opacity='1" ++ shape, "########" },
        .{ start ++ "transform='translate(10 0)" ++ shape, ".###.###" },
        // Around its middle, and not around where it starts.
        .{ start ++ "transform='rotate(90)" ++ shape, ".##..##." },
        // In points of the drawing, and not of what it has inside.
        .{ start ++ "viewBox='0 0 400 200' transform='translate(20 0)'>" ++
            "<path d='M0 0h400v200H0z'/></svg>", "..##..##" },
        .{ start ++ "display='none" ++ shape, "........" },
        .{ start ++ "display='none' filter='url(#a)" ++ shape, "........" },
        .{ start ++ "display='none'/>", "........" },
        .{ start ++ "transform='translate(10 0)' style='transform:none" ++ shape, "########" },
    }) |case| {
        for (try pixels_of(case[0]), case[1]) |pixel, wanted| {
            try std.testing.expectEqual(@as(u8, if (wanted == '#') 255 else 0), pixel[3]);
        }
    }
    try std.testing.expectEqual(0, (try pixel_of("<svg width='1' height='1' " ++
        "style='display:none'><path d='M0 0h1v1H0z'/></svg>"))[3]);
}

test {
    _ = draw_zig;
    _ = path;
    _ = read_zig;
    _ = text;
    _ = @import("svg_style.zig");
}

test "svg: a clip takes the rule of the tags around it, and whether they are hidden" {
    const clip = "<clipPath id='a'><path d='M0 0h1v1H0zM0 0h.5v1H0z'/></clipPath>";
    const seen = "<path clip-path='url(#a)' d='M0 0h1v1H0z'/>";
    try expect_alpha(255, clip ++ seen);
    try expect_alpha(128, "<g clip-rule='evenodd'>" ++ clip ++ "</g>" ++ seen);
    // Of what is around the clip, and not of what uses it.
    try expect_alpha(255, clip ++ "<g clip-rule='evenodd'>" ++ seen ++ "</g>");
    try expect_alpha(0, "<g visibility='hidden'>" ++ clip ++ "</g>" ++ seen);
    try expect_alpha(128, "<g clip-rule='evenodd'>" ++ clip ++ "</g>" ++
        "<path clip-path='url(#a)' clip-rule='nonzero' d='M0 0h1v1H0z'/>");
}

test "svg: what is around a clip is looked for once, however many times it is used" {
    const allocator = std.testing.allocator;
    var file: std.ArrayList(u8) = .empty;
    defer file.deinit(allocator);
    // To know it the file is read from its start, and here a long comment comes first.
    try file.appendSlice(allocator, "<svg width='1' height='1'><!--");
    try file.appendNTimes(allocator, ' ', 64 << 10);
    try file.appendSlice(allocator, "--><g/>");
    inline for (.{ "a", "b" }) |name| {
        const clip = "<clipPath id='" ++ name ++ "'><path d='M0 0h1v.001H0z'/></clipPath>";
        try file.appendSlice(allocator, clip);
    }
    for (0..500) |_| {
        inline for (.{ "a", "b" }) |name| {
            const shape = "<path clip-path='url(#" ++ name ++ ")' d='M0 0h1v.001H0z'/>";
            try file.appendSlice(allocator, shape);
        }
    }
    try file.appendSlice(allocator, "</svg>");
    const room = try allocator.alloc(u32, 256 << 10);
    defer allocator.free(room);
    var words: Words = .{ .all = room };
    _ = try read(file.items, &words);
}

test "svg: a file may give another prefix to the names of SVG" {
    const inside = "width='1' height='1'><ns0:path fill='red' d='M0 0h1v1H0z'/></ns0:svg>";
    const red = [4]u8{ 255, 0, 0, 255 };
    const start = "<ns0:svg xmlns:ns0='http://www.w3.org/2000/svg' ";
    try std.testing.expectEqual(red, try pixel_of(start ++ inside));
    // The prefix is of something else, or of nothing.
    for ([_][]const u8{
        "<ns0:svg xmlns:ns0='http://example.com' " ++ inside,
        "<ns0:svg xmlns:ns1='http://www.w3.org/2000/svg' " ++ inside,
        "<ns0:svg " ++ inside,
    }) |file| try std.testing.expectError(error.NotSvg, pixel_of(file));
}

test "svg: what moves or changes a shape and is not drawn is refused, and the rest is passed over" {
    const start = "<svg width='1' height='1'>";
    const shape = "<path fill='red' d='M0 0h1v1H0z' ";
    const turned = shape ++ "transform='rotate(180 .5 .5)' ";
    const red = [4]u8{ 255, 0, 0, 255 };
    for ([_][]const u8{
        // Nothing turns, or it does around where it always does.
        shape ++ "transform-origin='.5 .5'/>",
        turned ++ "transform-origin='0 0'/>",
        turned ++ "transform-origin='top left'/>",
        turned ++ "style='transform-origin:0px 0% 0'/>",
        turned ++ "transform-origin='9 9' style='transform-origin:unset'/>",
        turned ++ "transform-origin='wrong 9'/>",
        turned ++ "transform-origin=''/>",
        "<g transform-origin='9 9'>" ++ turned ++ "/></g>",
        // A path has no width, nor a group.
        shape ++ "style='width:9px;r:9px;x:9px'/>",
        "<g style='width:9px;d:none'>" ++ shape ++ "/></g>",
        "<style>*{width:9px}</style>" ++ shape ++ "/>",
        "<rect width='1' height='1' fill='red' style='r:9px;d:none'/>",
        // It is not seen.
        shape ++ "/><circle visibility='hidden' style='r:9px'/>",
        shape ++ "/><circle fill='none' style='r:9px'/>",
    }) |inside| {
        errdefer std.debug.print("{s}\n", .{inside});
        var room: [512]u8 = undefined;
        const file = try std.fmt.bufPrint(&room, "{s}{s}</svg>", .{ start, inside });
        try std.testing.expectEqual(red, try pixel_of(file));
    }
    for ([_][]const u8{
        turned ++ "transform-origin='.5 .5'/>",
        turned ++ "style='transform-origin:center'/>",
        "<g transform='scale(1)' transform-origin='1 0'>" ++ shape ++ "/></g>",
        "<style>path{transform-origin:9px 0}</style>" ++ turned ++ "/>",
        "<circle fill='red' style='r:9px'/>",
        "<ellipse fill='red' style='cx:9px'/>",
        "<style>rect{width:1px;height:1px}</style><rect fill='red'/>",
        "<rect width='1' height='1' fill='red' style='rx:inherit'/>",
        shape ++ "style='d:none'/>",
        "<clipPath id='a'><circle style='r:9px'/></clipPath>" ++ shape ++ "clip-path='url(#a)'/>",
    }) |inside| {
        errdefer std.debug.print("{s}\n", .{inside});
        var room: [512]u8 = undefined;
        const file = try std.fmt.bufPrint(&room, "{s}{s}</svg>", .{ start, inside });
        try std.testing.expectError(error.Unsupported, pixel_of(file));
    }
    // The first tag turns around its middle when it does not say around what.
    const root = "<svg width='1' height='1' transform='scale(1)' transform-origin='0 0'>";
    try std.testing.expectError(error.Unsupported, pixel_of(root ++ shape ++ "/></svg>"));
}

test "svg: a value of a name that nobody says is the one after its comma, or none" {
    const start = "<svg width='1' height='1' color='lime' fill='blue'>";
    const shape = "<path d='M0 0h1v1H0z' ";
    const red = [4]u8{ 255, 0, 0, 255 };
    const lime = [4]u8{ 0, 255, 0, 255 };
    const blue = [4]u8{ 0, 0, 255, 255 };
    for ([_]struct { []const u8, [4]u8 }{
        .{ shape ++ "fill='var(--c, red)'/>", red },
        .{ shape ++ "style='fill:VAR( --c , currentColor )'/>", lime },
        .{ shape ++ "fill='var(--a, var(--b-2, rgb(255, 0, 0)))'/>", red },
        .{ shape ++ "fill='var(--c, red'/>", red },
        // As if the tag did not say it, or as if it said something wrong.
        .{ shape ++ "fill='var(--c)'/>", blue },
        .{ shape ++ "fill='var(--c, wrong)'/>", blue },
        .{ shape ++ "style='fill:red;fill:var(--c)'/>", blue },
        .{ shape ++ "style='fill:red;fill:var(c, lime)'/>", red },
        // So do the browsers with all that is not a color.
        .{ shape ++ "fill='red' opacity='var(--o, 0)'/>", .{ 0, 0, 0, 0 } },
        .{ shape ++ "fill='red' visibility='var(--v, visible)'/>", red },
        .{ shape ++ "fill='red' filter='var(--f)'/>", red },
        // It has names, and does not ask for them.
        .{ "<style>:root{--c:lime}</style>" ++ shape ++ "fill='red'/>", red },
    }) |case| {
        errdefer std.debug.print("{s}\n", .{case[0]});
        var room: [512]u8 = undefined;
        const file = try std.fmt.bufPrint(&room, "{s}{s}</svg>", .{ start, case[0] });
        try std.testing.expectEqual(case[1], try pixel_of(file));
    }
    for ([_][]const u8{
        "<style>:root{--c:red}</style>" ++ shape ++ "fill='var(--c, lime)'/>",
        "<g style='--c : red'>" ++ shape ++ "fill='var(--c)'/></g>",
        shape ++ "fill='rgb(var(--r, 255), 0, 0)'/>",
        shape ++ "fill='red' stroke='red' stroke-dasharray='var(--a, 1) var(--b, 2)'/>",
        "<linearGradient id='a'><stop stop-color='rgb(var(--c), 0, 0)'/></linearGradient>" ++
            shape ++ "fill='url(#a)'/>",
    }) |inside| {
        errdefer std.debug.print("{s}\n", .{inside});
        var room: [512]u8 = undefined;
        const file = try std.fmt.bufPrint(&room, "{s}{s}</svg>", .{ start, inside });
        try std.testing.expectError(error.Unsupported, pixel_of(file));
    }
}

test "svg: how lines are joined changes nothing in a box whose corners are all of it" {
    // It has no corner, so nothing is joined.
    var prng: stdx.Prng = .init(1);
    const part = struct {
        fn of(random: *stdx.Prng, first: u32, last: u32) f32 {
            return @as(f32, @floatFromInt(random.between(first, last))) / 100;
        }
    }.of;
    for (0..300) |_| {
        var numbers: [7]f32 = undefined;
        for (numbers[0..2]) |*corner| corner.* = part(&prng, 1_000, 3_000);
        for (numbers[2..4]) |*side| side.* = part(&prng, 2_000, 6_000);
        for (numbers[4..]) |*of_line| of_line.* = part(&prng, 100, 1_400);
        var pixels: [2][100 * 100 * 4]u8 = undefined;
        for ([_][]const u8{ "round", "bevel" }, &pixels) |join, *each| {
            var file: [512]u8 = undefined;
            const bytes = try std.fmt.bufPrint(&file, "<svg width='100' height='100'>" ++
                "<rect x='{d:.2}' y='{d:.2}' width='{d:.2}' height='{d:.2}' rx='99' fill='none' " ++
                "stroke='red' stroke-width='{d:.1}' stroke-dasharray='{d:.1} {d:.1}' " ++
                "stroke-linejoin='{s}'/></svg>", .{
                numbers[0], numbers[1], numbers[2], numbers[3],
                numbers[4], numbers[5], numbers[6], join,
            });
            var all: [4_096]u32 = undefined;
            var words: Words = .{ .all = &all };
            _ = try read(bytes, &words);
            var room: [room_size(100)]u32 = undefined;
            draw(words.all[0..words.used], &room, each, 100, 100);
        }
        errdefer std.debug.print("{any}\n", .{numbers});
        for (pixels[0], pixels[1]) |one, other| {
            try std.testing.expect(@max(one, other) - @min(one, other) <= 64);
        }
    }
}

test "svg: a style as a browser writes it" {
    // What `outerHTML` and `XMLSerializer` give for `style.fill = "url(#g)"`, and what the text of
    // a sheet gives, where only `>` changes.
    const start = "<svg width='10' height='10'><linearGradient id='g'><stop stop-color='lime'/>" ++
        "</linearGradient><clipPath id='c'><path d='M0 0h10v10h-10z'/></clipPath>";
    const rect = "<rect width='10' height='10' ";
    for ([_][]const u8{
        start ++ rect ++ "style=\"fill: url(#g);\"/></svg>",
        start ++ rect ++ "fill=\"url(&quot;#g&quot;)\"/></svg>",
        start ++ rect ++ "style=\"fill: url(&quot;#g&quot;);\"/></svg>",
        start ++ rect ++ "style=\"fill: url( &quot;#g&quot; ); stroke: none;\"/></svg>",
        start ++ rect ++ "style=\"fill: url(&apos;#g&apos;)\"/></svg>",
        start ++ rect ++ "fill=\"url(&apos;#g&apos;)\"/></svg>",
        start ++ rect ++ "style=\"font-family:&quot;A&quot;;fill:lime\"/></svg>",
        start ++ rect ++ "style=\"fill:&quot;A&quot;;/*&quot;;*/fill:lime\"/></svg>",
        start ++ rect ++ "style=\"stroke:none;&#10;fill:lime\"/></svg>",
        start ++ "<style>rect{fill:url(&quot;#g&quot;)}</style>" ++ rect ++ "/></svg>",
        start ++ rect ++ "fill='lime' style=\"clip-path: url(&quot;#c&quot;);\"/></svg>",
    }) |file| {
        errdefer std.debug.print("{s}\n", .{file[start.len..]});
        try std.testing.expectEqual([4]u8{ 0, 255, 0, 255 }, try pixel_of(file));
    }
    // Cut short in the middle of a quote, what is there says nothing.
    const cut = start ++ "<style>rect{fill:url(&quot;#g&quot</style>" ++ rect ++ "/></svg>";
    try std.testing.expectEqual([4]u8{ 0, 0, 0, 255 }, try pixel_of(cut));
    // One that asks for what is around is refused, however that is written.
    for ([_][]const u8{
        start ++ "<style>svg&gt;rect{fill:lime}</style>" ++ rect ++ "/></svg>",
        start ++ "<style>svg>rect{fill:lime}</style>" ++ rect ++ "/></svg>",
    }) |file| {
        errdefer std.debug.print("{s}\n", .{file[start.len..]});
        try std.testing.expectError(error.Unsupported, pixel_of(file));
    }
}
