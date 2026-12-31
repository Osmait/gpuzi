//! Works out the shapes of an image in several threads, before it is painted. Each shape depends on
//! nothing but itself, so it comes out the same whoever does it. Then the image is painted as
//! without them, by one thread and in its order, and finds there what it would work out.
//!
//! Nobody is woken for little: `Drawings.Limits.ahead_words` says from how much on it is worth it.

const std = @import("std");
const gpu = @import("gpu");
const scene = @import("scene");
const stdx = @import("stdx");
const Drawings = @import("drawings.zig").Drawings;
const KeptShapes = @import("kept_shapes.zig").KeptShapes;
const key_of = @import("drawings.zig").key_of;
const Piece = Drawings.Piece;
const strips = scene.strips;
const assert = stdx.assert;

pub const helpers_most = 15;

/// In an image. What comes after them is worked out when it is painted.
const parts_max = 1_024;
const drawings_max = 256;
/// Of a helper. A shape with more is gone through again, one part of its height after another.
const edges_most = 4_096;
/// Of keys, to notice when two parts are the same shape.
const claims_count = 1_024;
/// How often the one that asks looks whether the others ended before it sleeps: some microseconds.
const looks_max = 2_000;

/// What is inside of an outline, or a line along it.
pub const Part = struct {
    outline: strips.Outline,
    rule: strips.Rule,
    /// The number of its drawing.
    drawing: u32,
    answer: Answer = undefined,

    pub const Answer = struct {
        /// Null when nothing of it is seen.
        piece: ?Piece,
        key: u128,
        result: Result,
    };

    pub const Result = union(enum) {
        /// It is there already, another part has it, or it did not fit.
        none,
        drawn: strips.Result,
        /// A line that the graphics card works out.
        cut: scene.cuts.Sheet,
    };
};

/// In the key of a line that the graphics card worked out. Its strips are others than those of the
/// same line drawn here, and so are its pixels, by a bit.
pub const cut_key: u128 = 0x9e37_79b9_7f4a_7c15_f39c_c060_5ced_c834;

/// In pixels. A wider one covers whole pixels one after another, which take nothing of a sheet when
/// they are found here.
const thin_most = 8;

fn is_thin_line(outline: *const strips.Outline) bool {
    const line = outline.line orelse return false;
    return line.width * outline.matrix.stretch() <= thin_most;
}

/// The parts of one drawing, which are together.
const Drawing = struct {
    words: []const u32,
    place: Drawings.Place,
    first: u32,
    count: u32,
};

/// Who works, with what it needs for that and for what it leaves.
const Hand = struct {
    /// Of who asks, it is the one that it paints with. It is there while they work.
    raster: *strips.Raster = undefined,
    /// For all the ones that it works out for an image.
    strips: []strips.Strip,
    sheet: []u8,
    strips_used: u32 = 0,
    sheet_used: u32 = 0,
    image: u32 = 0,
    thread: ?std.Thread = null,

    fn init(allocator: std.mem.Allocator, limits: strips.Limits) std.mem.Allocator.Error!Hand {
        const room = try stdx.reserve(allocator, strips.Strip, @max(1, limits.strips_max / 2));
        errdefer stdx.release(allocator, room);
        return .{
            .strips = room,
            .sheet = try stdx.reserve(allocator, u8, limits.sheet_size),
        };
    }

    fn deinit(hand: *Hand, allocator: std.mem.Allocator) void {
        stdx.release(allocator, hand.sheet);
        stdx.release(allocator, hand.strips);
        hand.* = undefined;
    }

    /// The same for a line that is not worked out here. Null for one that has to be.
    fn cut(
        hand: *Hand,
        most: strips.Limits,
        size: [2]u32,
        part: *const Part,
        room: *scene.cuts.Room,
    ) ?scene.cuts.Sheet {
        const strips_left = hand.strips[hand.strips_used..];
        const raster = hand.raster;
        const own = raster.strips;
        defer raster.strips = own;
        raster.strips = strips_left[0..@min(strips_left.len, most.strips_max)];
        const sheet = scene.cuts.cut(raster, size[0], size[1], &part.outline, room) catch
            return null;
        if (sheet.count == 0) return null;
        hand.strips_used += @intCast(sheet.strips.len);
        return sheet;
    }

    /// Null when it is too much, or there is no more room for this image. Who paints finds out.
    fn draw(hand: *Hand, most: strips.Limits, size: [2]u32, part: *const Part) ?strips.Result {
        const strips_left = hand.strips[hand.strips_used..];
        const sheet_left = hand.sheet[hand.sheet_used..];
        const raster = hand.raster;
        const own = .{ raster.strips, raster.sheet };
        defer raster.strips, raster.sheet = own;
        raster.strips = strips_left[0..@min(strips_left.len, most.strips_max)];
        raster.sheet = sheet_left[0..@min(sheet_left.len, most.sheet_size)];
        const result = raster.draw(size[0], size[1], part.rule, &part.outline) catch return null;
        hand.strips_used += @intCast(result.strips.len);
        hand.sheet_used += @intCast(result.pixels.len);
        return result;
    }
};

