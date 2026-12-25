//! The profile of color that a photo brings (ICC.1, versions 2 and 4): what each of its numbers
//! means as light. With it a photo of a phone, whose red is redder than the one of a screen, is
//! shown with the colors that were seen, and not with dull ones.
//!
//! Only the profiles that are a curve for each channel and three colors, which are those of
//! cameras, phones and screens, and the ones of a single curve for grays. One with large tables,
//! which are those of printers, says nothing here: the photo is then shown as if it had none, and
//! so is one whose profile is damaged.

const std = @import("std");
const stdx = @import("stdx");
const assert = stdx.assert;

/// What the numbers of a file are.
pub const Space = enum { gray, rgb };

const Colors = stdx.Colors;
const Numbers = stdx.Numbers;
const Vector = stdx.Light;

/// The light of sRGB from the one that profiles measure. One row for each of red, green and blue.
const srgb_from_light = [3][3]f32{
    .{ 3.1338561, -1.6168667, -0.4906146 },
    .{ -0.9787684, 1.9161415, 0.0334540 },
    .{ 0.0719453, -0.2289914, 1.4052427 },
};

/// The same for the screen that the app is for.
fn screen_from_light(colors: Colors) [3][3]f32 {
    if (colors == .srgb) return srgb_from_light;
    var result: [3][3]f32 = undefined;
    for (&result, stdx.p3_from_srgb) |*row, factors| {
        const parts: @Vector(3, f32) = factors;
        for (row, 0..) |*sum, column| sum.* = @reduce(.Add, parts * @Vector(3, f32){
            srgb_from_light[0][column], srgb_from_light[1][column], srgb_from_light[2][column],
        });
    }
    return result;
}

pub const Profile = struct {
    /// How much light each number of each channel is, from zero to one.
    curves: [3][256]f32,
    /// What each channel adds to the red, the green and the blue of the screen.
    columns: [3]Vector,

    /// Null when it is damaged, or of a kind that is not read, or not about this space, or when
    /// it says what everybody supposes, so that there is nothing to change.
    pub fn read(bytes: []const u8, space: Space) ?Profile {
        const profile = read_for(bytes, space, .srgb) orelse return null;
        return if (profile.changes_something()) profile else null;
    }

    /// For a screen with these colors, also when there is nothing to change.
    fn read_for(bytes: []const u8, space: Space, colors: Colors) ?Profile {
        const file = File.init(bytes) orelse return null;
        return switch (space) {
            .gray => file.read_gray(),
            .rgb => file.read_rgb(colors),
        };
    }

    /// From the numbers of one of the two kinds of screen to those of the other one, as light.
    fn between(rows: [3][3]f32) Profile {
        var profile: Profile = undefined;
        for (&profile.curves[0], 0..) |*light, number| {
            light.* = stdx.light_of(@as(f32, @floatFromInt(number)) / 255);
        }
        profile.curves[1] = profile.curves[0];
        profile.curves[2] = profile.curves[0];
        for (&profile.columns, 0..) |*column, index| {
            column.* = .{ rows[0][index], rows[1][index], rows[2][index], 0 };
        }
        return profile;
    }

    /// Changes the pixels of a file, whose colors do not multiply their alpha, into the numbers of
    /// this screen. `bytes` are the ones of its profile. Without one they are those of sRGB.
    pub fn show(bytes: ?[]const u8, space: Space, colors: Colors, pixels: []u8) void {
        const said = if (bytes) |some| read_for(some, space, colors) else null;
        const profile = said orelse return show_from(.srgb, colors, pixels);
        if (profile.changes_something()) profile.convert(pixels);
    }

    /// The same for a file that says only the name of its colors.
    pub fn show_from(from: Colors, colors: Colors, pixels: []u8) void {
        if (from == colors) return;
        const rows = if (colors == .srgb) stdx.srgb_from_p3 else stdx.p3_from_srgb;
        between(rows).convert(pixels);
    }

    /// Red, green, blue and alpha, which does not multiply the others.
    pub fn convert(profile: *const Profile, pixels: []u8) void {
        assert(pixels.len % 4 == 0);
        const numbers: Numbers = .init();
        var at: usize = 0;
        while (at < pixels.len) : (at += 4) {
            pixels[at..][0..3].* = profile.converted(&numbers, pixels[at..][0..3].*);
        }
    }

    fn converted(profile: *const Profile, numbers: *const Numbers, color: [3]u8) [3]u8 {
        var light: Vector = @splat(0);
        for (color, &profile.curves, profile.columns) |number, *curve, column| {
            light += column * @as(Vector, @splat(curve[number]));
        }
        return numbers.of(light);
    }

    /// Every number of each channel alone, of every two and of the grays.
    fn changes_something(profile: *const Profile) bool {
        const numbers: Numbers = .init();
        for (1..8) |channels| for (0..256) |number| {
            var color: [3]u8 = undefined;
            for (&color, 0..) |*each, index| {
                each.* = if (channels >> @intCast(index) & 1 != 0) @intCast(number) else 0;
            }
            for (color, profile.converted(&numbers, color)) |before, after| {
                if (@max(before, after) - @min(before, after) > 1) return true;
            }
        };
        return false;
    }
};

