//! The app for somebody who hears a Mac, with VoiceOver or any other reader (ADR 0114). AppKit asks
//! each window what is in it, and what is there is an object for each `core.Thing`. An object keeps
//! only which one it is: what it says is read from the window each time, as with AT-SPI.
//!
//! While nobody asks nothing is made. All of it is in the thread of the windows.

const std = @import("std");
const core = @import("core");
const platform = @import("platform");
const stdx = @import("stdx");
const Alerts = @import("alerts.zig").Alerts;
const Seen = @import("atspi/answers.zig").Seen;
const WindowIndex = stdx.WindowIndex;
const field_text = @import("atspi/field_text.zig");
const objc = stdx.objc;
const send = objc.send;
const Id = objc.Id;
const Selector = objc.Selector;
const Range = extern struct { location: u64, length: u64 };
const byte_at_unit = stdx.byte_at_unit;
const units_of = stdx.units_of;
const assert = stdx.assert;
const scene = @import("scene");
const windows_max = platform.windows_max;

extern fn NSAccessibilityPostNotification(Id, Id) callconv(.c) void;
extern fn NSAccessibilityPostNotificationWithUserInfo(Id, Id, Id) callconv(.c) void;
extern fn NSAccessibilityUnignoredAncestor(Id) callconv(.c) Id;

/// Of a name or a value. More than that nobody wants to hear at once.
const text_max = 1 << 10;
/// How many objects there may be. They are a few of each window, those that were asked for.
const objects_max = 1 << 10;
/// Of a slider without steps, as with its keys.
const steps_of_all = 100;