pub const ShapeCrew = struct {
    parts: []Part,
    parts_count: u32 = 0,
    drawings: [drawings_max]Drawing = undefined,
    drawings_count: u32 = 0,
    /// The first one is of who asks, and each other one has a thread.
    hands: []Hand,
    /// One for each helper. They leave what they draw in the room of their hands.
    rasters: []strips.Raster,
    limits: strips.Limits,
    threads_count: u32 = 0,
    has_started: bool = false,
    /// What nobody has to work out again. Nothing in it changes while they work.
    kept: *const KeptShapes = undefined,
    glyphs: *const gpu.Glyphs = undefined,
    /// Where the lines go that the graphics card works out. Null when it takes none.
    room: ?scene.cuts.Room = null,
    /// Where the first cut of the room is in the memory of the frame.
    room_start: u32 = 0,
    /// Which one they work on.
    image: u32 = 0,
    claims: [claims_count]std.atomic.Value(u64) = @splat(.init(0)),
    /// How many parts there are, and after it the next one that nobody took. Both at once, so that
    /// who comes late takes one of this image or none.
    turn: std.atomic.Value(u64) = .init(0),
    /// How many are worked out. Who asked sleeps on it.
    done: std.atomic.Value(u32) = .init(0),
    /// It changes when there is work, or no more of it. The others sleep on it.
    calls: std.atomic.Value(u32) = .init(0),
    is_over: std.atomic.Value(bool) = .init(false),

    /// Where it stays, because the threads know where it is.
    pub fn create(
        allocator: std.mem.Allocator,
        limits: strips.Limits,
        helpers: u32,
    ) std.mem.Allocator.Error!*ShapeCrew {
        assert(helpers > 0 and helpers <= helpers_most);
        const room = try stdx.reserve(allocator, ShapeCrew, 1);
        errdefer stdx.release(allocator, room);
        const crew = &room[0];
        const parts = try stdx.reserve(allocator, Part, parts_max);
        errdefer stdx.release(allocator, parts);
        const hands = try stdx.reserve(allocator, Hand, 1 + helpers);
        errdefer stdx.release(allocator, hands);
        for (hands, 0..) |*hand, index| {
            errdefer for (hands[0..index]) |*made| made.deinit(allocator);
            hand.* = try .init(allocator, limits);
        }
        errdefer for (hands) |*hand| hand.deinit(allocator);
        const rasters = try stdx.reserve(allocator, strips.Raster, helpers);
        errdefer stdx.release(allocator, rasters);
        for (rasters, hands[1..], 0..) |*raster, *hand, index| {
            errdefer for (rasters[0..index]) |*made| made.deinit(allocator);
            raster.* = try .init(allocator, .{
                .width_max = limits.width_max,
                .height_max = limits.height_max,
                .edges_max = @min(limits.edges_max, edges_most),
                .strips_max = 1,
                .sheet_size = strips.limit_rules.sheet_size.least,
            });
            hand.raster = raster;
        }
        crew.* = .{ .parts = parts, .hands = hands, .rasters = rasters, .limits = limits };
        return crew;
    }

    pub fn destroy(crew: *ShapeCrew, allocator: std.mem.Allocator) void {
        crew.is_over.store(true, .release);
        crew.call();
        for (crew.hands) |*hand| {
            if (hand.thread) |thread| thread.join();
            hand.deinit(allocator);
        }
        for (crew.rasters) |*raster| raster.deinit(allocator);
        stdx.release(allocator, crew.rasters);
        stdx.release(allocator, crew.hands);
        stdx.release(allocator, crew.parts);
        const room: []ShapeCrew = crew[0..1];
        stdx.release(allocator, room);
    }

    /// What was worked out for the last image is good for no other.
    pub fn clear(crew: *ShapeCrew) void {
        crew.parts_count = 0;
        crew.drawings_count = 0;
    }

    /// From here on `add` is for this drawing. False when there is no room for more.
    pub fn start_drawing(crew: *ShapeCrew, words: []const u32, place: Drawings.Place) bool {
        if (crew.drawings_count == drawings_max) return false;
        crew.drawings[crew.drawings_count] = .{
            .words = words,
            .place = place,
            .first = crew.parts_count,
            .count = 0,
        };
        crew.drawings_count += 1;
        return true;
    }

    /// The parts of a drawing are added in the order that they are painted in.
    pub fn add(crew: *ShapeCrew, outline: *const strips.Outline, rule: strips.Rule) bool {
        if (crew.parts_count == crew.parts.len) return false;
        const drawing = &crew.drawings[crew.drawings_count - 1];
        crew.parts[crew.parts_count] = .{
            .outline = outline.*,
            .rule = rule,
            .drawing = crew.drawings_count - 1,
        };
        crew.parts_count += 1;
        drawing.count += 1;
        return true;
    }

    /// What was worked out of a drawing: its first parts, or all of them.
    pub fn parts_of(
        crew: *const ShapeCrew,
        words: []const u32,
        place: *const Drawings.Place,
    ) []const Part {
        for (crew.drawings[0..crew.drawings_count]) |*drawing| {
            if (drawing.words.ptr != words.ptr or drawing.words.len != words.len) continue;
            if (!std.meta.eql(drawing.place, place.*)) continue;
            return crew.parts[drawing.first..][0..drawing.count];
        }
        return &.{};
    }

    /// Works out all the parts. Returns when all of them are done.
    pub fn work(
        crew: *ShapeCrew,
        raster: *strips.Raster,
        kept: *const KeptShapes,
        glyphs: *gpu.Glyphs,
    ) void {
        const count = crew.parts_count;
        if (count == 0) return;
        for (crew.parts[0..count]) |*part| if (is_thin_line(&part.outline)) {
            glyphs.wants_cuts = true;
            break;
        };
        crew.room = glyphs.open_room();
        defer if (crew.room) |*room| {
            crew.room_start = glyphs.close_room(room);
        };
        if (!crew.has_started) crew.start();
        crew.hands[0].raster = raster;
        crew.kept = kept;
        crew.glyphs = glyphs;
        crew.image +%= 1;
        for (&crew.claims) |*claim| claim.store(0, .monotonic);
        crew.done.store(0, .monotonic);
        // All that is above is seen by who takes one of these.
        crew.turn.store(@as(u64, count) << 32, .release);
        if (crew.threads_count > 0 and count > 1) crew.call();
        crew.take_all(&crew.hands[0]);
        var looks: u32 = 0;
        while (true) {
            const done = crew.done.load(.acquire);
            if (done == count) break;
            looks += 1;
            if (looks < looks_max) {
                std.atomic.spinLoopHint();
            } else io.futexWaitUncancelable(u32, &crew.done.raw, done);
        }
    }

    const io = std.Options.debug_io;

    fn call(crew: *ShapeCrew) void {
        _ = crew.calls.fetchAdd(1, .release);
        io.futexWake(u32, &crew.calls.raw, std.math.maxInt(u32));
    }

    fn start(crew: *ShapeCrew) void {
        crew.has_started = true;
        // Half of them, because two that share a core do little more than one.
        const cores = (std.Thread.getCpuCount() catch 1) / 2;
        for (crew.hands[1..@min(crew.hands.len, @max(1, cores))]) |*hand| {
            // With fewer of them it only takes longer.
            hand.thread = std.Thread.spawn(.{}, help, .{ crew, hand }) catch break;
            crew.threads_count += 1;
        }
    }

    fn help(crew: *ShapeCrew, hand: *Hand) void {
        while (true) {
            // Before looking for work, so that a call after that is not missed.
            const calls = crew.calls.load(.acquire);
            if (crew.is_over.load(.acquire)) return;
            crew.take_all(hand);
            io.futexWaitUncancelable(u32, &crew.calls.raw, calls);
        }
    }

    fn take_all(crew: *ShapeCrew, hand: *Hand) void {
        while (true) {
            const turn = crew.turn.fetchAdd(1, .acq_rel);
            const index: u32 = @truncate(turn);
            const count: u32 = @intCast(turn >> 32);
            if (index >= count) return;
            // From here until `done` counts it, the image cannot be another one.
            if (hand.image != crew.image) {
                hand.image = crew.image;
                hand.strips_used = 0;
                hand.sheet_used = 0;
            }
            crew.work_out(hand, &crew.parts[index]);
            if (crew.done.fetchAdd(1, .acq_rel) + 1 == count) {
                io.futexWake(u32, &crew.done.raw, 1);
            }
        }
    }

    fn work_out(crew: *ShapeCrew, hand: *Hand, part: *Part) void {
        const answer = &part.answer;
        answer.* = .{ .piece = null, .key = 0, .result = .none };
        const place = crew.drawings[part.drawing].place;
        const sides = hand.raster.sides_max();
        const piece = Piece.of(&part.outline, place, sides) orelse return;
        part.outline.grid.?.corner = piece.corner;
        answer.piece = piece;
        answer.key = key_of(&part.outline, part.rule, piece.size);
        if (crew.is_there(answer.key)) return;
        const takes_cuts = crew.room != null and is_thin_line(&part.outline);
        if (takes_cuts and crew.is_there(answer.key ^ cut_key)) return;
        const claim: u64 = @truncate(answer.key);
        if (crew.claims[claim % claims_count].swap(claim, .monotonic) == claim) return;
        if (takes_cuts) if (hand.cut(crew.limits, piece.size, part, &crew.room.?)) |sheet| {
            if (crew.glyphs.may_hold(.letter, sheet.width, sheet.height)) {
                answer.result = .{ .cut = sheet };
                return;
            }
        };
        const drawn = hand.draw(crew.limits, piece.size, part) orelse return;
        answer.result = .{ .drawn = drawn };
    }

    fn is_there(crew: *const ShapeCrew, key: u128) bool {
        const known = crew.kept.peek(key) orelse return false;
        return known.is_refused or crew.glyphs.has(.letter, key);
    }
};