/// The bytes of a profile, any of which may be wrong.
const File = struct {
    bytes: []const u8,
    tags_count: u32,

    const header_size = 128;
    const tag_size = 12;

    fn init(bytes: []const u8) ?File {
        if (bytes.len < header_size + 4) return null;
        if (!std.mem.eql(u8, bytes[36..40], "acsp")) return null;
        const count = std.mem.readInt(u32, bytes[header_size..][0..4], .big);
        if (count > (bytes.len - header_size - 4) / tag_size) return null;
        return .{ .bytes = bytes, .tags_count = count };
    }

    /// Of these numbers, and measured as light and not as what an eye sees.
    fn is_from(file: *const File, space: *const [4]u8) bool {
        return std.mem.eql(u8, file.bytes[16..20], space) and
            std.mem.eql(u8, file.bytes[20..24], "XYZ ");
    }

    fn read_gray(file: *const File) ?Profile {
        if (!file.is_from("GRAY")) return null;
        const curve = file.read_curve("kTRC") orelse return null;
        var columns: [3]Vector = @splat(@splat(0));
        for (&columns, 0..) |*column, index| {
            var alone: [4]f32 = @splat(0);
            alone[index] = 1;
            column.* = alone;
        }
        return .{ .curves = @splat(curve), .columns = columns };
    }

    fn read_rgb(file: *const File, colors: Colors) ?Profile {
        if (!file.is_from("RGB ")) return null;
        var profile: Profile = undefined;
        for (&profile.curves, [_]*const [4]u8{ "rTRC", "gTRC", "bTRC" }) |*curve, name| {
            curve.* = file.read_curve(name) orelse return null;
        }
        for (&profile.columns, [_]*const [4]u8{ "rXYZ", "gXYZ", "bXYZ" }) |*column, name| {
            const light = file.read_light(name) orelse return null;
            var shown: [4]f32 = @splat(0);
            for (shown[0..3], screen_from_light(colors)) |*sum, row| {
                for (row, light) |factor, part| sum.* += factor * part;
            }
            column.* = shown;
        }
        return profile;
    }

    fn find(file: *const File, name: *const [4]u8) ?[]const u8 {
        for (0..file.tags_count) |index| {
            const tag = file.bytes[header_size + 4 + index * tag_size ..][0..tag_size];
            if (!std.mem.eql(u8, tag[0..4], name)) continue;
            const offset = std.mem.readInt(u32, tag[4..8], .big);
            const size = std.mem.readInt(u32, tag[8..12], .big);
            if (offset > file.bytes.len or size > file.bytes.len - offset) return null;
            return file.bytes[offset..][0..size];
        }
        return null;
    }

    fn read_light(file: *const File, name: *const [4]u8) ?[3]f32 {
        const data = file.find(name) orelse return null;
        if (data.len < 20 or !std.mem.eql(u8, data[0..4], "XYZ ")) return null;
        return .{ fixed(data[8..12]), fixed(data[12..16]), fixed(data[16..20]) };
    }

    fn read_curve(file: *const File, name: *const [4]u8) ?[256]f32 {
        const data = file.find(name) orelse return null;
        if (data.len < 12) return null;
        var curve: [256]f32 = undefined;
        if (std.mem.eql(u8, data[0..4], "curv")) {
            const count = std.mem.readInt(u32, data[8..12], .big);
            if (count > (data.len - 12) / 2) return null;
            const points = data[12..][0 .. count * 2];
            for (&curve, 0..) |*light, number| light.* = along(points, part_of(number));
        } else if (std.mem.eql(u8, data[0..4], "para")) {
            const formula = Formula.read(data[8..]) orelse return null;
            for (&curve, 0..) |*light, number| light.* = formula.at(part_of(number));
        } else return null;
        for (&curve) |*light| {
            if (!std.math.isFinite(light.*)) return null;
            light.* = std.math.clamp(light.*, 0, 1);
        }
        return curve;
    }
};

