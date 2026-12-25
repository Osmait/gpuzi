//! The menus at the top of the screen and the one of the Dock, made of what the app says of them
//! (ADR 0113). AppKit asks before a menu opens whether each item can be chosen, and handles the
//! keys that are written beside them before any window does.

const std = @import("std");
const stdx = @import("stdx");
const shared_application = @import("window.zig").shared_application;
const objc = stdx.objc;
const send = objc.send;
const text_of = objc.text_of;
const Id = objc.Id;
const Item = stdx.AppMenuItem;
const assert = stdx.assert;

const state_on: isize = 1;
const held_shift: usize = 1 << 17;
const held_control: usize = 1 << 18;
const held_option: usize = 1 << 19;
const held_command: usize = 1 << 20;

pub const MacMenus = struct {
    asked: ?stdx.AppMenusAsked = null,
    /// The one of the Dock. Null when the app has none.
    dock: Id = null,

    pub fn deinit(menus: *MacMenus) void {
        objc.release(menus.dock);
        menus.* = .{};
    }

    /// `target` hears what is chosen, and is asked what can be.
    pub fn set(menus: *MacMenus, target: Id, asked: stdx.AppMenusAsked) void {
        menus.asked = asked;
        const application = shared_application();
        const bar = objc.new("NSMenu");
        defer objc.release(bar);
        for (asked.menus.bar) |*menu| {
            const inside = add_menu(bar, menu.title);
            fill(inside, menu.items, target, asked.shortcuts);
            // The system adds the names of the windows to the menu that has this one.
            if (has(menu.items, .minimize)) send(void, application, "setWindowsMenu:", .{inside});
        }
        send(void, application, "setMainMenu:", .{bar});
        objc.release(menus.dock);
        menus.dock = null;
        if (asked.menus.dock.len == 0) return;
        menus.dock = objc.new("NSMenu");
        fill(menus.dock, asked.menus.dock, target, asked.shortcuts);
    }

    /// Whether the item can be chosen now. AppKit asks it only of the ones of the app.
    pub fn can_do(menus: *const MacMenus, item: Id) bool {
        const asked = menus.asked orelse return false;
        // Without an action of the app it is one of the system.
        return asked.can_do(asked.context, action_of(item) orelse return true);
    }
};

/// Puts the items in a menu, with the keys of the ones that have a shortcut. `target` hears what
/// is chosen.
pub fn fill(menu: Id, items: []const Item, target: Id, shortcuts: []const stdx.Shortcut) void {
    const Level = struct { menu: Id, rest: []const Item };
    var levels: [stdx.menu_depth_max]Level = undefined;
    levels[0] = .{ .menu = menu, .rest = items };
    var depth: u32 = 1;
    while (depth > 0) {
        const level = &levels[depth - 1];
        if (level.rest.len == 0) {
            depth -= 1;
            continue;
        }
        const item = &level.rest[0];
        level.rest = level.rest[1..];
        switch (item.*) {
            .line => {
                const line = send(Id, objc.class("NSMenuItem"), "separatorItem", .{});
                send(void, level.menu, "addItem:", .{line});
            },
            .action => add_action(level.menu, item, target, shortcuts),
            .system => add_system(level.menu, item, target, shortcuts),
            .menu => |*inner| {
                assert(depth < levels.len);
                const inside = add_menu(level.menu, inner.title);
                levels[depth] = .{ .menu = inside, .rest = inner.items };
                depth += 1;
            },
        }
    }
}

fn add_action(menu: Id, item: *const Item, target: Id, shortcuts: []const stdx.Shortcut) void {
    const choice = &item.action;
    // AppKit keeps one that does nothing gray.
    const does = if (choice.is_disabled) null else objc.selector("gpuziMenu:");
    const added = add_item(menu, choice.title, does);
    send(void, added, "setTarget:", .{target});
    send(void, added, "setTag:", .{@as(isize, choice.action.value)});
    const group = send(Id, objc.class("NSNumber"), "numberWithUnsignedLongLong:", .{
        @as(c_ulonglong, choice.action.group),
    });
    send(void, added, "setRepresentedObject:", .{group});
    if (choice.is_checked) send(void, added, "setState:", .{state_on});
    const stroke = stdx.stroke_of_action(shortcuts, choice.action) orelse return;
    write_keys(added, stroke);
}