pub const VoiceOver = struct {
    /// Null until the app is on a desktop.
    app: ?App = null,
    objects: [objects_max]Object = undefined,
    count: u32 = 0,
    /// The one that goes when there is no more room.
    oldest: u32 = 0,
    views: [windows_max]Id = @splat(null),
    at: ?At = null,
    alerts: Alerts = .{},
    /// What was told, for a test.
    told: Told = .{},

    pub const App = struct {
        context: *anyopaque,
        see: *const fn (*anyopaque, WindowIndex) ?Seen,
        desktop: *anyopaque,
        ask: *const fn (*anyopaque, platform.Asked) void,
    };

    const Object = struct { window: WindowIndex, thing: core.Thing, id: Id };

    /// What the person is at, as it was told last.
    const At = struct {
        window: WindowIndex,
        thing: core.Thing,
        name: u64,
        value: u64,
        selection: ?[2]u32,
    };

    const Told = struct { focus: u32 = 0, value: u32 = 0, alerts: u32 = 0 };

    pub fn start(over: *VoiceOver, app: App) void {
        over.app = app;
    }

    pub fn deinit(over: *VoiceOver) void {
        for (over.objects[0..over.count]) |*object| drop(object);
        over.* = undefined;
    }

    pub fn hearing(over: *VoiceOver) stdx.Hearing {
        return .{
            .context = over,
            .children = &children_of_window,
            .focused = &focused_in,
            .at = &object_at,
        };
    }

    // What a window asks.

    fn children_of_window(context: *anyopaque, window: WindowIndex, view: Id) Id {
        const over: *VoiceOver = @ptrCast(@alignCast(context));
        const seen = over.look(window, view) orelse return null;
        return over.objects_inside(window, &seen, seen.reading.window(), .all);
    }

    fn focused_in(context: *anyopaque, window: WindowIndex, view: Id) Id {
        const over: *VoiceOver = @ptrCast(@alignCast(context));
        const seen = over.look(window, view) orelse return null;
        const thing = seen.reading.attention() orelse return null;
        if (std.meta.eql(thing, seen.reading.window())) return null;
        return over.object_of(window, &seen, thing);
    }

    fn object_at(context: *anyopaque, window: WindowIndex, view: Id, point: objc.Point) Id {
        const over: *VoiceOver = @ptrCast(@alignCast(context));
        const seen = over.look(window, view) orelse return null;
        const reading = &seen.reading;
        const thing = reading.thing_at(@floatCast(point.x), @floatCast(point.y)) orelse return null;
        if (std.meta.eql(thing, reading.window())) return null;
        return over.object_of(window, &seen, thing);
    }

    fn look(over: *VoiceOver, window: WindowIndex, view: Id) ?Seen {
        over.views[window.index()] = view;
        return over.see(window);
    }

    fn see(over: *const VoiceOver, window: WindowIndex) ?Seen {
        const app = over.app orelse return null;
        return app.see(app.context, window);
    }

    // The objects.

    /// It stays the same while the thing is there, because the reader compares them.
    fn object_of(over: *VoiceOver, window: WindowIndex, seen: *const Seen, thing: core.Thing) Id {
        assert(seen.reading.has(thing));
        for (over.objects[0..over.count]) |*object| {
            if (object.window == window and std.meta.eql(object.thing, thing)) return object.id;
        }
        if (over.count == objects_max) over.sweep(window, seen);
        const made = send(Id, send(Id, thing_class(), "alloc", .{}), "init", .{});
        objc.set_owner(made, over);
        const object: Object = .{ .window = window, .thing = thing, .id = made };
        if (over.count < objects_max) {
            over.objects[over.count] = object;
            over.count += 1;
            return made;
        }
        drop(&over.objects[over.oldest]);
        over.objects[over.oldest] = object;
        over.oldest = (over.oldest + 1) % objects_max;
        return made;
    }

    /// Forgets those of a window that are not there any more.
    fn sweep(over: *VoiceOver, window: WindowIndex, seen: ?*const Seen) void {
        var kept: u32 = 0;
        for (over.objects[0..over.count]) |*object| {
            const is_there = object.window != window or
                (if (seen) |some| some.reading.has(object.thing) else false);
            if (is_there) {
                over.objects[kept] = object.*;
                kept += 1;
            } else drop(object);
        }
        over.count = kept;
        over.oldest = 0;
    }

    /// The reader may keep it for longer, and then it answers nothing.
    fn drop(object: *const Object) void {
        objc.set_owner(object.id, null);
        post(object.id, "AXUIElementDestroyed");
        objc.release(object.id);
    }

    /// An array, which goes with the pool of the moment.
    fn objects_inside(
        over: *VoiceOver,
        window: WindowIndex,
        seen: *const Seen,
        thing: core.Thing,
        which: enum { all, rows, chosen },
    ) Id {
        const list = send(Id, objc.class("NSMutableArray"), "array", .{});
        const reading = &seen.reading;
        var inside = reading.children(thing);
        while (inside.next()) |child| {
            const access = reading.access(child);
            const is_wanted = switch (which) {
                .all => true,
                .rows => access.role == .table_row or access.role == .tree_item,
                .chosen => access.states.is_chosen,
            };
            if (!is_wanted) continue;
            send(void, list, "addObject:", .{over.object_of(window, seen, child)});
        }
        return list;
    }

    // What is told without being asked.

    /// Once in each turn in which something changed. Nobody is told before somebody asked.
    pub fn tell(over: *VoiceOver, active: ?WindowIndex) void {
        const has_asked = for (over.views) |view| {
            if (view != null) break true;
        } else false;
        if (!has_asked) return;
        const pool: objc.Pool = .start();
        defer pool.end();
        for (&over.views, 0..) |*view, index| {
            if (view.* == null) continue;
            const seen = over.see(.of(index));
            over.sweep(.of(index), if (seen) |*some| some else null);
            if (seen == null) view.* = null;
        }
        const window = active orelse return;
        const seen = over.see(window) orelse return;
        over.tell_alerts(window, &seen);
        const thing = seen.reading.attention() orelse {
            over.at = null;
            return;
        };
        over.tell_thing(window, &seen, thing);
    }

    fn tell_thing(
        over: *VoiceOver,
        window: WindowIndex,
        seen: *const Seen,
        thing: core.Thing,
    ) void {
        const reading = &seen.reading;
        if (std.meta.eql(thing, reading.window())) return;
        var room: [text_max]u8 = undefined;
        const written = reading.written(thing);
        const now: At = .{
            .window = window,
            .thing = thing,
            .name = hash_of(reading.name(thing, &room)),
            .value = value_hash(reading, thing),
            .selection = if (written) |some| selection_of(&some) else null,
        };
        const before = over.at;
        over.at = now;
        const object = over.object_of(window, seen, thing);
        const is_same = if (before) |last|
            last.window == window and std.meta.eql(last.thing, thing)
        else
            false;
        if (!is_same) {
            over.told.focus += 1;
            return post(object, "AXFocusedUIElementChanged");
        }
        if (now.name != before.?.name) post(object, "AXTitleChanged");
        if (now.value != before.?.value) {
            over.told.value += 1;
            post(object, "AXValueChanged");
        }
        if (!std.meta.eql(now.selection, before.?.selection)) post(object, "AXSelectedTextChanged");
    }

    fn tell_alerts(over: *VoiceOver, window: WindowIndex, seen: *const Seen) void {
        var rooms: [2][Alerts.text_max]u8 = undefined;
        var found: [2]Alerts.Alert = undefined;
        for (over.alerts.news(&seen.reading, window, &rooms, &found)) |*alert| {
            over.told.alerts += 1;
            const medium: isize = 50;
            const high: isize = 90;
            const about = objc.new("NSMutableDictionary");
            defer objc.release(about);
            const number = send(Id, objc.class("NSNumber"), "numberWithInteger:", .{
                if (alert.is_urgent) high else medium,
            });
            const said = text_of(alert.text);
            send(void, about, "setObject:forKey:", .{ said, name_of("AXAnnouncementKey") });
            send(void, about, "setObject:forKey:", .{ number, name_of("AXPriorityKey") });
            // It is said by the window, because what says it may be gone at once.
            const view = over.views[window.index()];
            const from = send(Id, view, "window", .{});
            if (from == null) continue;
            const name = name_of("AXAnnouncementRequested");
            NSAccessibilityPostNotificationWithUserInfo(from, name, about);
        }
    }

    fn post(object: Id, comptime name: [:0]const u8) void {
        NSAccessibilityPostNotification(object, name_of(name));
    }

    /// Which one an object is, while it is there.
    fn of(object: Id) ?Of {
        const over = objc.owner_of(VoiceOver, object) orelse return null;
        for (over.objects[0..over.count]) |*known| {
            if (known.id != object) continue;
            const seen = over.see(known.window) orelse return null;
            if (!seen.reading.has(known.thing)) return null;
            return .{ .over = over, .window = known.window, .thing = known.thing, .seen = seen };
        }
        return null;
    }
};

