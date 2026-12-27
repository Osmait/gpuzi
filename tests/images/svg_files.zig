//! Drawings that are cut short, changed, or that ask for too much: each one is refused with its
//! reason or drawn, and none goes outside of the room that it was given.

const std = @import("std");
const scene = @import("scene");
const stdx = @import("stdx");
const samples = @import("svg_samples").all;
const svg = scene.svg;

const side_max = 40;
const changes_per_sample = 3_000;

const Room = struct {
    words: []u32,
    drawing: []u32,
    pixels: []u8,

    /// Reads a file, and draws it at three sizes when it can be read. Beyond the words that it
    /// took, whatever there was is still there.
    fn take(room: *const Room, bytes: []const u8) (svg.Error || error{WroteOutside})!void {
        var words: svg.Words = .{ .all = room.words };
        _ = try svg.read(bytes, &words);
        const mark = 0xa5a5a5a5;
        const size = svg.room_size(side_max);
        room.drawing[size] = mark;
        for ([_][2]u32{ .{ 1, 1 }, .{ 24, 24 }, .{ side_max, 7 } }) |sides| {
            const count = sides[0] * sides[1] * 4;
            room.pixels[count] = 0xa5;
            const drawn = room.pixels[0..count];
            svg.draw(words.all[0..words.used], room.drawing[0..size], drawn, sides[0], sides[1]);
            if (room.pixels[count] != 0xa5) return error.WroteOutside;
            // Colors are multiplied by their alpha, so none is above it, but for the rounding.
            var at: u32 = 0;
            while (at < count) : (at += 4) {
                const color = @max(drawn[at], drawn[at + 1], drawn[at + 2]);
                if (color > @as(u32, drawn[at + 3]) + 4) return error.WroteOutside;
            }
        }
        if (room.drawing[size] != mark) return error.WroteOutside;
    }
};

const Counts = struct { read: u32 = 0, refused: u32 = 0 };

pub fn every_file(arena: std.mem.Allocator) !Counts {
    const room: Room = .{
        .words = try arena.alloc(u32, 1 << 16),
        .drawing = try arena.alloc(u32, svg.room_size(side_max) + 1),
        .pixels = try arena.alloc(u8, side_max * side_max * 4 + 1),
    };
    try refusals(&room);
    try too_much(arena, &room);
    try large_ones(arena);
    try many_stops(arena, &room);
    var counts: Counts = .{};
    for (samples, 0..) |sample, seed| {
        try room.take(sample.bytes);
        // Cut anywhere before its last tag ends, it is damaged.
        for (0..sample.bytes.len) |length| {
            room.take(sample.bytes[0..length]) catch |failure| switch (failure) {
                error.Damaged, error.NotSvg => {
                    counts.refused += 1;
                    continue;
                },
                else => return failure,
            };
            return error.ReadHalfOfAFile;
        }
        // Without enough room for its shapes, it says so.
        var words: svg.Words = .{ .all = room.words };
        _ = try svg.read(sample.bytes, &words);
        for (0..words.used) |length| {
            var less: svg.Words = .{ .all = room.words[0..length] };
            const result = svg.read(sample.bytes, &less);
            if (result != error.NoRoom) return error.ReadWithoutRoom;
        }
        try changes(arena, &room, sample.bytes, seed, &counts);
    }
    return counts;
}