fn add_system(menu: Id, item: *const Item, target: Id, shortcuts: []const stdx.Shortcut) void {
    const title = item.system.title;
    const does = item.system.does;
    if (does == .services) {
        const inside = add_menu(menu, title);
        return send(void, shared_application(), "setServicesMenu:", .{inside});
    }
    if (has_taken(shortcuts, does)) {
        // AppKit puts the usual keys by itself on an item with one of its own actions.
        const other = add_item(menu, title, objc.selector("gpuziSystem:"));
        send(void, other, "setTarget:", .{target});
        return send(void, other, "setTag:", .{@as(isize, @backingInt(does))});
    }
    const added = add_item(menu, title, selector_of(does));
    write_keys(added, stroke_of(does) orelse return);
}

/// The app gave the keys of the system to something of its own.
fn has_taken(shortcuts: []const stdx.Shortcut, does: stdx.SystemItem) bool {
    const stroke = stroke_of(does) orelse return false;
    for (shortcuts) |*shortcut| if (std.meta.eql(shortcut.stroke, stroke)) return true;
    return false;
}

/// What `add_action` wrote in it.
pub fn action_of(item: Id) ?stdx.Action {
    const group = send(Id, item, "representedObject", .{}) orelse return null;
    return .{
        .group = send(c_ulonglong, group, "unsignedLongLongValue", .{}),
        .value = std.math.cast(u16, send(isize, item, "tag", .{})) orelse return null,
    };
}

/// It belongs to the menu.
fn add_item(menu: Id, title: [:0]const u8, action: ?objc.Selector) Id {
    return send(Id, menu, "addItemWithTitle:action:keyEquivalent:", .{
        text_of(title), action, objc.string(""),
    });
}

/// Another one inside, which belongs to it.
pub fn add_menu(menu: Id, title: [:0]const u8) Id {
    const item = add_item(menu, title, null);
    const named = send(Id, objc.class("NSMenu"), "alloc", .{});
    const inside = send(Id, named, "initWithTitle:", .{text_of(title)});
    defer objc.release(inside);
    send(void, item, "setSubmenu:", .{inside});
    return inside;
}

/// What `add_system` wrote in one whose keys the app has for something else.
pub fn do_system(item: Id) void {
    const does = std.enums.fromInt(stdx.SystemItem, send(isize, item, "tag", .{})) orelse return;
    const nobody: Id = null;
    const sent = "sendAction:to:from:";
    _ = send(objc.Bool, shared_application(), sent, .{ selector_of(does), nobody, item });
}

fn has(items: []const Item, wanted: stdx.SystemItem) bool {
    for (items) |*item| if (item.* == .system and item.system.does == wanted) return true;
    return false;
}

fn selector_of(does: stdx.SystemItem) objc.Selector {
    return switch (does) {
        .about => objc.selector("orderFrontStandardAboutPanel:"),
        .services => unreachable,
        .hide => objc.selector("hide:"),
        .hide_others => objc.selector("hideOtherApplications:"),
        .show_all => objc.selector("unhideAllApplications:"),
        .quit => objc.selector("terminate:"),
        .minimize => objc.selector("performMiniaturize:"),
        .zoom => objc.selector("performZoom:"),
        .full_screen => objc.selector("toggleFullScreen:"),
        .close => objc.selector("performClose:"),
        .symbols => objc.selector("orderFrontCharacterPalette:"),
        .next_tab => objc.selector("selectNextTab:"),
        .previous_tab => objc.selector("selectPreviousTab:"),
        .merge_tabs => objc.selector("mergeAllWindows:"),
    };
}