/// A thing, while it is asked about.
const Of = struct {
    over: *VoiceOver,
    window: WindowIndex,
    thing: core.Thing,
    seen: Seen,

    fn access(of: *const Of) core.Access {
        return of.seen.reading.access(of.thing);
    }

    fn view(of: *const Of) Id {
        return of.over.views[of.window.index()];
    }

    fn written(of: *const Of) ?core.Written {
        return of.seen.reading.written(of.thing);
    }

    fn ask(of: *const Of, what: platform.Asked.What, start: u32, end: u32, value: f32) void {
        const app = of.over.app.?;
        app.ask(app.desktop, .{
            .window = of.window,
            .what = what,
            .node = of.thing.node,
            .made = of.thing.made,
            .start = start,
            .end = end,
            .value = value,
        });
    }

    fn on_screen(of: *const Of, box: scene.Rect) objc.Rect {
        const inside: objc.Rect = .{
            .origin = .{ .x = box.x, .y = box.y },
            .size = .{ .width = box.width, .height = box.height },
        };
        const from = of.view();
        const window = send(Id, from, "window", .{});
        // Nobody sees a window without one, and then it is as if it was the screen.
        if (window == null) return inside;
        const nobody: Id = null;
        const in_window = send(objc.Rect, from, "convertRect:toView:", .{ inside, nobody });
        return send(objc.Rect, window, "convertRectToScreen:", .{in_window});
    }
};

fn hash_of(bytes: []const u8) u64 {
    return std.hash.Wyhash.hash(0, bytes);
}

/// Changes with all that a reader calls the value of a thing.
fn value_hash(reading: *const core.Reading, thing: core.Thing) u64 {
    const access = reading.access(thing);
    if (reading.written(thing)) |some| return hash_of(some.bytes);
    var room: [text_max]u8 = undefined;
    var hasher: std.hash.Wyhash = .init(0);
    hasher.update(std.mem.asBytes(&access.states.is_checked));
    hasher.update(std.mem.asBytes(&access.states.is_mixed));
    hasher.update(std.mem.asBytes(&access.states.is_open));
    if (access.value) |value| {
        hasher.update(std.mem.asBytes(&value.now));
        hasher.update(value.text);
    }
    if (access.role == .combo_box) hasher.update(reading.texts(thing, &room));
    return hasher.final();
}

fn selection_of(written: *const core.Written) ?[2]u32 {
    if (written.selection) |some| {
        return .{ @min(some.start, some.end), @max(some.start, some.end) };
    }
    const caret = written.caret orelse return null;
    return .{ caret, caret };
}

/// Names of the system never change, so they are written here and not linked.
fn name_of(comptime name: [:0]const u8) Id {
    return objc.string(name);
}

/// Until the pool of the moment ends. A byte that is no letter becomes the sign for that.
fn text_of(bytes: []const u8) Id {
    var room: [4 * text_max]u8 = undefined;
    const encoding_utf8: usize = 4;
    const is_good = std.unicode.utf8ValidateSlice(bytes);
    const good = if (is_good) bytes else clean(&room, bytes);
    const text = send(Id, objc.class("NSString"), "alloc", .{});
    const made = send(Id, text, "initWithBytes:length:encoding:", .{
        good.ptr, good.len, encoding_utf8,
    });
    return send(Id, made, "autorelease", .{});
}

fn clean(room: []u8, bytes: []const u8) []const u8 {
    var letters: stdx.Letters = .{ .bytes = bytes };
    var size: usize = 0;
    while (letters.next()) |letter| {
        if (letter.bytes.len > room.len - size) break;
        @memcpy(room[size..][0..letter.bytes.len], letter.bytes);
        size += letter.bytes.len;
    }
    return room[0..size];
}

/// Null for an empty one, which says nothing.
fn text_or_nothing(bytes: []const u8) Id {
    return if (bytes.len > 0) text_of(bytes) else null;
}

fn number_of(number: f64) Id {
    return send(Id, objc.class("NSNumber"), "numberWithDouble:", .{number});
}

const Kind = struct { role: [:0]const u8, subrole: [:0]const u8 = "" };