/// Bytes changed, taken out, or written over with others that mean something.
fn changes(
    arena: std.mem.Allocator,
    room: *const Room,
    bytes: []const u8,
    seed: u64,
    counts: *Counts,
) !void {
    const pieces = [_][]const u8{
        "1e30", "-1e9",  "0",    "1e-30", "<g>",  "</g>",  "<",    ">",        "\"",  "/>",
        "#",    "url(#", "z",    "M",     "a1 1", "0 01.", "%",    "id=\"a\"", "&a;", "<!--",
        "{",    "}",     "none", "e",     "-",    "=",     "<use", "scale(0)", ";",   "]]>",
    };
    var prng = stdx.Prng.init(seed);
    const copy = try arena.dupe(u8, bytes);
    for (0..changes_per_sample) |_| {
        @memcpy(copy, bytes);
        for (0..prng.between(1, 4)) |_| {
            const at = prng.below(@intCast(copy.len));
            const piece = pieces[prng.below(pieces.len)];
            if (prng.chance(30) or at + piece.len > copy.len) {
                copy[at] = @truncate(prng.next());
            } else {
                @memcpy(copy[at..][0..piece.len], piece);
            }
        }
        if (room.take(copy)) |_| {
            counts.read += 1;
        } else |failure| {
            if (failure == error.WroteOutside) return failure;
            counts.refused += 1;
        }
    }
}

const Refusal = struct { svg.Error, []const u8 };

/// Each reason, with the smallest file that has it.
fn refusals(room: *const Room) !void {
    const cases = [_]Refusal{
        .{ error.NotSvg, "" },
        .{ error.NotSvg, "<html/>" },
        .{ error.Damaged, "<svg width='9' height='9'><g></svg>" },
        // The number of a letter, which would have to be copied to be read.
        .{ error.Unsupported, start ++ "<g fill='&#35;f00'/></svg>" },
        .{ error.Unsupported, start ++ "<g fill='&#x23;f00'/></svg>" },
        // Without a size, there is nothing to say how large it is.
        .{ error.Unsupported, "<svg/>" },
        .{ error.Unsupported, start ++ "<text>a</text></svg>" },
        .{ error.Unsupported, start ++ "<image/></svg>" },
        .{ error.Unsupported, start ++ "<g filter='url(#a)'/></svg>" },
        .{ error.Unsupported, start ++ "<g mask='url(#a)'/></svg>" },
        .{ error.Unsupported, start ++ "<g style='&a;'/></svg>" },
        .{ error.Unsupported, start ++ "<pattern id='a'/><circle r='1' fill='url(#a)'/></svg>" },
        .{ error.Unsupported, start ++ "<style>g g{fill:red}</style><g/></svg>" },
        .{ error.TooLarge, "<svg width='1e9' height='9'/>" },
        .{ error.TooLarge, start ++ "<path d='M0 0h1e9'/></svg>" },
        // Drawings that contain themselves, once and twice at each step.
        .{ error.TooLarge, start ++ "<g id='a'><use href='#a'/></g></svg>" },
        .{ error.TooLarge, start ++ "<g id='a'><use href='#b'/></g>" ++
            "<g id='b'><use href='#a'/></g></svg>" },
        .{ error.TooLarge, start ++ "<path d='M0 0h9' stroke='red' " ++
            "stroke-dasharray='1e-6'/></svg>" },
        .{ error.TooLarge, start ++ faded ++ "</svg>" },
        .{ error.TooLarge, start ++ deep ++ "</svg>" },
        .{ error.TooLarge, start ++ doubled ++ "<use href='#p'/></svg>" },
    };
    for (cases) |case| {
        room.take(case[1]) catch |failure| {
            if (failure == case[0]) continue;
            std.debug.print("images: {t} instead of {t}: {s}\n", .{ failure, case[0], case[1] });
            return error.RefusedForAnotherReason;
        };
        std.debug.print("images: read, and it is {t}: {s}\n", .{ case[0], case[1] });
        return error.ReadWhatIsNotDrawn;
    }
}