/// No points are a straight line, and one is a power. More are joined by straight lines.
fn along(points: []const u8, value: f32) f32 {
    const count = points.len / 2;
    if (count == 0) return value;
    if (count == 1) {
        const power = @as(f32, @floatFromInt(std.mem.readInt(u16, points[0..2], .big))) / 256;
        return std.math.pow(f32, value, power);
    }
    const place = value * @as(f32, @floatFromInt(count - 1));
    const first: usize = @min(@as(usize, @intFromFloat(place)), count - 2);
    const low: f32 = @floatFromInt(std.mem.readInt(u16, points[first * 2 ..][0..2], .big));
    const high: f32 = @floatFromInt(std.mem.readInt(u16, points[first * 2 + 2 ..][0..2], .big));
    return (low + (high - low) * (place - @as(f32, @floatFromInt(first)))) / 65_535;
}

/// A power, with a straight line for the darkest part. The names are the ones of the format.
const Formula = struct {
    g: f32,
    a: f32 = 1,
    b: f32 = 0,
    c: f32 = 0,
    d: f32 = 0,
    e: f32 = 0,
    f: f32 = 0,

    /// From the kind, two bytes that are nothing, and as many numbers as the kind has.
    fn read(data: []const u8) ?Formula {
        const kind = std.mem.readInt(u16, data[0..2], .big);
        const counts = [_]u8{ 1, 3, 4, 5, 7 };
        if (kind >= counts.len) return null;
        const count = counts[kind];
        if (data.len < 4 + @as(usize, count) * 4) return null;
        var numbers: [7]f32 = @splat(0);
        for (numbers[0..count], 0..) |*number, index| {
            number.* = fixed(data[4 + index * 4 ..][0..4]);
        }
        const g = numbers[0];
        const a = numbers[1];
        const b = numbers[2];
        const c = numbers[3];
        if (kind > 0 and a == 0) return null;
        return switch (kind) {
            0 => .{ .g = g },
            // Nothing below where the power starts, or always the same.
            1 => .{ .g = g, .a = a, .b = b, .d = -b / a },
            2 => .{ .g = g, .a = a, .b = b, .d = -b / a, .e = c, .f = c },
            else => .{
                .g = g,
                .a = a,
                .b = b,
                .c = c,
                .d = numbers[4],
                .e = numbers[5],
                .f = numbers[6],
            },
        };
    }

    fn at(formula: *const Formula, value: f32) f32 {
        if (value < formula.d) return formula.c * value + formula.f;
        const base = @max(0, formula.a * value + formula.b);
        return std.math.pow(f32, base, formula.g) + formula.e;
    }
};

fn part_of(number: usize) f32 {
    return @as(f32, @floatFromInt(number)) / 255;
}

/// With 16 bits after the point.
fn fixed(bytes: *const [4]u8) f32 {
    return @as(f32, @floatFromInt(std.mem.readInt(i32, bytes, .big))) / 65_536;
}

test "color profile: the numbers of the screen come back from their light" {
    const numbers: Numbers = .init();
    for (0..256) |number| {
        const value = part_of(number);
        const light = if (value <= 0.04045)
            value / 12.92
        else
            std.math.pow(f32, (value + 0.055) / 1.055, 2.4);
        const expected: u8 = @intCast(number);
        try std.testing.expectEqual([3]u8{ expected, 0, 255 }, numbers.of(.{ light, -1, 2, 0 }));
    }
}