fn kind_of(role: core.Role, is_private: bool) Kind {
    return switch (role) {
        .label => .{ .role = "AXStaticText" },
        .heading => .{ .role = "AXHeading" },
        .link => .{ .role = "AXLink" },
        .image => .{ .role = "AXImage" },
        .button => .{ .role = "AXButton" },
        .menu_button => .{ .role = "AXMenuButton" },
        .check_box => .{ .role = "AXCheckBox" },
        .switch_ => .{ .role = "AXCheckBox", .subrole = "AXSwitch" },
        .radio_button => .{ .role = "AXRadioButton" },
        .slider => .{ .role = "AXSlider" },
        .number_field => .{ .role = "AXIncrementor" },
        .progress_bar => .{ .role = "AXProgressIndicator" },
        .combo_box => .{ .role = "AXPopUpButton" },
        .text_field => .{
            .role = "AXTextField",
            .subrole = if (is_private) "AXSecureTextField" else "",
        },
        .text_area => .{ .role = "AXTextArea" },
        .menu_item, .menu_item_check => .{ .role = "AXMenuItem" },
        .tab => .{ .role = "AXRadioButton", .subrole = "AXTabButton" },
        // An option is read as its text, and says that it is chosen.
        .list_item => .{ .role = "AXStaticText" },
        .tree_item => .{ .role = "AXRow", .subrole = "AXOutlineRow" },
        .table_row => .{ .role = "AXRow", .subrole = "AXTableRow" },
        .cell, .column_header, .row_header => .{ .role = "AXCell" },
        .separator => .{ .role = "AXSplitter" },
        .tooltip, .window, .group => .{ .role = "AXGroup" },
        .alert => .{ .role = "AXGroup", .subrole = "AXApplicationAlert" },
        .status => .{ .role = "AXGroup", .subrole = "AXApplicationStatus" },
        .radio_group => .{ .role = "AXRadioGroup" },
        .list => .{ .role = "AXList" },
        .tree => .{ .role = "AXOutline" },
        .table => .{ .role = "AXTable" },
        .menu => .{ .role = "AXMenu" },
        .tab_list => .{ .role = "AXTabGroup" },
        .tool_bar => .{ .role = "AXToolbar" },
        .dialog => .{ .role = "AXGroup", .subrole = "AXApplicationDialog" },
    };
}

// What follows is what AppKit asks an object. Each one looks at the window again.

fn thing_class() objc.Class {
    return objc.define("GpuziThing", "NSAccessibilityElement", &(about_it ++ about_places ++
        about_values ++ about_text));
}

fn added(
    comptime name: [:0]const u8,
    comptime types: [:0]const u8,
    comptime function: anytype,
) objc.Added {
    return .{ .name = name, .types = types, .function = @ptrCast(&function) };
}

const range_type = "{_NSRange=QQ}";
const rect_type = "{CGRect={CGPoint=dd}{CGSize=dd}}";

const about_it = [_]objc.Added{
    added("isAccessibilityElement", "B@:", says_yes),
    added("isAccessibilitySelectorAllowed:", "B@::", is_allowed),
    added("accessibilityRole", "@@:", says_role),
    added("accessibilitySubrole", "@@:", says_subrole),
    added("accessibilityLabel", "@@:", says_label),
    added("accessibilityHelp", "@@:", says_help),
    added("accessibilityIdentifier", "@@:", says_identifier),
    added("isAccessibilityEnabled", "B@:", is_enabled),
    added("isAccessibilityFocused", "B@:", is_focused),
    added("setAccessibilityFocused:", "v@:B", set_focused),
    added("isAccessibilitySelected", "B@:", is_selected),
    added("isAccessibilityExpanded", "B@:", is_expanded),
    added("isAccessibilityDisclosed", "B@:", is_expanded),
    added("isAccessibilityRequired", "B@:", is_required),
    added("isAccessibilityModal", "B@:", is_modal),
    added("accessibilityPerformPress", "B@:", press_it),
};

const about_places = [_]objc.Added{
    added("accessibilityParent", "@@:", parent_of),
    added("accessibilityChildren", "@@:", children_of),
    added("accessibilityRows", "@@:", rows_inside),
    added("accessibilitySelectedChildren", "@@:", chosen_inside),
    added("accessibilityWindow", "@@:", window_of),
    added("accessibilityTopLevelUIElement", "@@:", window_of),
    added("accessibilityFrame", rect_type ++ "@:", frame_of),
    added("accessibilityIndex", "q@:", index_of),
    added("accessibilityDisclosureLevel", "q@:", level_of),
    added("accessibilityRowCount", "q@:", row_count),
    added("accessibilityColumnCount", "q@:", column_count),
    added("accessibilityRowIndexRange", range_type ++ "@:", row_range),
    added("accessibilityColumnIndexRange", range_type ++ "@:", column_range),
    added("accessibilityOrientation", "q@:", orientation_of),
};