const start = "<svg width='9' height='9'>";
/// Some bytes, and how many times.
const Part = struct { []const u8, u32 };
/// Small files that would take seconds, each one for another reason.
const large_files = [_][]const Part{
    // Rules times tags.
    &.{ .{ start ++ "<style>", 1 }, .{ "*{}", 60_000 }, .{ "</style>", 1 }, .{ "<g/>", 900 } },
    // The same class many times, in the tag and in the rule.
    &.{
        .{ start ++ "<style>", 1 }, .{ ".a", 20_000 }, .{ "{}</style><g class='", 1 },
        .{ "b ", 60_000 },          .{ "a'/>", 1 },
    },
    // Two names with the same hash, one far behind the other.
    &.{
        .{ start, 1 },        .{ clash_tags, 1 },         .{ "<!---->", 30_000 },
        .{ clash_uses, 100 }, .{ "<g id='liquid'/>", 1 },
    },
    // Dashes that are few in each line and many in all.
    &.{ .{ start, 1 }, .{
        "<path d='M0 0L9 9' fill='none' stroke='red' stroke-dasharray='.002'/>",
        100,
    } },
    &.{ .{ start, 1 }, .{ "<path d='M0 0h9v9H0z'/>", 500 } },
    &.{ .{ start, 1 }, .{ "<g opacity='.5'><path d='M0 0v9h1'/></g>", 2_000 } },
    // What is inside of something that is used many times, and that shows nothing.
    &.{
        .{ start ++ "<path id='a'>", 1 }, .{ "<b/>", 100_000 },
        .{ "</path>", 1 },                .{ "<use href='#a'/>", 200 },
    },
    &.{
        .{ start ++ "<g id='a'><!--", 1 }, .{ "-", 400_000 },
        .{ "--></g>", 1 },                 .{ "<use href='#a'/>", 200 },
    },
    &.{
        .{ start ++ "<linearGradient id='a'>", 1 },
        .{ "<b/>", 100_000 },
        .{ "</linearGradient>", 1 },
        .{ "<path d='M0 0h1v1' fill='url(#a)'/>", 200 },
    },
    &.{
        .{ start ++ "<clipPath id='a'><title>", 1 }, .{ "<b/>", 100_000 },
        .{ "</title></clipPath>", 1 },               .{ "<g clip-path='url(#a)'/>", 200 },
    },
    // One rule that asks for the same class many times, of a tag that has it many times.
    &.{
        .{ start ++ "<style>", 1 }, .{ ".a", 32_000 }, .{ "{}</style><g class='", 1 },
        .{ "a ", 16_000 },          .{ "'/>", 1 },
    },
    // Rules for all the tags, which are not too many to keep.
    &.{
        .{ start ++ "<style>", 1 }, .{ "*{}", 1_000 },
        .{ "</style>", 1 },         .{ "<g/>", 16_000 },
    },
    // Curves with their points far away, and the corners of a wide line.
    &.{ .{ start, 1 }, .{
        "<path stroke='red' d='M0 0C0 90000 9 -90000 9 0'/>",
        400,
    } },
    &.{
        .{ start ++ "<path stroke='red' stroke-width='9' stroke-linejoin='round' d='M0 0", 1 },
        .{ "L9 9 9 0 0 9 0 0", 4_000 },
        .{ "'/>", 1 },
    },
    // A tag with many attributes that is used many times: by its name, inside of a group, as a
    // gradient, as a stop, and as what cuts a group.
    &.{
        .{ start ++ "<rect id='a' ", 1 }, .{ "b=''", 15_000 },
        .{ "/>", 1 },                     .{ "<use href='#a'/>", 130 },
    },
    &.{
        .{ start ++ "<g id='a'><rect ", 1 }, .{ "b=''", 15_000 },
        .{ "/></g>", 1 },                    .{ "<use href='#a'/>", 130 },
    },
    &.{
        .{ start ++ "<linearGradient id='a' ", 1 }, .{ "b=''", 15_000 },
        .{ "><stop/><stop/></linearGradient>", 1 }, .{ painted, 130 },
    },
    &.{
        .{ start ++ "<linearGradient id='a'><stop/><stop ", 1 }, .{ "b=''", 15_000 },
        .{ "/></linearGradient>", 1 },                           .{ painted, 130 },
    },
    &.{
        .{ start ++ "<clipPath id='a'><rect ", 1 }, .{ "b=''", 15_000 },
        .{ "/></clipPath>", 1 },                    .{ "<g clip-path='url(#a)'/>", 130 },
    },
    // What a rule says is read again for each tag, with few selectors and with too many to keep.
    &.{
        .{ start ++ "<style>g{", 1 }, .{ "fill:red;", 3_333 },
        .{ "}</style>", 1 },          .{ "<g/>", 1_000 },
    },
    &.{
        .{ start ++ "<style>g", 1 }, .{ ",a", 1_100 }, .{ "{", 1 }, .{ "fill:red;", 3_333 },
        .{ "}</style>", 1 },         .{ "<g/>", 500 },
    },
    // Dashes and the name of a paint, which are long and come from the tag around.
    &.{
        .{ start ++ "<g stroke='red' stroke-dasharray='", 1 }, .{ "9", 900_000 },
        .{ "'>", 1 },                                          .{ "<path d='M0 0h1'/>", 500 },
        .{ "</g>", 1 },
    },
    &.{
        .{ start ++ "<g fill='url(#", 1 }, .{ "a", 800_000 },
        .{ ")'>", 1 },                     .{ "<path d='M0 0h1v1'/>", 900 },
        .{ "</g>", 1 },
    },
    // Many edges in a line that is nearly flat, and a few dashes that are as wide as the drawing.
    &.{
        .{ start ++ "<g stroke='red' stroke-linecap='round' stroke-width='.001' ", 1 },
        .{ "stroke-dasharray='.0005'>", 1 },
        .{ "<path d='M0 4h4'/>", 300 },
        .{ "</g>", 1 },
    },
    &.{
        .{ start ++ "<g stroke='red' stroke-width='18' stroke-dasharray='.0018'>", 1 },
        .{ "<path d='M4 0v9'/>", 4 },
        .{ "</g>", 1 },
    },
};
const painted = "<path d='M0 0h1v1' fill='url(#a)'/>";

