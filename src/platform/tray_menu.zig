//! The menu of the icon in the tray of a Linux desktop, as `com.canonical.dbusmenu`: the desktop
//! asks what is in it and draws it, and says what the person chose.

const std = @import("std");
const stdx = @import("stdx");
const Bus = @import("bus/bus.zig").Bus;
const Message = @import("bus/envelope.zig").Message;
const Reader = @import("bus/reader.zig").Reader;
const TrayBooks = @import("tray.zig").TrayBooks;
const Writer = @import("bus/writer.zig").Writer;
const Item = stdx.AppMenuItem;
const assert = stdx.assert;

pub const interface = "com.canonical.dbusmenu";
pub const path = "/StatusNotifierItem/Menu";
/// An entry with its properties and with the ones inside of it.
const layout = "(ia{sv}av)";
/// The menu itself, which is no entry.
const root = 0;

/// What the desktop may ask of the menu as a whole.
pub const Property = enum { Version, TextDirection, Status, IconThemePath };

pub fn put_property(values: *Writer, which: Property) void {
    switch (which) {
        .Version => {
            values.variant("u");
            values.number(u32, 3);
        },
        .TextDirection => put_text(values, "ltr"),
        .Status => put_text(values, "normal"),
        .IconThemePath => {
            values.variant("as");
            values.close_array(values.open_array("s"));
        },
    }
}

fn put_text(values: *Writer, text: []const u8) void {
    values.variant("s");
    values.string(text);
}

/// What it may ask of an entry. The ones that an entry does not have are not said.
const Trait = enum { type, label, enabled, @"toggle-type", @"toggle-state", @"children-display" };

fn has_trait(item: *const Item, trait: Trait) bool {
    return switch (item.*) {
        .line => trait == .type,
        .menu => trait == .label or trait == .@"children-display",
        .action => |action| switch (trait) {
            .label, .enabled => true,
            .@"toggle-type", .@"toggle-state" => action.is_checked,
            .type, .@"children-display" => false,
        },
        .system => unreachable,
    };
}

fn put_trait(values: *Writer, item: *const Item, trait: Trait) void {
    assert(has_trait(item, trait));
    switch (trait) {
        .type => put_text(values, "separator"),
        .@"children-display" => put_text(values, "submenu"),
        .@"toggle-type" => put_text(values, "checkmark"),
        .@"toggle-state" => {
            values.variant("i");
            values.number(i32, 1);
        },
        .enabled => {
            values.variant("b");
            values.boolean(!item.action.is_disabled);
        },
        .label => {
            values.variant("s");
            const title = if (item.* == .menu) item.menu.title else item.action.title;
            // One alone goes before the letter that the keyboard chooses.
            values.text_with(title, "_");
        },
    }
}

fn put_traits(values: *Writer, item: *const Item) void {
    const all = values.open_array("{sv}");
    for (std.enums.values(Trait)) |trait| if (has_trait(item, trait)) {
        values.structure();
        values.string(@tagName(trait));
        put_trait(values, item, trait);
    };
    values.close_array(all);
}