const about_values = [_]objc.Added{
    added("accessibilityValue", "@@:", value_of),
    added("setAccessibilityValue:", "v@:@", set_value),
    added("accessibilityValueDescription", "@@:", value_text),
    added("accessibilityPlaceholderValue", "@@:", hint_of),
    added("accessibilityMinValue", "@@:", value_min),
    added("accessibilityMaxValue", "@@:", value_max),
    added("accessibilityPerformIncrement", "B@:", increment),
    added("accessibilityPerformDecrement", "B@:", decrement),
};

const about_text = [_]objc.Added{
    added("accessibilityNumberOfCharacters", "q@:", character_count),
    added("accessibilitySelectedText", "@@:", selected_text),
    added("accessibilitySelectedTextRange", range_type ++ "@:", selected_range),
    added("setAccessibilitySelectedTextRange:", "v@:" ++ range_type, set_selected_range),
    added("accessibilityVisibleCharacterRange", range_type ++ "@:", whole_range),
    added("accessibilityInsertionPointLineNumber", "q@:", caret_line),
    added("accessibilityStringForRange:", "@@:" ++ range_type, string_for_range),
    added("accessibilityLineForIndex:", "q@:q", line_for_index),
    added("accessibilityRangeForLine:", range_type ++ "@:q", range_for_line),
    added("accessibilityRangeForIndex:", range_type ++ "@:q", range_for_index),
    added("accessibilityRangeForPosition:", range_type ++ "@:{CGPoint=dd}", range_at),
    added("accessibilityFrameForRange:", rect_type ++ "@:" ++ range_type, frame_for_range),
};

fn says_yes(_: Id, _: Selector) callconv(.c) objc.Bool {
    return objc.bool_of(true);
}

/// What a thing does not have is not offered, so that nobody hears of it.
fn is_allowed(object: Id, _: Selector, asked: Selector) callconv(.c) objc.Bool {
    const of = VoiceOver.of(object) orelse return objc.bool_of(false);
    const access = of.access();
    const has_value = if (access.value) |some| some.on_set != null else false;
    const has_cell = access.cell != null;
    const has_cells = access.cells != null;
    const is_tree_item = access.role == .tree_item;
    const rules = .{
        .{ "setAccessibilityFocused:", access.states.takes_focus },
        .{ "accessibilityPerformPress", of.seen.reading.click(of.thing) != null },
        .{ "setAccessibilityValue:", has_value },
        .{ "accessibilityPerformIncrement", has_value },
        .{ "accessibilityPerformDecrement", has_value },
        .{ "accessibilityMinValue", access.value != null },
        .{ "accessibilityMaxValue", access.value != null },
        .{ "isAccessibilityExpanded", access.states.can_open },
        .{ "isAccessibilityDisclosed", is_tree_item },
        .{ "accessibilityDisclosureLevel", is_tree_item },
        .{ "accessibilityRows", access.role == .table or access.role == .tree },
        .{ "accessibilityRowCount", has_cells },
        .{ "accessibilityColumnCount", has_cells },
        .{ "accessibilityRowIndexRange", has_cell },
        .{ "accessibilityColumnIndexRange", has_cell },
        .{ "accessibilityOrientation", access.orientation != null },
        .{ "setAccessibilitySelectedTextRange:", of.seen.reading.pointed(of.thing) != null },
    };
    inline for (rules) |rule| {
        if (asked == objc.selector(rule[0])) return objc.bool_of(rule[1]);
    }
    inline for (about_text) |each| {
        if (asked == objc.selector(each.name)) return objc.bool_of(of.written() != null);
    }
    return send(objc.Bool, object, "respondsToSelector:", .{asked});
}

fn says_role(object: Id, _: Selector) callconv(.c) Id {
    const of = VoiceOver.of(object) orelse return name_of("AXUnknown");
    return objc.string(kind_of(of.access().role, of.seen.reading.is_private(of.thing)).role);
}

fn says_subrole(object: Id, _: Selector) callconv(.c) Id {
    const of = VoiceOver.of(object) orelse return null;
    const kind = kind_of(of.access().role, of.seen.reading.is_private(of.thing));
    return if (kind.subrole.len > 0) objc.string(kind.subrole) else null;
}

/// What only is a text says it as its value.
fn says_label(object: Id, _: Selector) callconv(.c) Id {
    const of = VoiceOver.of(object) orelse return null;
    if (of.access().role == .label) return null;
    var room: [text_max]u8 = undefined;
    return text_or_nothing(of.seen.reading.name(of.thing, &room));
}

/// A Mac has no place for the keys, so they are said here.
fn says_help(object: Id, _: Selector) callconv(.c) Id {
    const of = VoiceOver.of(object) orelse return null;
    const access = of.access();
    if (access.shortcut.len == 0) return text_or_nothing(access.description);
    if (access.description.len == 0) return text_of(access.shortcut);
    var room: [2 * text_max]u8 = undefined;
    const both = std.fmt.bufPrint(&room, "{s} ({s})", .{ access.description, access.shortcut });
    return text_of(both catch access.description);
}