/// Each one of them is refused, because it is too large and not for another reason.
fn too_much(arena: std.mem.Allocator, room: *const Room) !void {
    for (large_files, 0..) |parts, index| {
        var file: std.Io.Writer.Allocating = .init(arena);
        for (parts) |part| try file.writer.splatBytesAll(part[0], part[1]);
        try file.writer.writeAll("</svg>");
        room.take(file.written()) catch |failure| {
            if (failure == error.TooLarge) continue;
            std.debug.print("images: {t} for the large file {d}\n", .{ failure, index });
            return error.RefusedForAnotherReason;
        };
        std.debug.print("images: the large file {d} was read\n", .{index});
        return error.ReadWhatIsNotDrawn;
    }
}

/// Large drawings such as programs write, which take little time and have to be read.
fn large_ones(arena: std.mem.Allocator) !void {
    const words = try arena.alloc(u32, 1 << 19);
    // A page of a document gives each thing a group and a clip of its own.
    var page: std.Io.Writer.Allocating = .init(arena);
    try page.writer.writeAll("<svg width='99' height='99'>");
    for (0..1_500) |index| try page.writer.print(
        "<clipPath id='c{0d}'><path d='M{1d} {2d}h2v2h-2z'/></clipPath>" ++
            "<g clip-path='url(#c{0d})'><path d='M{1d} {2d}h3v3h-3z'/></g>",
        .{ index, index % 97, index / 97 * 6 },
    );
    // One with colors that are classes.
    var sheet: std.Io.Writer.Allocating = .init(arena);
    try sheet.writer.writeAll("<svg width='99' height='99'><style>");
    for (0..600) |index| try sheet.writer.print(
        ".cls-{d}{{fill:#{x:0>6};stroke:none;opacity:1}}",
        .{ index, index * 1_021 },
    );
    try sheet.writer.writeAll("</style>");
    for (0..5_000) |index| try sheet.writer.print(
        "<path class='cls-{d}' d='M{d} {d}h2v2h-2z'/>",
        .{ index % 600, index % 97, index / 97 },
    );
    // One tag with more attributes than any program writes, and one with many that is used a lot.
    var said: std.Io.Writer.Allocating = .init(arena);
    try said.writer.writeAll("<svg width='99' height='99'><path d='M0 0h9v9z'");
    try said.writer.splatBytesAll(" b=''", 40_000);
    try said.writer.writeAll("/><path id='a' d='M0 0h9v9z'");
    try said.writer.splatBytesAll(" b=''", 60);
    try said.writer.writeAll("/>");
    try said.writer.splatBytesAll("<use href='#a'/>", 2_000);
    // The color around a gradient, which is looked for once, after many tags and for many stops.
    var around: std.Io.Writer.Allocating = .init(arena);
    try around.writer.writeAll(start);
    try around.writer.splatBytesAll("<g></g>", 2_000);
    try around.writer.writeAll("<linearGradient id='a'>");
    try around.writer.splatBytesAll("<stop stop-color='currentColor'/>", 200);
    try around.writer.writeAll("</linearGradient>" ++ painted);
    for ([_]*std.Io.Writer.Allocating{ &page, &sheet, &said, &around }, 0..) |file, index| {
        try file.writer.writeAll("</svg>");
        var kept: svg.Words = .{ .all = words };
        _ = svg.read(file.written(), &kept) catch |failure| {
            std.debug.print("images: {t} for the drawing {d}\n", .{ failure, index });
            return error.RefusedWhatIsQuick;
        };
    }
}

