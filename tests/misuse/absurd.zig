//! Values that no app wants to say, of any public type. An app works its numbers out from files,
//! from the network and from divisions, so sooner or later it says one of these.

const std = @import("std");
const gpuzi = @import("gpuzi");

const floats = [_]f32{
    0,
    -0.0,
    1,
    -1,
    0.5,
    1.5,
    24,
    100,
    1e-30,
    1e9,
    1e20,
    1e6,
    -1e9,
    std.math.floatMin(f32),
    std.math.floatMax(f32),
    -std.math.floatMax(f32),
    std.math.nan(f32),
    std.math.inf(f32),
    -std.math.inf(f32),
    8_388_608,
};

/// Also what is not UTF-8, what has no width, and what goes from right to left.
const texts = [_][]const u8{
    "",                         "a",                        "Some words that are read",
    "\xff\xfe\x80",             "\xe6\xbc",                 "a\x00b",
    "\n\n\n",                   "\r\n\t",                   "\u{202e}\u{200d}\u{301}",
    "שלום עולם",
    "漢字かな交じり文",
    "👩\u{200d}👩\u{200d}👧\u{200d}👦",
    &@as([400]u8, @splat('o')), &@as([200]u8, @splat(' ')),
};

pub const Generator = struct {
    prng: std.Random,
    /// For what a field points at. It has to last until the element was given.
    arena: std.mem.Allocator,
    /// One of this many numbers is absurd. The rest are what the type says.
    odds: u32,
    handler: gpuzi.Handler,
    image: gpuzi.Image,

    pub fn any(generator: Generator, comptime T: type) T {
        return generator.value(T, null);
    }

    /// Most of its fields are as they come, as in a real element. What a type has inside comes back
    /// here, and no type is inside itself.
    fn value(generator: Generator, comptime T: type, usual: ?T) T {
        const prng = generator.prng;
        if (T == gpuzi.Handler) return generator.handler;
        if (T == gpuzi.Image) return if (prng.boolean()) generator.image else .none;
        if (T == f32) return generator.number(usual);
        if (T == []const u8) return texts[prng.uintLessThan(usize, texts.len)];
        if (T == [:0]const u8) {
            const words = generator.any([]const u8);
            const room = generator.arena.allocSentinel(u8, words.len, 0) catch unreachable;
            @memcpy(room, words);
            return room;
        }
        // One that gets something. Whatever it is, the function takes nothing.
        if (comptime is_handler(T)) return .{
            .function = generator.handler.function,
            .entity = generator.handler.entity,
        };
        return switch (@typeInfo(T)) {
            .bool => prng.boolean(),
            .int => generator.whole(T),
            .float => floats[prng.uintLessThan(usize, floats.len)],
            .@"enum" => named: {
                const all = comptime std.enums.values(T);
                // Only a number with a name of its own.
                if (all.len == 0) break :named @fromBackingInt(generator.whole(
                    @typeInfo(T).@"enum".tag_type,
                ));
                break :named all[prng.uintLessThan(usize, all.len)];
            },
            .void => {},
            .optional => |optional| if (prng.boolean())
                null
            else
                generator.any(optional.child),
            .array => |array| filled: {
                var all: T = undefined;
                for (&all) |*each| each.* = generator.any(array.child);
                break :filled all;
            },
            .@"struct" => generator.fields(T, usual),
            .@"union" => generator.one_of(T),
            .pointer => |pointer| generator.pointed(T, pointer),
            else => @compileError("nobody said how to make a " ++ @typeName(T)),
        };
    }

    fn is_handler(comptime T: type) bool {
        if (@typeInfo(T) != .@"struct") return false;
        return @hasField(T, "function") and @hasField(T, "entity");
    }

    fn number(generator: Generator, usual: ?f32) f32 {
        const prng = generator.prng;
        if (prng.uintLessThan(u32, generator.odds) == 0) {
            return floats[prng.uintLessThan(usize, floats.len)];
        }
        return usual orelse prng.float(f32) * 60;
    }

    fn whole(generator: Generator, comptime T: type) T {
        const prng = generator.prng;
        const least = std.math.minInt(T);
        const most = std.math.maxInt(T);
        return switch (prng.uintLessThan(u32, 6)) {
            0 => least,
            1 => most,
            2 => prng.int(T),
            else => @intCast(prng.uintAtMost(u8, @intCast(@min(most, 20)))),
        };
    }

    fn fields(generator: Generator, comptime T: type, usual: ?T) T {
        const info = @typeInfo(T).@"struct";
        var made: T = undefined;
        inline for (info.field_names, info.field_types, info.field_attrs) |name, Field, about| {
            const given: ?Field = if (usual) |all|
                @field(all, name)
            else
                about.defaultValue(Field);
            // Packed structs have fields that are there only to fill them.
            const is_filling = comptime std.mem.startsWith(u8, name, "_");
            const is_usual = is_filling or generator.prng.uintLessThan(u32, 4) > 0;
            @field(made, name) = if (is_usual and given != null)
                given.?
            else
                generator.value(Field, given);
        }
        return made;
    }

    fn one_of(generator: Generator, comptime T: type) T {
        const info = @typeInfo(T).@"union";
        const chosen = generator.prng.uintLessThan(usize, info.field_names.len);
        inline for (info.field_names, info.field_types, 0..) |name, Field, index| {
            if (index == chosen) return @unionInit(T, name, generator.value(Field, null));
        }
        unreachable;
    }

    fn pointed(
        generator: Generator,
        comptime T: type,
        comptime pointer: std.builtin.Type.Pointer,
    ) T {
        const Child = pointer.child;
        // What has no room is as if the field said nothing.
        if (pointer.size == .one) {
            const place = generator.arena.create(Child) catch unreachable;
            place.* = generator.value(Child, null);
            return place;
        }
        if (pointer.size != .slice) @compileError("nobody said how to make a " ++ @typeName(T));
        const count = generator.prng.uintLessThan(usize, 6);
        const all = generator.arena.alloc(Child, count) catch unreachable;
        for (all) |*each| each.* = generator.value(Child, null);
        return all;
    }
};