fn says_identifier(object: Id, _: Selector) callconv(.c) Id {
    const of = VoiceOver.of(object) orelse return null;
    return text_or_nothing(of.access().id);
}

fn is_enabled(object: Id, _: Selector) callconv(.c) objc.Bool {
    const of = VoiceOver.of(object) orelse return objc.bool_of(false);
    return objc.bool_of(!of.access().states.is_disabled);
}

fn is_focused(object: Id, _: Selector) callconv(.c) objc.Bool {
    const of = VoiceOver.of(object) orelse return objc.bool_of(false);
    const at = of.seen.reading.attention() orelse return objc.bool_of(false);
    return objc.bool_of(std.meta.eql(at, of.thing));
}

fn set_focused(object: Id, _: Selector, is_wanted: objc.Bool) callconv(.c) void {
    const of = VoiceOver.of(object) orelse return;
    if (objc.is_yes(is_wanted) and of.access().states.takes_focus) of.ask(.focus, 0, 0, 0);
}

fn is_selected(object: Id, _: Selector) callconv(.c) objc.Bool {
    const of = VoiceOver.of(object) orelse return objc.bool_of(false);
    return objc.bool_of(of.access().states.is_chosen);
}

fn is_expanded(object: Id, _: Selector) callconv(.c) objc.Bool {
    const of = VoiceOver.of(object) orelse return objc.bool_of(false);
    return objc.bool_of(of.access().states.is_open);
}

fn is_modal(object: Id, _: Selector) callconv(.c) objc.Bool {
    const of = VoiceOver.of(object) orelse return objc.bool_of(false);
    return objc.bool_of(of.access().states.is_modal);
}

fn is_required(object: Id, _: Selector) callconv(.c) objc.Bool {
    const of = VoiceOver.of(object) orelse return objc.bool_of(false);
    return objc.bool_of(of.access().states.is_required);
}

fn press_it(object: Id, _: Selector) callconv(.c) objc.Bool {
    const of = VoiceOver.of(object) orelse return objc.bool_of(false);
    if (of.seen.reading.click(of.thing) == null) return objc.bool_of(false);
    of.ask(.click, 0, 0, 0);
    return objc.bool_of(true);
}

// Where it is.

fn parent_of(object: Id, _: Selector) callconv(.c) Id {
    const of = VoiceOver.of(object) orelse return null;
    const reading = &of.seen.reading;
    if (reading.parent(of.thing)) |outer| if (!std.meta.eql(outer, reading.window())) {
        return of.over.object_of(of.window, &of.seen, outer);
    };
    // The view only draws, and what is said of it is the window.
    return NSAccessibilityUnignoredAncestor(of.view() orelse return null);
}

fn children_of(object: Id, _: Selector) callconv(.c) Id {
    const of = VoiceOver.of(object) orelse return null;
    return of.over.objects_inside(of.window, &of.seen, of.thing, .all);
}

fn rows_inside(object: Id, _: Selector) callconv(.c) Id {
    const of = VoiceOver.of(object) orelse return null;
    return of.over.objects_inside(of.window, &of.seen, of.thing, .rows);
}

fn chosen_inside(object: Id, _: Selector) callconv(.c) Id {
    const of = VoiceOver.of(object) orelse return null;
    return of.over.objects_inside(of.window, &of.seen, of.thing, .chosen);
}

fn window_of(object: Id, _: Selector) callconv(.c) Id {
    const of = VoiceOver.of(object) orelse return null;
    return send(Id, of.view(), "window", .{});
}

const nowhere: objc.Rect = .{
    .origin = .{ .x = 0, .y = 0 },
    .size = .{ .width = 0, .height = 0 },
};

fn frame_of(object: Id, _: Selector) callconv(.c) objc.Rect {
    const of = VoiceOver.of(object) orelse return nowhere;
    return of.on_screen(of.seen.reading.bounds(of.thing));
}

fn index_of(object: Id, _: Selector) callconv(.c) isize {
    const of = VoiceOver.of(object) orelse return 0;
    return if (of.access().row) |row| row.index else 0;
}

/// A Mac counts from zero.
fn level_of(object: Id, _: Selector) callconv(.c) isize {
    const of = VoiceOver.of(object) orelse return 0;
    return of.access().level -| 1;
}

fn row_count(object: Id, _: Selector) callconv(.c) isize {
    const of = VoiceOver.of(object) orelse return 0;
    return if (of.access().cells) |cells| cells.rows else 0;
}

fn column_count(object: Id, _: Selector) callconv(.c) isize {
    const of = VoiceOver.of(object) orelse return 0;
    return if (of.access().cells) |cells| cells.columns else 0;
}

const no_range: Range = .{ .location = 0, .length = 0 };