/// A gradient from black to red in as many stops as fit in what an app usually reserves. Each
/// column has the color of its place.
fn many_stops(arena: std.mem.Allocator, room: *const Room) !void {
    const count = 8_000;
    const side = 1_024;
    var file: std.Io.Writer.Allocating = .init(arena);
    try file.writer.writeAll("<svg width='9' height='9'><linearGradient id='a'>");
    for (0..count) |index| {
        const part = @as(f32, @floatFromInt(index)) / (count - 1);
        try file.writer.print(
            "<stop offset='{d}' stop-color='rgb({d},0,0)'/>",
            .{ part, @round(part * 255) },
        );
    }
    try file.writer.writeAll("</linearGradient><path fill='url(#a)' d='M0 0h9v9H0'/></svg>");
    var words: svg.Words = .{ .all = room.words };
    _ = try svg.read(file.written(), &words);
    const drawing = try arena.alloc(u32, svg.room_size(side));
    const pixels = try arena.alloc(u8, side * side * 4);
    svg.draw(words.all[0..words.used], drawing, pixels, side, side);
    for (0..side * side) |index| {
        const pixel = pixels[index * 4 ..][0..4];
        const place = (@as(f32, @floatFromInt(index % side)) + 0.5) / side;
        const red: f32 = @floatFromInt(pixel[0]);
        if (@abs(red - place * 255) > 1.1) return error.ColorOfAnotherStop;
        if (pixel[1] != 0 or pixel[2] != 0 or pixel[3] != 255) return error.ColorOfAnotherStop;
    }
}

/// Two names with the same place, found once by trying. The second one is after everything.
const clash_tags = "<g id='costarring'/>";
const clash_uses = "<use href='#liquid'/>";

/// One group more than there are layers.
const faded = text: {
    var all: []const u8 = "";
    for (0..5) |_| all = "<g opacity='.5'>" ++ all ++ "</g>";
    break :text all;
};

const deep = text: {
    var all: []const u8 = "";
    for (0..64) |_| all = "<g>" ++ all ++ "</g>";
    break :text all;
};

/// A few bytes that would read 32,768 shapes: each group has the one before it twice.
const doubled = text: {
    var all: []const u8 = "<defs><path id='a'/>";
    for ('b'..'p' + 1) |letter| {
        const before = "<use href='#" ++ [1]u8{letter - 1} ++ "'/>";
        all = all ++ "<g id='" ++ [1]u8{letter} ++ "'>" ++ before ++ before ++ "</g>";
    }
    break :text all ++ "</defs>";
};
