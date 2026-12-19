//! Stands between the app and the real xkbcommon: counts what it makes and what it gets back, and
//! refuses when it is told to. The linker prefers these functions to the ones of the library.

const std = @import("std");
const blame = @import("calls.zig").blame;
const fails = @import("calls.zig").fails;

const Kind = enum { context, keymap, state, compose_table, compose_state };

/// How many references the app has to each kind of object.
pub var alive: std.EnumArray(Kind, i32) = .initFill(0);

pub fn alive_count() u32 {
    var count: u32 = 0;
    for (alive.values) |value| count += @intCast(@max(value, 0));
    return count;
}

/// The next one with this name, which is the one of the library.
fn real(comptime name: [:0]const u8, comptime Function: type) *const Function {
    const next: ?*anyopaque = @ptrFromInt(std.math.maxInt(usize));
    const found = std.c.dlsym(next, name) orelse @panic("xkbcommon has no " ++ name);
    return @ptrCast(found);
}

fn kept(kind: Kind, object: ?*anyopaque) ?*anyopaque {
    if (object != null) alive.getPtr(kind).* += 1;
    return object;
}

fn Reference(comptime kind: Kind, comptime name: [:0]const u8) type {
    return struct {
        fn ref(object: ?*anyopaque) callconv(.c) ?*anyopaque {
            const Function = fn (?*anyopaque) callconv(.c) ?*anyopaque;
            return kept(kind, real(name ++ "_ref", Function)(object));
        }

        fn unref(object: ?*anyopaque) callconv(.c) void {
            if (object == null) return;
            alive.getPtr(kind).* -= 1;
            if (alive.get(kind) < 0) blame(name ++ "_unref");
            real(name ++ "_unref", fn (?*anyopaque) callconv(.c) void)(object);
        }
    };
}

comptime {
    for (.{
        .{ Kind.context, "xkb_context" },
        .{ Kind.keymap, "xkb_keymap" },
        .{ Kind.state, "xkb_state" },
        .{ Kind.compose_table, "xkb_compose_table" },
        .{ Kind.compose_state, "xkb_compose_state" },
    }) |each| {
        const Double = Reference(each[0], each[1]);
        @export(&Double.ref, .{ .name = each[1] ++ "_ref" });
        @export(&Double.unref, .{ .name = each[1] ++ "_unref" });
    }
}

export fn xkb_context_new(flags: c_int) ?*anyopaque {
    const name = "xkb_context_new";
    if (fails(name)) return null;
    const Function = fn (c_int) callconv(.c) ?*anyopaque;
    return kept(.context, real(name, Function)(flags));
}

export fn xkb_keymap_new_from_buffer(
    context: ?*anyopaque,
    text: [*]const u8,
    size: usize,
    format: c_int,
    flags: c_int,
) ?*anyopaque {
    const name = "xkb_keymap_new_from_buffer";
    if (fails(name)) return null;
    const Function = fn (?*anyopaque, [*]const u8, usize, c_int, c_int) callconv(.c) ?*anyopaque;
    return kept(.keymap, real(name, Function)(context, text, size, format, flags));
}

export fn xkb_state_new(keymap: ?*anyopaque) ?*anyopaque {
    const name = "xkb_state_new";
    if (fails(name)) return null;
    const Function = fn (?*anyopaque) callconv(.c) ?*anyopaque;
    return kept(.state, real(name, Function)(keymap));
}

export fn xkb_compose_table_new_from_locale(
    context: ?*anyopaque,
    locale: [*:0]const u8,
    flags: c_int,
) ?*anyopaque {
    const name = "xkb_compose_table_new_from_locale";
    if (fails(name)) return null;
    const Function = fn (?*anyopaque, [*:0]const u8, c_int) callconv(.c) ?*anyopaque;
    return kept(.compose_table, real(name, Function)(context, locale, flags));
}

export fn xkb_compose_state_new(table: ?*anyopaque, flags: c_int) ?*anyopaque {
    const name = "xkb_compose_state_new";
    if (fails(name)) return null;
    const Function = fn (?*anyopaque, c_int) callconv(.c) ?*anyopaque;
    return kept(.compose_state, real(name, Function)(table, flags));
}

const Names = extern struct {
    rules: [*:0]const u8,
    model: [*:0]const u8,
    layout: [*:0]const u8,
    variant: [*:0]const u8,
    options: [*:0]const u8,
};

const Object = ?*anyopaque;
const Unref = fn (Object) callconv(.c) void;

/// The text that a compositor sends for these layouts, from the data of the system. It belongs to
/// the library of C. None of it is counted.
pub fn make_layouts(layouts: [*:0]const u8) ![*:0]u8 {
    const create_context = real("xkb_context_new", fn (c_int) callconv(.c) Object);
    const context = create_context(0) orelse return explain();
    defer real("xkb_context_unref", Unref)(context);
    const CreateKeymap = fn (Object, *const Names, c_int) callconv(.c) Object;
    const names: Names = .{
        .rules = "evdev",
        .model = "pc105",
        .layout = layouts,
        .variant = "",
        .options = "",
    };
    const create_keymap = real("xkb_keymap_new_from_names", CreateKeymap);
    const keymap = create_keymap(context, &names, 0) orelse return explain();
    defer real("xkb_keymap_unref", Unref)(keymap);
    const text_format = 1;
    const Write = fn (Object, c_int) callconv(.c) ?[*:0]u8;
    const write = real("xkb_keymap_get_as_string", Write);
    return write(keymap, text_format) orelse error.OutOfMemory;
}

fn explain() error{KeyboardDataMissing} {
    std.debug.print("this test needs the keyboards of the system: install xkb-data " ++
        "(xkeyboard-config in Arch)\n", .{});
    return error.KeyboardDataMissing;
}