fn row_range(object: Id, _: Selector) callconv(.c) Range {
    const of = VoiceOver.of(object) orelse return no_range;
    return .{ .location = (of.access().cell orelse return no_range).row, .length = 1 };
}

fn column_range(object: Id, _: Selector) callconv(.c) Range {
    const of = VoiceOver.of(object) orelse return no_range;
    return .{ .location = (of.access().cell orelse return no_range).column, .length = 1 };
}

fn orientation_of(object: Id, _: Selector) callconv(.c) isize {
    const unknown = 0;
    const of = VoiceOver.of(object) orelse return unknown;
    return switch (of.access().orientation orelse return unknown) {
        .vertical => 1,
        .horizontal => 2,
    };
}

// What it is worth.

fn value_of(object: Id, _: Selector) callconv(.c) Id {
    const of = VoiceOver.of(object) orelse return null;
    const reading = &of.seen.reading;
    const access = of.access();
    var room: [text_max]u8 = undefined;
    if (of.written()) |written| return text_of(written.bytes);
    if (access.value) |value| return number_of(value.now);
    return switch (access.role) {
        .label => text_of(reading.name(of.thing, &room)),
        .combo_box => text_or_nothing(reading.texts(of.thing, &room)),
        .check_box, .switch_, .radio_button, .menu_item_check => {
            if (access.states.is_mixed) return number_of(2);
            return number_of(@floatFromInt(@intFromBool(access.states.is_checked)));
        },
        .tab => number_of(@floatFromInt(@intFromBool(access.states.is_chosen))),
        else => null,
    };
}

fn set_value(object: Id, _: Selector, wanted: Id) callconv(.c) void {
    const of = VoiceOver.of(object) orelse return;
    const value = of.access().value orelse return;
    if (value.on_set == null) return;
    const is_number = send(objc.Bool, wanted, "isKindOfClass:", .{objc.class("NSNumber")});
    if (!objc.is_yes(is_number)) return;
    of.ask(.value, 0, 0, @floatCast(send(f64, wanted, "doubleValue", .{})));
}

fn value_text(object: Id, _: Selector) callconv(.c) Id {
    const of = VoiceOver.of(object) orelse return null;
    return text_or_nothing((of.access().value orelse return null).text);
}

fn hint_of(object: Id, _: Selector) callconv(.c) Id {
    const of = VoiceOver.of(object) orelse return null;
    return text_or_nothing(of.seen.reading.hint(of.thing));
}

fn value_min(object: Id, _: Selector) callconv(.c) Id {
    const of = VoiceOver.of(object) orelse return null;
    return number_of((of.access().value orelse return null).min);
}

fn value_max(object: Id, _: Selector) callconv(.c) Id {
    const of = VoiceOver.of(object) orelse return null;
    return number_of((of.access().value orelse return null).max);
}

fn increment(object: Id, _: Selector) callconv(.c) objc.Bool {
    return objc.bool_of(step_by(object, 1));
}

fn decrement(object: Id, _: Selector) callconv(.c) objc.Bool {
    return objc.bool_of(step_by(object, -1));
}

fn step_by(object: Id, direction: f32) bool {
    const of = VoiceOver.of(object) orelse return false;
    const value = of.access().value orelse return false;
    if (value.on_set == null) return false;
    const step = if (value.step > 0) value.step else (value.max - value.min) / steps_of_all;
    of.ask(.value, 0, 0, value.now + direction * step);
    return true;
}

// What is written in it.

fn character_count(object: Id, _: Selector) callconv(.c) isize {
    const of = VoiceOver.of(object) orelse return 0;
    return @intCast(units_of((of.written() orelse return 0).bytes));
}

fn whole_range(object: Id, _: Selector) callconv(.c) Range {
    const of = VoiceOver.of(object) orelse return no_range;
    return .{ .location = 0, .length = units_of((of.written() orelse return no_range).bytes) };
}

fn selected_text(object: Id, _: Selector) callconv(.c) Id {
    const of = VoiceOver.of(object) orelse return null;
    const written = of.written() orelse return null;
    const selection = selection_of(&written) orelse return null;
    return text_of(written.bytes[selection[0]..selection[1]]);
}

fn selected_range(object: Id, _: Selector) callconv(.c) Range {
    const of = VoiceOver.of(object) orelse return no_range;
    const written = of.written() orelse return no_range;
    const selection = selection_of(&written) orelse return no_range;
    return range_of(written.bytes, selection[0], selection[1]);
}

fn set_selected_range(object: Id, _: Selector, range: Range) callconv(.c) void {
    const of = VoiceOver.of(object) orelse return;
    const written = of.written() orelse return;
    if (of.seen.reading.pointed(of.thing) == null) return;
    const bytes = bytes_in(written.bytes, range);
    of.ask(if (bytes.start == bytes.end) .caret else .select, bytes.start, bytes.end, 0);
}

fn range_of(bytes: []const u8, start: u32, end: u32) Range {
    const first = units_of(bytes[0..start]);
    return .{ .location = first, .length = units_of(bytes[0..end]) - first };
}