/// The keys that a person expects in every app.
fn stroke_of(does: stdx.SystemItem) ?stdx.Stroke {
    const command: stdx.Modifiers = .{ .super = true };
    const with_control: stdx.Modifiers = .{ .super = true, .ctrl = true };
    return switch (does) {
        .hide => .{ .symbol = .of('h'), .modifiers = command },
        .hide_others => .{ .symbol = .of('h'), .modifiers = .{ .super = true, .alt = true } },
        .quit => .{ .symbol = .of('q'), .modifiers = command },
        .minimize => .{ .symbol = .of('m'), .modifiers = command },
        .close => .{ .symbol = .of('w'), .modifiers = command },
        .full_screen => .{ .symbol = .of('f'), .modifiers = with_control },
        .symbols => .{ .symbol = .of(' '), .modifiers = with_control },
        .next_tab => .{ .symbol = .tab, .modifiers = .{ .ctrl = true } },
        .previous_tab => .{ .symbol = .tab, .modifiers = .{ .ctrl = true, .shift = true } },
        .about, .services, .show_all, .zoom, .merge_tabs => null,
    };
}

/// A key without command or control would be taken from whoever writes, so it is not said here: the
/// window hears it as always.
fn write_keys(item: Id, stroke: stdx.Stroke) void {
    const held = stroke.modifiers;
    if (!held.super and !held.ctrl) return;
    const code = code_of(stroke.symbol) orelse return;
    var room: [4]u8 = undefined;
    const size = std.unicode.utf8Encode(code, &room) catch return;
    send(void, item, "setKeyEquivalent:", .{text_of(room[0..size])});
    var mask: usize = 0;
    if (held.shift) mask |= held_shift;
    if (held.ctrl) mask |= held_control;
    if (held.alt) mask |= held_option;
    if (held.super) mask |= held_command;
    send(void, item, "setKeyEquivalentModifierMask:", .{mask});
}

/// The character that AppKit has for a key. Null for one that it does not have.
fn code_of(symbol: stdx.Symbol) ?u21 {
    const function_first = 0xf704;
    return switch (symbol) {
        .backspace => 0x08,
        .tab => 0x09,
        .enter => 0x0d,
        .escape => 0x1b,
        .up => 0xf700,
        .down => 0xf701,
        .left => 0xf702,
        .right => 0xf703,
        .delete => 0xf728,
        .home => 0xf729,
        .end => 0xf72b,
        .page_up => 0xf72c,
        .page_down => 0xf72d,
        .insert, .menu => null,
        .f1, .f2, .f3, .f4, .f5, .f6, .f7, .f8, .f9, .f10, .f11, .f12 => {
            return @intCast(function_first + @backingInt(symbol) - @backingInt(stdx.Symbol.f1));
        },
        _ => {
            const number = @backingInt(symbol);
            const unicode = 1 << 24;
            const code = if (number >= unicode) number - unicode else number;
            return std.math.cast(u21, code);
        },
    };
}

const Verb = enum { open, close };
const Checked = struct {
    can_close: bool = false,

    fn can_do(context: *anyopaque, action: stdx.Action) bool {
        const checked: *const Checked = @ptrCast(@alignCast(context));
        return action.as(Verb) == .open or checked.can_close;
    }
};

const sample: stdx.AppMenus = .{
    .bar = &.{
        .{ .title = "Sample", .items = &.{
            .{ .system = .{ .title = "Services", .does = .services } },
            .{ .system = .{ .title = "Quit Sample", .does = .quit } },
        } },
        .{ .title = "File", .items = &.{
            .of("Open…", Verb.open),
            .line,
            .{ .menu = .{ .title = "More", .items = &.{
                .{ .action = .{ .title = "Close", .action = .of(Verb.close), .is_checked = true } },
            } } },
            .{ .system = .{ .title = "Minimize", .does = .minimize } },
        } },
    },
    .dock = &.{.of("Open…", Verb.open)},
};

fn expect_title(expected: []const u8, item: Id) !void {
    try std.testing.expectEqualStrings(expected, objc.bytes_of(send(Id, item, "title", .{})));
}

