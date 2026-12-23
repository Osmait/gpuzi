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
    const start = "<svg width='9' height='9'>";
    const cases = [_]Refusal{
        .{ error.NotSvg, "" },
        .{ error.NotSvg, "<html/>" },
        .{ error.Damaged, "<svg width='9' height='9'><g></svg>" },
        .{ error.Damaged, "<svg width='9' height='9' viewBox='0 0 9'/>" },
        .{ error.Damaged, start ++ "<g transform='turn(9)'/></svg>" },
        // Without a size, there is nothing to say how large it is.
        .{ error.Unsupported, "<svg/>" },
        .{ error.Unsupported, start ++ "<text>a</text></svg>" },
        .{ error.Unsupported, start ++ "<image/></svg>" },
        .{ error.Unsupported, start ++ "<g filter='url(#a)'/></svg>" },
        .{ error.Unsupported, start ++ "<g mask='url(#a)'/></svg>" },
        .{ error.Unsupported, start ++ "<g style='&a;'/></svg>" },
        .{ error.Unsupported, start ++ "<pattern id='a'/><circle r='1' fill='url(#a)'/></svg>" },
        .{ error.Unsupported, start ++ "<style>g g {}</style><g/></svg>" },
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

/// Small files that would take seconds, each one for another reason.
fn too_much(arena: std.mem.Allocator, room: *const Room) !void {
    const start = "<svg width='9' height='9'>";
    const Part = struct { []const u8, u32 };
    const files = [_][]const Part{
        // Rules times tags.
        &.{ .{ start ++ "<style>", 1 }, .{ "*{}", 60_000 }, .{ "</style>", 1 }, .{ "<g/>", 900 } },
        // The same class many times, in the tag and in the rule.
        &.{
            .{ start ++ "<style>", 1 }, .{ ".a", 20_000 }, .{ "{}</style><g class='", 1 },
            .{ "b ", 60_000 },          .{ "a'/>", 1 },
        },
        // Names that share a place in the table, each one behind the one before.
        &.{
            .{ start, 1 },        .{ clash_tags, 1 },      .{ "<!---->", 30_000 },
            .{ clash_uses, 100 }, .{ "<g id='b72'/>", 1 },
        },
        // Dashes that are few in each line and many in all.
        &.{ .{ start, 1 }, .{
            "<path d='M0 0L9 9' stroke='red' stroke-dasharray='.002'/>",
            100,
        } },
        &.{ .{ start, 1 }, .{ "<path d='M0 0h9v9H0z'/>", 500 } },
        &.{ .{ start, 1 }, .{ "<g opacity='.5'/>", 2_000 } },
    };
    for (files, 0..) |parts, index| {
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

/// Two names with the same place, found once by trying. The second one is after everything.
const clash_tags = "<g id='a'/>";
const clash_uses = "<use href='#b72'/>";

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