fn bytes_in(bytes: []const u8, range: Range) field_text.Range {
    const start: u32 = @intCast(byte_at_unit(bytes, range.location));
    const size: u32 = @intCast(byte_at_unit(bytes[start..], range.length));
    return .{ .start = start, .end = start + size };
}

fn string_for_range(object: Id, _: Selector, range: Range) callconv(.c) Id {
    const of = VoiceOver.of(object) orelse return null;
    const written = of.written() orelse return null;
    const bytes = bytes_in(written.bytes, range);
    return text_of(written.bytes[bytes.start..bytes.end]);
}

/// The rows of a field, from the first one.
const Rows = struct {
    reading: *const core.Reading,
    thing: core.Thing,
    size: u32,
    at: u32 = 0,
    is_over: bool = false,

    fn next(lines: *Rows) ?field_text.Range {
        if (lines.is_over) return null;
        // An empty field shows a hint, and that is not written in it.
        const row: field_text.Range = if (lines.size == 0) .{ .start = 0, .end = 0 } else found: {
            const seen = lines.reading.row_at(lines.thing, lines.at);
            break :found .{ .start = seen.start, .end = seen.end };
        };
        lines.is_over = row.end <= lines.at or row.end >= lines.size;
        lines.at = row.end;
        return .{ .start = row.start, .end = @min(row.end, lines.size) };
    }
};

fn rows_of(of: *const Of, written: *const core.Written) Rows {
    return .{
        .reading = &of.seen.reading,
        .thing = of.thing,
        .size = @intCast(written.bytes.len),
    };
}

fn line_at(of: *const Of, written: *const core.Written, offset: u32) isize {
    var lines = rows_of(of, written);
    var number: isize = 0;
    while (lines.next()) |row| {
        if (offset < row.end or lines.is_over) break;
        number += 1;
    }
    return number;
}

fn caret_line(object: Id, _: Selector) callconv(.c) isize {
    const of = VoiceOver.of(object) orelse return 0;
    const written = of.written() orelse return 0;
    return line_at(&of, &written, written.caret orelse return 0);
}

fn line_for_index(object: Id, _: Selector, index: isize) callconv(.c) isize {
    const of = VoiceOver.of(object) orelse return 0;
    const written = of.written() orelse return 0;
    const offset = byte_at_unit(written.bytes, @intCast(@max(0, index)));
    return line_at(&of, &written, @intCast(offset));
}

fn range_for_line(object: Id, _: Selector, line: isize) callconv(.c) Range {
    const of = VoiceOver.of(object) orelse return no_range;
    const written = of.written() orelse return no_range;
    var lines = rows_of(&of, &written);
    var number: isize = 0;
    while (lines.next()) |row| : (number += 1) {
        if (number == line) return range_of(written.bytes, row.start, row.end);
    }
    return no_range;
}

fn range_for_index(object: Id, _: Selector, index: isize) callconv(.c) Range {
    const of = VoiceOver.of(object) orelse return no_range;
    const bytes = (of.written() orelse return no_range).bytes;
    return letter_at(bytes, @intCast(byte_at_unit(bytes, @intCast(@max(0, index)))));
}

fn range_at(object: Id, _: Selector, on_screen: objc.Point) callconv(.c) Range {
    const of = VoiceOver.of(object) orelse return no_range;
    const written = of.written() orelse return no_range;
    const nobody: Id = null;
    const window = send(Id, of.view(), "window", .{});
    var point = on_screen;
    if (window != null) {
        point = send(objc.Point, window, "convertPointFromScreen:", .{point});
        point = send(objc.Point, of.view(), "convertPoint:fromView:", .{ point, nobody });
    }
    const reading = &of.seen.reading;
    const offset = reading.offset_at(of.thing, @floatCast(point.x), @floatCast(point.y));
    return letter_at(written.bytes, @min(offset, @as(u32, @intCast(written.bytes.len))));
}

fn letter_at(bytes: []const u8, offset: u32) Range {
    var letters: stdx.Letters = .{ .bytes = bytes, .at = offset };
    _ = letters.next();
    return range_of(bytes, offset, letters.at);
}

fn frame_for_range(object: Id, _: Selector, range: Range) callconv(.c) objc.Rect {
    const of = VoiceOver.of(object) orelse return nowhere;
    const written = of.written() orelse return nowhere;
    const reading = &of.seen.reading;
    const bytes = bytes_in(written.bytes, range);
    const first = reading.caret_box(of.thing, bytes.start);
    const last = reading.caret_box(of.thing, bytes.end);
    const field = reading.bounds(of.thing);
    const is_one_row = last.y == first.y;
    return of.on_screen(.{
        .x = if (is_one_row) @min(first.x, last.x) else field.x,
        .y = first.y,
        .width = if (is_one_row) @abs(last.x - first.x) else field.width,
        .height = last.y + last.height - first.y,
    });
}
