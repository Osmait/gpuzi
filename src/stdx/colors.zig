//! What the numbers of a color are as light: those of sRGB, or those of Display P3, whose red,
//! green and blue are purer, as the ones of most phones and of the screens of a Mac. Both have the
//! same white and the same curve, so a gray is the same in both (ADR 0132).

const std = @import("std");
const assert = @import("assert.zig").assert;

pub const Colors = enum {
    srgb,
    display_p3,

    /// `pixels` are red, green, blue and alpha in the numbers of sRGB, with their colors multiplied
    /// by their alpha. They stay so in the numbers of this one.
    pub fn convert_srgb(colors: Colors, pixels: []u8) void {
        assert(pixels.len % 4 == 0);
        if (colors == .srgb) return;
        const numbers: Numbers = .init();
        const lights = light_of_all();
        var at: usize = 0;
        while (at < pixels.len) : (at += 4) {
            const pixel = pixels[at..][0..4];
            if (pixel[0] == pixel[1] and pixel[1] == pixel[2]) continue;
            const alpha: u32 = pixel[3];
            var straight: [3]u8 = undefined;
            for (&straight, pixel[0..3]) |*each, value| {
                each.* = @intCast(@min(255, (@as(u32, value) * 255 + alpha / 2) / @max(alpha, 1)));
            }
            const shown = numbers.of(times(p3_from_srgb, .{
                lights[straight[0]], lights[straight[1]], lights[straight[2]], 0,
            }));
            for (pixel[0..3], shown) |*value, each| {
                value.* = @intCast((@as(u32, each) * alpha + 127) / 255);
            }
        }
    }

    /// The color that looks as this one of sRGB does.
    pub fn from_srgb(colors: Colors, color: [3]u8) [3]u8 {
        var pixel: [4]u8 = .{ color[0], color[1], color[2], 255 };
        colors.convert_srgb(&pixel);
        return pixel[0..3].*;
    }
};

pub const Light = @Vector(4, f32);

/// Of light and not of numbers. One row for each of red, green and blue.
pub const p3_from_srgb = [3][3]f32{
    .{ 0.8224620, 0.1775380, 0 },
    .{ 0.0331942, 0.9668058, 0 },
    .{ 0.0170826, 0.0723974, 0.9105199 },
};

/// What is purer than sRGB is less than nothing here, or more than all.
pub const srgb_from_p3 = [3][3]f32{
    .{ 1.2249402, -0.2249402, 0 },
    .{ -0.0420570, 1.0420570, 0 },
    .{ -0.0196376, -0.0786361, 1.0982736 },
};

fn times(rows: [3][3]f32, light: Light) Light {
    const parts: [4]f32 = light;
    var result: [4]f32 = @splat(0);
    for (result[0..3], rows) |*sum, row| {
        for (row, parts[0..3]) |factor, part| sum.* += factor * part;
    }
    return result;
}

fn light_of_all() [256]f32 {
    var lights: [256]f32 = undefined;
    for (&lights, 0..) |*light, number| {
        light.* = light_of(@as(f32, @floatFromInt(number)) / 255);
    }
    return lights;
}

/// How much light a number is, both from zero to one.
pub fn light_of(value: f32) f32 {
    if (value <= 0.04045) return value / 12.92;
    return std.math.pow(f32, (value + 0.055) / 1.055, 2.4);
}

/// From light to the number that a screen shows it with.
pub const Numbers = struct {
    /// Close enough in the darkest part, where a little light is another number.
    const steps = 8_192;

    table: [steps + 1]u8,

    pub fn init() Numbers {
        var numbers: Numbers = undefined;
        var number: u8 = 0;
        var end = end_of(0);
        for (&numbers.table, 0..) |*place, index| {
            const step: f32 = @floatFromInt(index);
            while (number < 255 and step >= end) {
                number += 1;
                end = end_of(number);
            }
            place.* = number;
        }
        return numbers;
    }

    /// The step where the next number begins to be closer.
    fn end_of(number: u8) f32 {
        return light_of((@as(f32, @floatFromInt(number)) + 0.5) / 255) * steps;
    }

    pub fn of(numbers: *const Numbers, light: Light) [3]u8 {
        const zero: Light = @splat(0);
        const one: Light = @splat(1);
        const half: Light = @splat(0.5);
        const scaled = @min(@max(light, zero), one) * @as(Light, @splat(steps)) + half;
        const places: [4]u32 = @as(@Vector(4, u32), @intFromFloat(scaled));
        return .{
            numbers.table[places[0]],
            numbers.table[places[1]],
            numbers.table[places[2]],
        };
    }
};

test "colors: what is seen is the same in both, and grays do not change" {
    const expect_equal = std.testing.expectEqual;
    // As CSS Color 4 turns them.
    const known = [_][2][3]u8{
        .{ .{ 255, 0, 0 }, .{ 234, 51, 35 } },
        .{ .{ 0, 255, 0 }, .{ 117, 251, 76 } },
        .{ .{ 0, 0, 255 }, .{ 0, 0, 245 } },
        .{ .{ 255, 255, 255 }, .{ 255, 255, 255 } },
        .{ .{ 128, 128, 128 }, .{ 128, 128, 128 } },
    };
    for (known) |pair| {
        try expect_equal(pair[1], Colors.display_p3.from_srgb(pair[0]));
        try expect_equal(pair[0], Colors.srgb.from_srgb(pair[0]));
    }
    // Half clear: red, with its colors multiplied.
    var clear = [_]u8{ 128, 0, 0, 128, 0, 0, 0, 0 };
    Colors.display_p3.convert_srgb(&clear);
    try expect_equal([8]u8{ 117, 26, 18, 128, 0, 0, 0, 0 }, clear);
}
