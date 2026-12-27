//! Reading and drawing an SVG with many of each thing that one may have. A file comes from
//! anywhere, and a small one may not stop the app.

const std = @import("std");
const growth = @import("growth.zig");
const svg = @import("scene").svg;
const Report = growth.Report;

pub const name = "growth.drawings";

const Shape = struct {
    name: []const u8,
    before: []const u8 = "",
    piece: []const u8,
    after: []const u8 = "",
    small: u32 = 100,
};

const box = "<path d='M1 1h9v9H1z'/>";

const shapes = [_]Shape{
    .{
        .name = "shapes",
        .piece = "<rect x='2' y='3' width='9' height='9' rx='2'/>",
    },
    .{
        .name = "points of a line",
        .before = "<path d='M0 0",
        .piece = "L9 9 3 60",
        .after = "'/>",
    },
    .{
        .name = "points of a wide line",
        .before = "<path fill='none' stroke='red' stroke-width='3' d='M0 0",
        .piece = "L9 9 3 60",
        .after = "'/>",
    },
    .{
        .name = "curves",
        .before = "<path d='M0 0",
        .piece = "C9 9 60 9 9 60",
        .after = "'/>",
    },
    .{
        .name = "arcs",
        .before = "<path d='M0 0",
        .piece = "a9 5 30 1 0 9 9",
        .after = "'/>",
    },
    .{
        .name = "dashes",
        .before = "<path fill='none' stroke='red' stroke-dasharray='",
        .piece = "1 .5 ",
        .after = "' d='M0 0L64 64'/>",
        // 32 numbers are the most that it takes.
        .small = 2,
    },
    .{
        .name = "turns of a dashed line",
        .before = "<path fill='none' stroke='red' stroke-dasharray='2 1' d='M0 0",
        .piece = "L64 0 0 1",
        .after = "'/>",
        .small = 10,
    },
    .{
        .name = "things after a gradient",
        .before = gradient,
        .piece = "<path fill='url(#a)' " ++
            "d='M1 1h9v9H1z'/>",
    },
    .{
        .name = "stops",
        .before = "<linearGradient id='a'>",
        .piece = "<stop offset='.5' " ++
            "stop-color='currentColor'/>",
        .after = "</linearGradient><path fill='url(#a)' " ++
            "d='M1 1h9v9H1z'/>",
        .small = 30,
    },
    .{
        .name = "gradients",
        .piece = gradient,
        .after = "<path fill='url(#a)' d='M1 1h9v9z'/>",
    },
    .{
        .name = "uses",
        .before = "<defs><path id='b' d='M1 1h9v9H1z'/></defs>",
        .piece = "<use " ++
            "href='#b' x='3'/>",
    },
    .{
        .name = "tags",
        .piece = "<g/>",
    },
    .{
        .name = "attributes",
        .before = "<path ",
        .piece = "a='b' ",
        .after = "d='M1 1h9v9z'/>",
    },
    .{
        .name = "moves",
        .before = "<g transform='",
        .piece = "translate(1 0) ",
        .after = "'>" ++
            box ++ "</g>",
    },
    .{
        .name = "rules",
        .before = "<style>",
        .piece = ".a{fill:red}",
        .after = "</style>" ++ box,
    },
    .{
        .name = "names of a rule",
        .before = "<style>",
        .piece = "a,.b,",
        .after = "path{fill:red}" ++
            "</style>" ++ box,
    },
    .{
        .name = "properties",
        .before = "<style>path{",
        .piece = "fill:red;",
        .after = "}</style>" ++
            box,
    },
    .{
        .name = "properties of a tag",
        .before = "<path style='",
        .piece = "fill:red;",
        .after = "' " ++
            "d='M1 1h9v9z'/>",
    },
    .{
        .name = "classes",
        .before = "<style>.b{fill:red}</style><path class='",
        .piece = "a ", //
        .after = "b' d='M1 1h9v9z'/>",
    },
    .{
        .name = "clips",
        .before = "<clipPath id='a'>",
        .piece = "<path d='M1 1h9v9z'/>",
        .after = "" ++
            "</clipPath><path clip-path='url(#a)' d='M1 1h9v9z'/>",
    },
    .{
        .name = "notes",
        .piece = "<!-- - -->",
        .after = box,
    },
    .{
        .name = "words",
        .before = "<title>",
        .piece = "some words ",
        .after = "</title>" ++ box,
    },
    .{ .name = "blanks", .before = "<path d='M1 1", .piece = "    ", .after = "h9v9z'/>" },
};

const gradient = "<linearGradient id='a'><stop/><stop offset='1' stop-color='red'/>" ++
    "</linearGradient>";
const side = 64;

pub fn check(gpa: std.mem.Allocator, report: *Report) !void {
    const words_room = try gpa.alloc(u32, 1 << 20);
    defer gpa.free(words_room);
    const room = try gpa.alloc(u32, svg.room_size(side));
    defer gpa.free(room);
    const pixels = try gpa.alloc(u8, side * side * 4);
    defer gpa.free(pixels);
    for (shapes) |shape| {
        if (!report.wants(shape.name)) continue;
        var costs: [2]u64 = undefined;
        for (&costs, [_]u32{ shape.small, shape.small * growth.times }) |*cost, count| {
            const file = try write(gpa, shape, count);
            defer gpa.free(file);
            const before = report.read();
            var words: svg.Words = .{ .all = words_room };
            if (svg.read(file, &words)) |_| {
                svg.draw(words.all[0..words.used], room, pixels, side, side);
            } else |failure| {
                std.debug.print("growth: {d} {s}: {t}\n", .{ count, shape.name, failure });
                return error.DrawingRefused;
            }
            cost.* = report.read() - before;
        }
        report.compare("a drawing with many {s}", .{shape.name}, .as_content, costs, 0);
    }
}

fn write(gpa: std.mem.Allocator, shape: Shape, count: u32) ![]u8 {
    var file: std.ArrayList(u8) = .empty;
    errdefer file.deinit(gpa);
    try file.appendSlice(gpa, "<svg xmlns='http://www.w3.org/2000/svg' width='64' height='64'>");
    try file.appendSlice(gpa, shape.before);
    for (0..count) |_| try file.appendSlice(gpa, shape.piece);
    try file.appendSlice(gpa, shape.after);
    try file.appendSlice(gpa, "</svg>");
    return file.toOwnedSlice(gpa);
}