/// What the app shows now, each time under other numbers: a choice that comes late is then of
/// nobody, and never of the entry that took its place.
pub const Menu = struct {
    books: *TrayBooks,
    revision: u32,

    fn number_of(menu: Menu, item: *const Item) i32 {
        const place = (@intFromPtr(item) - @intFromPtr(menu.books.entries.ptr)) / @sizeOf(Item);
        assert(place < menu.books.shown_entries().len);
        return @intCast((menu.revision & 0x7fff) << 16 | @as(u32, @intCast(place + 1)));
    }

    fn find(menu: Menu, number: i32) ?*const Item {
        if (number <= root) return null;
        const asked: u32 = @intCast(number);
        if (asked >> 16 != menu.revision & 0x7fff) return null;
        const entries = menu.books.shown_entries();
        const place = asked & 0xffff;
        return if (place >= 1 and place <= entries.len) &entries[place - 1] else null;
    }

    /// One of these calls, which nobody else answers. False when it cannot be answered.
    pub fn hear_call(menu: Menu, bus: *Bus, message: *const Message) Reader.Error!bool {
        const known = enum {
            GetLayout,
            GetGroupProperties,
            GetProperty,
            Event,
            EventGroup,
            AboutToShow,
            AboutToShowGroup,
        };
        var body = message.body;
        return switch (std.meta.stringToEnum(known, message.head.member) orelse return false) {
            .GetLayout => menu.answer_layout(bus, message),
            .GetGroupProperties => menu.answer_traits(bus, message),
            .GetProperty => menu.answer_trait(bus, message),
            .Event => {
                try menu.hear_event(&body);
                return end(bus, message, "", .{});
            },
            .EventGroup => {
                var events = try body.open(.array);
                while (events.has_more()) {
                    var event = try events.open(.structure);
                    try menu.hear_event(&event);
                }
                return end(bus, message, "ai", .{"i"});
            },
            // What it has was said when it changed.
            .AboutToShow => {
                var draft = bus.reply(&message.head, "b");
                draft.values.boolean(false);
                return leaves(&draft);
            },
            .AboutToShowGroup => end(bus, message, "aiai", .{ "i", "i" }),
        };
    }

    /// An answer with nothing but empty lists.
    fn end(bus: *Bus, message: *const Message, signature: []const u8, lists: anytype) bool {
        var draft = bus.reply(&message.head, signature);
        inline for (lists) |element| {
            draft.values.close_array(draft.values.open_array(element));
        }
        return leaves(&draft);
    }

    fn hear_event(menu: Menu, event: *Reader) Reader.Error!void {
        const item = menu.find(try event.number(i32));
        if (!std.mem.eql(u8, try event.string(), "clicked")) return;
        const chosen = item orelse return;
        if (chosen.* != .action or chosen.action.is_disabled) return;
        menu.books.choose(chosen.action.action);
    }

    fn answer_layout(menu: Menu, bus: *Bus, message: *const Message) Reader.Error!bool {
        var body = message.body;
        const number = try body.number(i32);
        // Without a limit it is -1.
        const wanted = try body.number(i32);
        const deepest: usize = if (wanted < 0) stdx.menu_depth_max else @intCast(wanted);
        const from = menu.find(number);
        if (number != root and from == null) return false;
        var draft = bus.reply(&message.head, "u" ++ layout);
        draft.values.number(u32, menu.revision);
        menu.put_layout(&draft.values, from, deepest);
        return leaves(&draft);
    }

    /// With null, the whole menu.
    fn put_layout(menu: Menu, values: *Writer, from: ?*const Item, deepest: usize) void {
        const Level = struct { rest: []const Item, inside: Writer.Array };
        var levels: [stdx.menu_depth_max + 1]Level = undefined;
        menu.put_start(values, from);
        levels[0] = .{
            .rest = if (deepest > 0) menu.items_in(from) else &.{},
            .inside = values.open_array("v"),
        };
        var depth: usize = 1;
        while (depth > 0) {
            const level = &levels[depth - 1];
            if (level.rest.len == 0) {
                values.close_array(level.inside);
                depth -= 1;
                continue;
            }
            const item = &level.rest[0];
            level.rest = level.rest[1..];
            values.variant(layout);
            menu.put_start(values, item);
            levels[depth] = .{
                .rest = if (depth < deepest) menu.items_in(item) else &.{},
                .inside = values.open_array("v"),
            };
            depth += 1;
        }
    }

    /// Its number and its properties. What is inside goes after them.
    fn put_start(menu: Menu, values: *Writer, item: ?*const Item) void {
        values.structure();
        if (item) |some| {
            values.number(i32, menu.number_of(some));
            return put_traits(values, some);
        }
        values.number(i32, root);
        const all = values.open_array("{sv}");
        values.option("children-display", .{ .string = "submenu" });
        values.close_array(all);
    }

    fn items_in(menu: Menu, item: ?*const Item) []const Item {
        const some = item orelse return if (menu.books.shown) |shown| shown.menu else &.{};
        return if (some.* == .menu) some.menu.items else &.{};
    }

    /// Of these entries, or of all of them when it names none.
    fn answer_traits(menu: Menu, bus: *Bus, message: *const Message) Reader.Error!bool {
        var body = message.body;
        var numbers = try body.open(.array);
        var draft = bus.reply(&message.head, "a(ia{sv})");
        const all = draft.values.open_array("(ia{sv})");
        if (!numbers.has_more()) for (menu.books.shown_entries()) |*item| {
            menu.put_start(&draft.values, item);
        };
        while (numbers.has_more()) {
            const number = numbers.number(i32) catch |failure| {
                draft.leave();
                return failure;
            };
            menu.put_start(&draft.values, menu.find(number) orelse continue);
        }
        draft.values.close_array(all);
        return leaves(&draft);
    }

    fn answer_trait(menu: Menu, bus: *Bus, message: *const Message) Reader.Error!bool {
        var body = message.body;
        const item = menu.find(try body.number(i32)) orelse return false;
        const trait = std.meta.stringToEnum(Trait, try body.string()) orelse return false;
        if (!has_trait(item, trait)) return false;
        var draft = bus.reply(&message.head, "v");
        put_trait(&draft.values, item, trait);
        return leaves(&draft);
    }
};

fn leaves(draft: *Bus.Draft) bool {
    // It did not fit, and whoever asked hears that instead.
    _ = draft.send() catch return false;
    return true;
}