test "mac menus: what the app says is what AppKit has, with the keys of the shortcuts" {
    const pool: objc.Pool = .start();
    defer pool.end();
    var checked: Checked = .{};
    const list = [_]stdx.Shortcut{
        .{ .stroke = try .parse("super+shift+o"), .action = .of(Verb.open) },
        // Without anything held it is not taken from whoever writes.
        .{ .stroke = try .parse("x"), .action = .of(Verb.close) },
        .{ .stroke = try .parse("super+m"), .action = .of(Verb.close) },
    };
    const application = shared_application();
    const before = objc.retain(send(Id, application, "mainMenu", .{}));
    defer objc.release(before);
    defer send(void, application, "setMainMenu:", .{before});
    var menus: MacMenus = .{};
    defer menus.deinit();
    menus.set(null, .{
        .menus = sample,
        .shortcuts = &list,
        .context = &checked,
        .can_do = &Checked.can_do,
    });
    const bar = send(Id, application, "mainMenu", .{});
    try std.testing.expectEqual(2, send(isize, bar, "numberOfItems", .{}));
    const file = send(Id, send(Id, bar, "itemAtIndex:", .{@as(isize, 1)}), "submenu", .{});
    try std.testing.expectEqual(4, send(isize, file, "numberOfItems", .{}));
    const open = send(Id, file, "itemAtIndex:", .{@as(isize, 0)});
    try expect_title("Open…", open);
    try std.testing.expect(menus.can_do(send(Id, file, "itemAtIndex:", .{@as(isize, 3)})));
    try std.testing.expectEqualStrings("o", objc.bytes_of(send(Id, open, "keyEquivalent", .{})));
    const mask = send(usize, open, "keyEquivalentModifierMask", .{});
    try std.testing.expectEqual(held_command | held_shift, mask);
    try std.testing.expectEqual(Verb.open, action_of(open).?.as(Verb).?);
    const more = send(Id, send(Id, file, "itemAtIndex:", .{@as(isize, 2)}), "submenu", .{});
    const close = send(Id, more, "itemAtIndex:", .{@as(isize, 0)});
    try std.testing.expectEqual(state_on, send(isize, close, "state", .{}));
    try std.testing.expectEqualStrings("", objc.bytes_of(send(Id, close, "keyEquivalent", .{})));
    // The app has these keys for something else.
    const minimize = send(Id, file, "itemAtIndex:", .{@as(isize, 3)});
    try std.testing.expectEqualStrings("", objc.bytes_of(send(Id, minimize, "keyEquivalent", .{})));
    try std.testing.expect(menus.can_do(open));
    try std.testing.expect(!menus.can_do(close));
    checked.can_close = true;
    try std.testing.expect(menus.can_do(close));
    try std.testing.expectEqual(1, send(isize, menus.dock, "numberOfItems", .{}));
}

test "mac menus: an item that says so is gray, whoever answers it" {
    const pool: objc.Pool = .start();
    defer pool.end();
    const menu = objc.new("NSMenu");
    defer objc.release(menu);
    const said: Item = .{ .action = .{ .title = "Open", .action = .of(Verb.open) } };
    var gray = said;
    gray.action.is_disabled = true;
    // Anybody who has what an item asks for: AppKit looks for that before it says it can be chosen.
    const target = objc.define("GpuziTestTarget", "NSObject", &.{
        .{ .name = "gpuziMenu:", .types = "v@:@", .function = @ptrCast(&hear_nothing) },
    });
    const hearer = send(Id, send(Id, target, "alloc", .{}), "init", .{});
    defer objc.release(hearer);
    fill(menu, &.{ said, gray }, hearer, &.{});
    send(void, menu, "update", .{});
    for ([_]bool{ true, false }, 0..) |expected, index| {
        const item = send(Id, menu, "itemAtIndex:", .{@as(isize, @intCast(index))});
        const is_enabled = objc.is_yes(send(objc.Bool, item, "isEnabled", .{}));
        try std.testing.expectEqual(expected, is_enabled);
    }
}

fn hear_nothing(_: Id, _: objc.Selector, _: Id) callconv(.c) void {}

test "mac menus: the keys as AppKit writes them" {
    const Case = struct { []const u8, u21 };
    for ([_]Case{
        .{ "a", 'a' },
        .{ "ñ", 'ñ' },
        .{ "€", '€' },
        .{ "f1", 0xf704 },
        .{ "f12", 0xf70f },
        .{ "up", 0xf700 },
        .{ "+", '+' },
        .{ "delete", 0xf728 },
        .{ "backspace", 0x08 },
    }) |case| {
        const stroke = try stdx.Stroke.parse(case[0]);
        try std.testing.expectEqual(case[1], code_of(stroke.symbol).?);
    }
    try std.testing.expectEqual(null, code_of(.insert));
}
