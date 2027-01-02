//! What an element does with the keyboard, and who has the focus (ADR 0020).
//!
//! Each frame has a list of the elements that say something about keys, in the order in which they
//! are described. The focus is only on one of the list that the user is looking at.

const std = @import("std");
const scene = @import("scene");
const stdx = @import("stdx");
const Action = @import("shortcuts.zig").Action;
const Function = @import("handler.zig").Function;
const Handler = @import("handler.zig").Handler;
const HandlerOf = @import("handler.zig").HandlerOf;
const assert = stdx.assert;

pub const none = std.math.maxInt(u32);

/// For the field `keys` of an element.
pub const Keys = struct {
    /// Tab and a click can give it the focus. Then the element needs a `key` of its own.
    takes_focus: bool = false,
    /// Only a click and `Context.focus` give it the focus, and Tab passes it by. For what has
    /// another way there, such as the rows of a list that is walked with the arrows.
    skips_tab: bool = false,
    /// Tab goes from the lowest one to the highest one, and through those that are the same in the
    /// order in which they are described.
    tab_index: i16 = 0,
    /// Tab goes through all that is inside before it goes on. The `tab_index` of what is inside
    /// only counts there, and the one of the element says when Tab comes in.
    groups_tabs: bool = false,
    /// While it is there, only the element and what is inside it take input: the pointer, the
    /// wheel, the keys and the shortcuts of the rest of the window do nothing, and a screen reader
    /// does not come to it. The focus goes in when it appears, and goes back to where it was when
    /// it is gone. For a dialog. Of several, the one that is painted last counts, up to
    /// `modals_max` one over the other. The element needs a `key` of its own.
    is_modal: bool = false,
    /// Of what is modal: hears a click anywhere out of it, which does nothing else.
    on_click_outside: ?Handler = null,
    /// The app does not want it any more and only shows how it goes away, with an `opacity` or a
    /// height that a `Transition` gives. From this moment on, neither the element nor what is in it
    /// is there for the pointer, the focus or a screen reader, and what is behind it is. Who holds
    /// a key or a drag that began before still hears its end. The app takes the element out when it
    /// is done. The element needs a `key` of its own.
    is_leaving: bool = false,
    /// Its view is described again when the layout gives it another size, and reads that size
    /// with `Context.size_of`. Also once the element is gone, and then there is no size. For what
    /// lays itself out by its size, such as a chart. That size must not depend on what the view
    /// describes inside it, nor whether the element is there on its size, or it would never rest.
    measures_size: bool = false,
    /// Gets what is written while the element has the focus: a function that takes a `Typed`.
    on_text: ?HandlerOf(Typed) = null,
    /// Then `on_text` runs once for all that is written at once, which may be much with an input
    /// method, and it is in `context.told()`. Its `Typed` has only the start.
    takes_whole: bool = false,
    /// Gets the press and the drag of the left button over the text of the element: a function that
    /// takes a `Pointed`.
    on_point: ?HandlerOf(Pointed) = null,
    /// Hears each key that goes down, that is held and that goes up while the focus is on the
    /// element, or on something inside it that does not hear them: a function that takes a
    /// `Struck`. For a game or a terminal. It only hears: the key does what it does anyway. The
    /// element needs a `key` of its own.
    on_key: ?HandlerOf(Struck) = null,
    /// Gets some actions while the focus is on the element or inside it.
    answers: ?Answers = null,
    /// What is written here is never recorded, only how long it is. For a password.
    is_private: bool = false,
    /// Gets the press of the left button over the element, each move while it is held, also far
    /// from it, and letting it go: a function that takes a `Dragged`. For a slider. When nobody
    /// will say that the button went up, as when the desktop takes a finger for something of its
    /// own, it hears a `cancel` instead. Once it moved away it is no click, neither of the element
    /// nor of what is around it, but a press that stays where it was still is one. It also hears
    /// what happens over something inside it, unless that hears a drag too, takes the focus or is
    /// a text that is pointed at. The element needs a `key` of its own.
    on_drag: ?HandlerOf(Dragged) = null,
    /// Gets the press of any button but the left one over the element, or over something inside it
    /// that does not hear them: a function that takes a `Pressed`. For a menu that opens where the
    /// right button was pressed. The element needs a `key` of its own, and paints nothing for it.
    on_other_press: ?HandlerOf(Pressed) = null,
    /// Which buttons `on_other_press` gets. The others go on to what is around the element.
    presses: Presses = .{},
    /// Gets each step of two fingers that open or close on a touchpad while the pointer is over the
    /// element, or over something inside it that does not hear them: a function that takes a
    /// `Pinched`. To make something larger. The element needs a `key` of its own.
    on_pinch: ?HandlerOf(Pinched) = null,
    /// Gets two fingers that slide to a side over a touchpad while the pointer is over the element,
    /// or over something inside it that does not hear them: a function that takes a `Swiped`. For
    /// what opens from a side and follows the fingers. What scrolls that way inside the element
    /// goes first if it can move when they begin, and up and down scrolls as always. Only Wayland
    /// and a Mac say when the fingers go up, so what it does needs another way too. The element
    /// needs a `key` of its own.
    on_swipe: ?HandlerOf(Swiped) = null,
    /// Gets how hard the trackpad is pressed while the pointer is over the element, or over
    /// something inside it that does not hear it: a function that takes a `Pushed`. Only a Mac says
    /// it, so what it does needs another way too. After a press that got to `deep`, letting go is
    /// no click. The element needs a `key` of its own.
    on_push: ?HandlerOf(Pushed) = null,
    /// Gets the wheel, and two fingers that slide on a touchpad, over the element or over something
    /// inside it that does not take them: a function that takes a `Wheeled`. What scrolls inside
    /// the element goes first while it can move, and nothing around the element does. For a map.
    /// The element needs a `key` of its own.
    on_wheel: ?HandlerOf(Wheeled) = null,
    /// What has to be held for `on_wheel`, and nothing else. With another key the wheel scrolls as
    /// if nobody heard it, and with this one nothing scrolls, neither inside nor around: ctrl for a
    /// page that is made larger. Null for whatever is held, which `Context.modifiers` says.
    wheel_modifiers: ?stdx.Modifiers = .{},
    /// Hears each move of the pointer over the element, or over something inside it that does not
    /// hear them: a function that takes a `Moved`. For a line that follows the pointer over a
    /// chart. `on_inside` says when it left. The element needs a `key` of its own.
    on_move: ?HandlerOf(Moved) = null,
    /// Hears that the pointer came over the element, or over something inside it that does not hear
    /// it, and that it went away or pressed a button: a function that takes a `Hovered`. The
    /// element needs a `key` of its own.
    on_hover: ?HandlerOf(Hovered) = null,
    /// Hears that the pointer came inside the element, also when something in it hears that too,
    /// and that it left: a function that takes a `Hovered`. A press changes nothing. For what is
    /// only while the pointer is inside, such as the buttons of a row. At most `insides_max` around
    /// one point hear it, the closest ones. The element needs a `key` of its own.
    on_inside: ?HandlerOf(Hovered) = null,
    /// Gets what is let go over the element, or over something inside it that takes none, when it
    /// was dragged from another program: with `context.told_paths()` for files, and with
    /// `context.told()` for a text. The element needs a `key` of its own.
    on_drop: ?Handler = null,
    /// What `on_drop` takes.
    drops: stdx.DropKind = .files,
    /// Hears that something that `on_drop` takes came over the element, and that it went away or
    /// was let go: a function that takes a `Hovered`, as with `on_hover`.
    on_drop_over: ?HandlerOf(Hovered) = null,
    /// Runs when the left button goes down over the element, or over something inside it, and then
    /// moves away while it is held. It may call `context.start_drag`, and it is no click any more.
    /// What is written in, or dragged inside of the element, goes first. The element needs a `key`
    /// of its own.
    on_drag_out: ?Handler = null,
    /// The window follows the pointer when it is pulled from here, a double press maximizes it and
    /// the right button opens the menu of the desktop. For a title bar. What is clicked, written in
    /// or dragged inside of it goes first. The element needs a `key` of its own.
    moves_window: bool = false,

    /// What the pointer does over an element is looked for by its key when it happens.
    pub fn needs_key(keys: *const Keys) bool {
        return keys.takes_focus or keys.hears_pointer() or keys.is_leaving or
            keys.on_drag != null or keys.on_point != null or keys.on_key != null;
    }

    /// Whether it has to be found under the pointer, also when it paints nothing.
    pub fn hears_pointer(keys: *const Keys) bool {
        return keys.is_modal or keys.on_other_press != null or keys.on_hover != null or
            keys.on_inside != null or keys.moves_window or keys.on_drop != null or
            keys.on_drag_out != null or keys.on_pinch != null or keys.on_wheel != null or
            keys.on_move != null or keys.on_push != null or keys.on_swipe != null;
    }
};

/// How many elements around one point hear `on_inside`.
pub const insides_max = 8;

pub const Presses = packed struct(u8) {
    right: bool = true,
    middle: bool = true,
    back: bool = true,
    forward: bool = true,
    other: bool = true,
    _: u3 = 0,

    pub fn only(button: Pressed.Button) Presses {
        return @bitCast(@as(u8, 1) << @intCast(@backingInt(button)));
    }

    pub fn has(presses: Presses, button: Pressed.Button) bool {
        return @as(u8, @bitCast(presses)) & @as(u8, @bitCast(only(button))) != 0;
    }
};

/// The pointer came over an element, or went away.
pub const Hovered = packed struct(u64) {
    /// What the app said with `on_hover`, to tell its elements apart.
    tag: u32,
    is_over: bool,
    _: u31 = 0,
};

/// A button other than the left one, and where the pointer was, from the corner of the element.
pub const Pressed = packed struct(u64) {
    /// In parts of a point, `parts` in each.
    x: i24,
    y: i24,
    button: Button,
    _: u8 = 0,

    const parts = 64;

    /// `back` and `forward` are those at the side of a mouse.
    pub const Button = enum(u8) { right, middle, back, forward, other };

    pub fn of(box: scene.Rect, x: f32, y: f32, button: Button) Pressed {
        return .{ .x = whole(x - box.x), .y = whole(y - box.y), .button = button };
    }

    pub fn x_points(pressed: Pressed) f32 {
        return @as(f32, @floatFromInt(pressed.x)) / parts;
    }

    pub fn y_points(pressed: Pressed) f32 {
        return @as(f32, @floatFromInt(pressed.y)) / parts;
    }

    /// Far away is as good as the edge of what a window can have.
    fn whole(distance: f32) i24 {
        const far = std.math.maxInt(i24);
        return @intFromFloat(@round(std.math.clamp(distance * parts, -far, far)));
    }
};

/// How much further apart two fingers are since the step before, and where the pointer is, as a
/// part of the width and of the height of the element.
pub const Pinched = packed struct(u64) {
    /// Of the size: 1 is the same and 2 is twice as large. Whoever keeps a size multiplies it.
    scale: f32,
    x: u15,
    y: u15,
    what: What,

    const whole = part_max;

    pub const What = enum(u2) { begin, change, end, cancel };

    pub fn of(box: scene.Rect, x: f32, y: f32, what: What, scale: f32) Pinched {
        return .{
            .scale = scale,
            .x = part_inside(x - box.x, box.width),
            .y = part_inside(y - box.y, box.height),
            .what = what,
        };
    }

    pub fn fraction_x(pinched: Pinched) f32 {
        return @as(f32, @floatFromInt(pinched.x)) / whole;
    }

    pub fn fraction_y(pinched: Pinched) f32 {
        return @as(f32, @floatFromInt(pinched.y)) / whole;
    }
};

/// How far two fingers went to a side, which goes on until they go up.
pub const Swiped = packed struct(u64) {
    /// In points since they came down. Positive is to the right, as what is under them would go.
    x: f32,
    /// How fast they go, in points each second. At the end, how fast they let it go: 0 for who
    /// stopped before.
    speed: f16,
    what: What,
    _: u14 = 0,

    /// Who hears `begin` hears one `end` or `cancel`. After a `cancel` nothing that it did is
    /// meant.
    pub const What = enum(u2) { begin, change, end, cancel };

    pub fn of(x: f32, speed: f32, what: What) Swiped {
        const fast = std.math.floatMax(f16);
        return .{ .x = x, .speed = @floatCast(std.math.clamp(speed, -fast, fast)), .what = what };
    }
};

/// How hard a trackpad is pressed, and where the pointer is, as a part of the width and of the
/// height of the element.
pub const Pushed = packed struct(u64) {
    /// Inside of that depth, from 0 to 1.
    amount: f32,
    x: u15,
    y: u15,
    depth: Depth,

    /// `click` is what a normal press gets to, and `deep` is the second click below it.
    pub const Depth = enum(u2) { none, click, deep };

    pub fn of(box: scene.Rect, x: f32, y: f32, depth: Depth, amount: f32) Pushed {
        return .{
            .amount = amount,
            .x = part_inside(x - box.x, box.width),
            .y = part_inside(y - box.y, box.height),
            .depth = depth,
        };
    }

    pub fn fraction_x(pushed: Pushed) f32 {
        return @as(f32, @floatFromInt(pushed.x)) / part_max;
    }

    pub fn fraction_y(pushed: Pushed) f32 {
        return @as(f32, @floatFromInt(pushed.y)) / part_max;
    }
};

const part_max = std.math.maxInt(u15);

fn part_inside(distance: f32, length: f32) u15 {
    if (!(length > 0)) return 0;
    return @intFromFloat(@round(std.math.clamp(distance / length, 0, 1) * part_max));
}

/// A key that went down, that is held or that went up. Who hears it go down hears the rest of it
/// too, wherever the focus goes, and hears it go up when the window loses the focus.
pub const Struck = packed struct(u64) {
    /// The one that a shortcut compares. Zero for a key that has none, such as shift alone.
    symbol: stdx.Symbol,
    /// Its place on the keyboard, whatever letter it has there: a number of the kernel of Linux,
    /// also on a Mac. The four keys at W, A, S and D are 17, 30, 31 and 32 with any layout.
    place: u16,
    /// Those held now.
    modifiers: stdx.Modifiers,
    what: What,
    _: u6 = 0,

    pub const What = enum(u2) { press, repeat, release };

    /// Whether it is this key, with the name that it has in a shortcut: "w", "left", "space".
    pub fn is(struck: Struck, comptime name: []const u8) bool {
        const stroke = comptime stdx.Stroke.parse(name) catch
            @compileError("no key is called \"" ++ name ++ "\"");
        comptime assert(stroke.modifiers == stdx.Modifiers{});
        return struck.symbol == stroke.symbol;
    }
};

/// How far the wheel went, and where the pointer is, as a part of the width and of the height of
/// the element.
pub const Wheeled = packed struct(u64) {
    /// In points. Positive is to the right and down, as what scrolls would go.
    x: f16,
    y: f16,
    at_x: u16,
    at_y: u16,

    pub fn of(box: scene.Rect, x: f32, y: f32, distance: [2]f32) Wheeled {
        return .{
            .x = near(distance[0]),
            .y = near(distance[1]),
            .at_x = part_of(x - box.x, box.width),
            .at_y = part_of(y - box.y, box.height),
        };
    }

    pub fn fraction_x(wheeled: Wheeled) f32 {
        return @as(f32, @floatFromInt(wheeled.at_x)) / std.math.maxInt(u16);
    }

    pub fn fraction_y(wheeled: Wheeled) f32 {
        return @as(f32, @floatFromInt(wheeled.at_y)) / std.math.maxInt(u16);
    }

    /// Never infinite: nobody goes further at once.
    fn near(distance: f32) f16 {
        const far = std.math.floatMax(f16);
        return @floatCast(std.math.clamp(distance, -far, far));
    }
};

/// Where the pointer is, as a part of the width and of the height of the element.
pub const Moved = packed struct(u64) {
    x: u16,
    y: u16,
    _: u32 = 0,

    pub fn of(box: scene.Rect, x: f32, y: f32) Moved {
        return .{ .x = part_of(x - box.x, box.width), .y = part_of(y - box.y, box.height) };
    }

    pub fn fraction_x(moved: Moved) f32 {
        return @as(f32, @floatFromInt(moved.x)) / std.math.maxInt(u16);
    }

    pub fn fraction_y(moved: Moved) f32 {
        return @as(f32, @floatFromInt(moved.y)) / std.math.maxInt(u16);
    }
};

/// From 0 to the largest one. Outside of the element it is the nearest edge.
fn part_of(distance: f32, length: f32) u16 {
    if (!(length > 0)) return 0;
    const fraction = std.math.clamp(distance / length, 0, 1);
    return @intFromFloat(@round(fraction * std.math.maxInt(u16)));
}

/// Where the pointer is, as a part of the width and of the height of the element, and what the
/// button did. Outside of the element it is still a part from 0 to 1, of the nearest edge.
pub const Dragged = packed struct(u64) {
    /// From 0 at the left to `whole` at the right.
    x: u16,
    /// From 0 at the top to `whole` at the bottom.
    y: u16,
    what: What,
    _: u24 = 0,

    pub const whole = std.math.maxInt(u16);

    /// Every press ends with one of the last two. `cancel` is told where it was last.
    pub const What = enum(u8) { press, drag, release, cancel };

    pub fn of(box: scene.Rect, x: f32, y: f32, what: What) Dragged {
        const at: Moved = .of(box, x, y);
        return .{ .x = at.x, .y = at.y, .what = what };
    }

    pub fn fraction_x(dragged: Dragged) f32 {
        return @as(f32, @floatFromInt(dragged.x)) / whole;
    }

    pub fn fraction_y(dragged: Dragged) f32 {
        return @as(f32, @floatFromInt(dragged.y)) / whole;
    }
};

/// A place between two letters of a text, and what the button did there.
pub const Pointed = packed struct(u64) {
    /// In bytes from the start of the text.
    offset: u32,
    what: What,
    /// With shift, what is selected grows up to here.
    extends: bool,
    /// What the app said with `context.on_point`, to tell its texts apart.
    tag: u28 = 0,

    pub const What = enum(u3) { press, double_press, triple_press, drag };

    /// Ready to run, with the tag that the handler has.
    pub fn told_to(pointed: Pointed, handler: HandlerOf(Pointed)) Handler {
        const said: Pointed = @bitCast(handler.argument);
        var whole = pointed;
        whole.tag = said.tag;
        return handler.with(whole);
    }
};

/// Some actions of one enum, for one function that takes the action.
pub const Answers = struct {
    group: u64,
    /// One bit for each value of the enum.
    actions: u64,
    handler: Handler,
};

/// Some whole characters, as an argument of a handler. A longer text comes in several calls, but
/// for `Keys.takes_whole`.
pub const Typed = packed struct(u64) {
    bytes: u56,
    size: u8,

    pub const size_max = 7;
    /// For `Keys.takes_whole`, what an input method wrote. It is a step of its own, however short,
    /// and is only in `Context.told`.
    pub const by_input_method: Typed = .{ .bytes = 0, .size = 0 };

    pub fn of(text: []const u8) Typed {
        assert(text.len > 0);
        assert(text.len <= size_max);
        var bytes: [size_max]u8 = @splat(0);
        @memcpy(bytes[0..text.len], text);
        return .{ .bytes = std.mem.readInt(u56, &bytes, .little), .size = @intCast(text.len) };
    }

    /// The text stays in `storage`.
    pub fn slice(typed: Typed, storage: *[size_max]u8) []const u8 {
        std.mem.writeInt(u56, storage, typed.bytes, .little);
        // It may come from a recording.
        return storage[0..@min(typed.size, size_max)];
    }

    /// How much of a text goes in the next call: no character is cut.
    pub fn fitting(text: []const u8) u32 {
        if (text.len <= size_max) return @intCast(text.len);
        var size: u32 = size_max;
        while (size > 1 and text[size] & 0xc0 == 0x80) size -= 1;
        return size;
    }
};

/// Names an element that has a key, also after a list changes its order.
pub const ElementId = struct { view: stdx.Handle, key: u64 };

/// One element of the list of a frame.
pub const Stop = struct {
    id: ElementId,
    /// Where it was in the tree when it was painted. Something else may be there now.
    node: u32,
    /// Where the tree had what it says of keys, which is how an area of the same frame names it.
    keyed_slot: u32,
    /// The closest one around it in the same list, or `none`.
    outer: u32,
    takes_focus: bool,
    skips_tab: bool,
    groups_tabs: bool,
    is_modal: bool,
    is_leaving: bool,
    /// It is leaving, or something around it is. `part_from_modal` writes it.
    is_gone: bool = false,
    /// Gone, or out of what is modal, so nothing comes to it. `part_from_modal` writes it.
    is_behind: bool = false,
    tab_index: i16,
    is_private: bool,
    on_text: ?HandlerOf(Typed),
    takes_whole: bool,
    group: u64,
    actions: u64,
    on_action: Target,
    /// What a click on the element itself runs, and not on something inside of it.
    on_click: ?Handler,

    /// A handler without its argument, which the key gives.
    const Target = struct {
        function: Function,
        entity: stdx.Handle,

        fn of(handler: Handler) Target {
            return .{ .function = handler.function, .entity = handler.entity };
        }

        fn with(target: Target, argument: u64) Handler {
            return .{
                .function = target.function,
                .entity = target.entity,
                .argument = argument,
            };
        }
    };

    /// Where it is in the tree, and which one of the list is around it.
    pub const Place = struct { node: u32, keyed_slot: u32, outer: u32 };

    /// In its place in the list, where it stays.
    pub fn write(
        stop: *Stop,
        id: ElementId,
        place: Place,
        keys: *const Keys,
        on_click: ?Handler,
    ) void {
        const answers = keys.answers orelse Answers{
            .group = 0,
            .actions = 0,
            .handler = .{
                .function = @fromBackingInt(0),
                .entity = .{ .index = 0, .generation = 0 },
            },
        };
        stop.* = .{
            .id = id,
            .node = place.node,
            .keyed_slot = place.keyed_slot,
            .outer = place.outer,
            .takes_focus = keys.takes_focus,
            .skips_tab = keys.skips_tab,
            .groups_tabs = keys.groups_tabs,
            .is_modal = keys.is_modal,
            .is_leaving = keys.is_leaving,
            .tab_index = keys.tab_index,
            .is_private = keys.is_private,
            .on_text = keys.on_text,
            .takes_whole = keys.takes_whole,
            .group = answers.group,
            .actions = answers.actions,
            .on_action = .of(answers.handler),
            .on_click = on_click,
        };
    }

    /// Whether two elements say the same here, whatever else they hear. It asks for all that `of`
    /// takes from `Keys`.
    pub fn are_same(one: *const Keys, other: *const Keys) bool {
        inline for (.{
            "takes_focus", "skips_tab", "groups_tabs", "is_modal",
            "is_leaving",  "tab_index", "is_private",  "takes_whole",
            "on_text",     "answers",
        }) |name| if (!std.meta.eql(@field(one, name), @field(other, name))) return false;
        return true;
    }

    fn answers_to(stop: *const Stop, action: Action) bool {
        if (stop.actions == 0 or stop.group != action.group) return false;
        return stop.actions >> @intCast(action.value) & 1 != 0;
    }
};

/// The one that is over the others, or `none` when nothing is modal.
pub fn modal_in(stops: []const Stop) u32 {
    var index = stops.len;
    while (index > 0) {
        index -= 1;
        if (stops[index].is_modal and !leaves(stops, @intCast(index))) return @intCast(index);
    }
    return none;
}

/// Whether it or something around it is leaving.
fn leaves(stops: []const Stop, index: u32) bool {
    var at = index;
    while (at != none) : (at = stops[at].outer) if (stops[at].is_leaving) return true;
    return false;
}

/// Says which ones are out of what is modal, and which ones are leaving.
pub fn part_from_modal(stops: []Stop) void {
    const modal = modal_in(stops);
    for (stops, 0..) |*stop, index| {
        // Those around come before in the list, so they are known already.
        assert(stop.outer == none or stop.outer < index);
        const is_out = stop.outer == none or stops[stop.outer].is_behind;
        stop.is_gone = stop.is_leaving or (stop.outer != none and stops[stop.outer].is_gone);
        stop.is_behind = stop.is_gone or (modal != none and index != modal and is_out);
    }
}

/// How many modal elements may be one over the other. With more, the focus does not go back to
/// where it was before the last ones.
pub const modals_max = 4;

/// How many elements around the focus are remembered, to go to one of them if it disappears.
const trail_max = 16;

pub const Focus = struct {
    current: ?ElementId = null,
    /// Where it was in the last list that it was put in, which is the first place to look for it.
    place: u32 = 0,
    /// Those around it that can also have it, from the closest one outwards.
    trail: [trail_max]ElementId = undefined,
    trail_count: u32 = 0,
    /// Those that can have it before and after it, as they are described. When it goes away and
    /// nobody around it can have it, Tab goes on from there.
    near: [2]?ElementId = @splat(null),
    /// Somebody asked for it and no frame had it yet.
    wanted: ?ElementId = null,
    /// What is modal, the last one over the others, and who had the focus before each one.
    modals: [modals_max]struct { modal: ElementId, before: ?Held } = undefined,
    modals_count: u32 = 0,

    /// Who had it, and those around it, because a dialog may take it away.
    const Held = struct {
        id: ElementId,
        trail: [trail_max]ElementId,
        trail_count: u32,

        /// The one that had it, or the closest one around it that is left.
        fn find_in(before: *const Held, stops: []const Stop) ?u32 {
            if (find(stops, before.id)) |index| return index;
            for (before.trail[0..before.trail_count]) |id| {
                if (find(stops, id)) |index| return index;
            }
            return null;
        }
    };

    fn held(focus: *const Focus) ?Held {
        const id = focus.current orelse return null;
        return .{ .id = id, .trail = focus.trail, .trail_count = focus.trail_count };
    }

    /// A frame with this list is now on the screen. `has_wanted` says that it was described after
    /// `ask`, so if what was asked for is not here, it does not exist.
    pub fn settle(focus: *Focus, stops: []const Stop, has_wanted: bool) void {
        const returns_to = focus.settle_modals(stops);
        focus.settle_wanted(stops, has_wanted);
        // Somebody may have asked for another one, which is not here yet.
        if (focus.wanted != null or modal_in(stops) == none and returns_to == null) return;
        if (focus.current != null) return;
        if (returns_to) |*before| if (before.find_in(stops)) |index| return focus.put(stops, index);
        // What is modal has the keys from the start.
        if (modal_in(stops) != none) focus.move(stops, .forward);
    }

    /// Who had the focus before what is not modal any more, if something was.
    fn settle_modals(focus: *Focus, stops: []const Stop) ?Held {
        var returns_to: ?Held = null;
        while (focus.modals_count > 0) {
            const last = focus.modals[focus.modals_count - 1];
            const is_there = for (stops) |stop| {
                if (!stop.is_modal or stop.is_gone) continue;
                if (std.meta.eql(stop.id, last.modal)) break true;
            } else false;
            if (is_there) break;
            returns_to = last.before;
            focus.modals_count -= 1;
        }
        const modal = modal_in(stops);
        if (modal == none or focus.modals_count == modals_max) return returns_to;
        const id = stops[modal].id;
        for (focus.modals[0..focus.modals_count]) |known| {
            if (std.meta.eql(known.modal, id)) return returns_to;
        }
        // One may take the place of another in the same frame.
        const before = returns_to orelse focus.held();
        focus.modals[focus.modals_count] = .{ .modal = id, .before = before };
        focus.modals_count += 1;
        return null;
    }

    fn settle_wanted(focus: *Focus, stops: []const Stop, has_wanted: bool) void {
        if (focus.wanted) |id| {
            if (find(stops, id)) |index| {
                focus.wanted = null;
                return focus.put(stops, index);
            }
            if (has_wanted) focus.wanted = null;
        }
        const current = focus.current orelse return;
        if (find(stops, current)) |index| return focus.put(stops, index);
        for (focus.trail[0..focus.trail_count]) |id| {
            if (find(stops, id)) |index| return focus.put(stops, index);
        }
        focus.current = null;
        focus.trail_count = 0;
    }

    fn put(focus: *Focus, stops: []const Stop, index: u32) void {
        assert(stops[index].takes_focus);
        focus.current = stops[index].id;
        focus.place = index;
        focus.trail_count = 0;
        focus.near = .{ stop_before(stops, index), stop_after(stops, index) };
        var outer = stops[index].outer;
        while (outer != none and focus.trail_count < trail_max) : (outer = stops[outer].outer) {
            // Those around come before in the list, so this ends.
            assert(outer < index);
            if (!stops[outer].takes_focus or stops[outer].is_behind) continue;
            focus.trail[focus.trail_count] = stops[outer].id;
            focus.trail_count += 1;
        }
    }

    /// For an element that may not be in any frame yet, such as the field of a dialog that opens.
    pub fn ask(focus: *Focus, id: ElementId) void {
        focus.wanted = id;
    }

    pub const Direction = enum { forward, backward };

    pub fn index_in(focus: *const Focus, stops: []const Stop) ?u32 {
        const id = focus.current orelse return null;
        if (focus.place < stops.len and is_it(&stops[focus.place], id)) return focus.place;
        return find(stops, id);
    }

    /// To the next one that Tab comes to, and from the last one to the first one.
    pub fn move(focus: *Focus, stops: []const Stop, direction: Direction) void {
        // From one that went away, it goes on from the one that was on the other side of it.
        const start_at = focus.current orelse switch (direction) {
            .forward => focus.near[0],
            .backward => focus.near[1],
        };
        const from = if (start_at) |id| find(stops, id) else null;
        // The closest one on that side, and the one that is furthest on the other side.
        var closest: ?u32 = null;
        var furthest: ?u32 = null;
        for (stops, 0..) |*stop, position| {
            if (!stop.takes_focus or stop.skips_tab or stop.is_behind) continue;
            const index: u32 = @intCast(position);
            if (furthest == null or goes_to(stops, index, furthest.?, direction)) furthest = index;
            const now = from orelse continue;
            if (index == now or !goes_to(stops, now, index, direction)) continue;
            if (closest == null or goes_to(stops, index, closest.?, direction)) closest = index;
        }
        // From nobody, forward starts at the first one and backward at the last one.
        const index = closest orelse furthest orelse return;
        focus.wanted = null;
        focus.put(stops, index);
    }

    /// The closest one that can have it, from this one outwards. If there is none it stays where it
    /// was: pressing a button or the background does not stop anybody from writing.
    pub fn press(focus: *Focus, stops: []const Stop, stop: u32) void {
        var index = stop;
        while (index != none) : (index = stops[index].outer) {
            if (!stops[index].takes_focus or stops[index].is_behind) continue;
            focus.wanted = null;
            return focus.put(stops, index);
        }
    }

    /// Who answers, from the focus outwards, and never out of what is modal. Without a focus that
    /// one is asked, or the window, which is the first one of the list.
    pub fn answer(focus: *const Focus, stops: []const Stop, action: Action) ?Handler {
        if (std.meta.eql(action, .nothing)) return null;
        assert(action.value < 64);
        var index = focus.start(stops);
        while (index != none) : (index = stops[index].outer) {
            const stop = &stops[index];
            if (stop.is_behind) return null;
            if (stop.answers_to(action)) return stop.on_action.with(action.value);
        }
        return null;
    }

    /// Who writes: the one with the focus and nobody else.
    pub fn write(focus: *const Focus, stops: []const Stop, typed: Typed) ?Handler {
        const index = focus.index_in(stops) orelse return null;
        const handler = stops[index].on_text orelse return null;
        return handler.with(typed);
    }

    /// Whether the one that writes wants all of a text in one call.
    pub fn takes_whole(focus: *const Focus, stops: []const Stop) bool {
        const index = focus.index_in(stops) orelse return false;
        return stops[index].on_text != null and stops[index].takes_whole;
    }

    /// The one with the focus. Without one, what is modal or the window. `none` when there is
    /// nobody.
    pub fn start(focus: *const Focus, stops: []const Stop) u32 {
        if (focus.index_in(stops)) |index| return index;
        const modal = modal_in(stops);
        if (modal != none) return modal;
        return if (stops.len > 0 and stops[0].outer == none) 0 else none;
    }
};

/// Whether Tab comes to `one` before `other` when it goes in this direction.
fn goes_to(stops: []const Stop, one: u32, other: u32, direction: Focus.Direction) bool {
    return switch (direction) {
        .forward => is_before(stops, one, other),
        .backward => is_before(stops, other, one),
    };
}

/// Two in the same group go by their `tab_index`. Otherwise it is what is around them in the group
/// that has both, and a group itself goes before what is inside.
fn is_before(stops: []const Stop, one: u32, other: u32) bool {
    const depths = [2]u32{ groups_around(stops, one), groups_around(stops, other) };
    var first = one;
    var second = other;
    for (depths[1]..@max(depths[0], depths[1])) |_| first = group_of(stops, first);
    for (depths[0]..@max(depths[0], depths[1])) |_| second = group_of(stops, second);
    if (first == second) return depths[0] < depths[1];
    while (group_of(stops, first) != group_of(stops, second)) {
        first = group_of(stops, first);
        second = group_of(stops, second);
    }
    const indices = [2]i16{ stops[first].tab_index, stops[second].tab_index };
    return if (indices[0] == indices[1]) first < second else indices[0] < indices[1];
}

/// The closest one around it whose content Tab goes through at once, or `none`.
fn group_of(stops: []const Stop, index: u32) u32 {
    var outer = stops[index].outer;
    while (outer != none and !stops[outer].groups_tabs) outer = stops[outer].outer;
    return outer;
}

fn groups_around(stops: []const Stop, index: u32) u32 {
    var count: u32 = 0;
    var group = group_of(stops, index);
    while (group != none) : (group = group_of(stops, group)) count += 1;
    return count;
}

fn stop_before(stops: []const Stop, index: u32) ?ElementId {
    var left = index;
    while (left > 0) {
        left -= 1;
        if (stops[left].takes_focus and !stops[left].is_behind) return stops[left].id;
    }
    return null;
}

/// Not what is inside of it, which goes away with it.
fn stop_after(stops: []const Stop, index: u32) ?ElementId {
    for (stops[index + 1 ..]) |*stop| {
        if (!stop.takes_focus or stop.is_behind) continue;
        var outer = stop.outer;
        // Those around come before in the list, so this ends.
        while (outer != none and outer > index) outer = stops[outer].outer;
        if (outer != index) return stop.id;
    }
    return null;
}

/// Only among those that can have the focus. There are few, and nobody asks in a loop.
fn find(stops: []const Stop, id: ElementId) ?u32 {
    for (stops, 0..) |*stop, index| if (is_it(stop, id)) return @intCast(index);
    return null;
}

fn is_it(stop: *const Stop, id: ElementId) bool {
    return stop.takes_focus and !stop.is_behind and std.meta.eql(stop.id, id);
}

const expect_equal = std.testing.expectEqual;
const view: stdx.Handle = .{ .index = 1, .generation = 1 };
const Sample = enum { open, close };

fn id_of(key: u64) ElementId {
    return .{ .view = view, .key = key };
}

fn stop_of(key: u64, outer: u32, keys: Keys) Stop {
    var stop: Stop = undefined;
    const place: Stop.Place = .{ .node = none, .keyed_slot = none, .outer = outer };
    stop.write(id_of(key), place, &keys, null);
    return stop;
}

fn handler_of(number: u64) Handler {
    return .{ .function = @fromBackingInt(number), .entity = view };
}

fn answers_of(number: u64, actions: u64) Answers {
    return .{
        .group = Action.of(Sample.open).group,
        .actions = actions,
        .handler = handler_of(number),
    };
}

/// A window that answers to `close`, a list inside that answers to `open`, two fields inside of the
/// list and one outside.
const window = [_]Stop{
    stop_of(1, none, .{ .answers = answers_of(10, 0b10) }),
    stop_of(2, 0, .{ .takes_focus = true, .answers = answers_of(20, 0b01) }),
    stop_of(3, 1, .{
        .takes_focus = true,
        .on_text = .{ .function = @fromBackingInt(30), .entity = view },
    }),
    stop_of(4, 1, .{ .takes_focus = true }),
    stop_of(5, 0, .{ .takes_focus = true }),
};

test "keys: who has the focus is found where it was, and also after the list changes" {
    const one = stop_of(1, none, .{ .takes_focus = true });
    const other = stop_of(2, none, .{ .takes_focus = true });
    var focus: Focus = .{};
    focus.ask(id_of(2));
    focus.settle(&.{ one, other }, true);
    try expect_equal(1, focus.index_in(&.{ one, other }));
    try expect_equal(0, focus.index_in(&.{ other, one }));
    try expect_equal(0, focus.index_in(&.{other}));
    try expect_equal(null, focus.index_in(&.{ one, one }));
    var behind = other;
    behind.is_behind = true;
    try expect_equal(null, focus.index_in(&.{ one, behind }));
}

test "focus: tab goes around in order, in both directions" {
    var focus: Focus = .{};
    for ([_]u64{ 2, 3, 4, 5, 2 }) |key| {
        focus.move(&window, .forward);
        try expect_equal(id_of(key), focus.current.?);
    }
    for ([_]u64{ 5, 4, 3, 2 }) |key| {
        focus.move(&window, .backward);
        try expect_equal(id_of(key), focus.current.?);
    }
    var other: Focus = .{};
    other.move(&window, .backward);
    try expect_equal(id_of(5), other.current.?);
    // With nobody that can have it, nothing happens.
    var alone: Focus = .{};
    alone.move(window[0..1], .forward);
    alone.move(&.{}, .forward);
    try expect_equal(null, alone.current);
}

test "focus: tab goes by the number of each one, inside of its group" {
    const field: Keys = .{ .takes_focus = true };
    const list = [_]Stop{
        stop_of(1, none, .{}),
        // Two buttons at the end of a dialog, one of them the last one of all.
        stop_of(2, 0, .{ .takes_focus = true, .tab_index = 9 }),
        // A group that comes first, whose own number has nothing to do with those inside.
        stop_of(3, 0, .{ .groups_tabs = true, .tab_index = -1 }),
        stop_of(4, 2, .{ .takes_focus = true, .tab_index = 5 }),
        stop_of(5, 2, field),
        stop_of(6, 0, .{ .takes_focus = true, .skips_tab = true }),
        stop_of(7, 0, field),
    };
    var focus: Focus = .{};
    for ([_]u64{ 5, 4, 7, 2, 5 }) |key| {
        focus.move(&list, .forward);
        try expect_equal(id_of(key), focus.current.?);
    }
    for ([_]u64{ 2, 7, 4, 5 }) |key| {
        focus.move(&list, .backward);
        try expect_equal(id_of(key), focus.current.?);
    }
    // From one that Tab does not come to, it goes on from where that one is.
    focus.press(&list, 5);
    try expect_equal(id_of(6), focus.current.?);
    focus.move(&list, .forward);
    try expect_equal(id_of(7), focus.current.?);
}

test "focus: when its element goes away, the closest one around it has it" {
    var focus: Focus = .{};
    focus.press(&window, 3);
    try expect_equal(id_of(4), focus.current.?);
    focus.settle(window[0..3], true);
    try expect_equal(id_of(2), focus.current.?);
    focus.settle(window[0..1], true);
    try expect_equal(null, focus.current);
    // It does not come back by itself.
    focus.settle(&window, true);
    try expect_equal(null, focus.current);
}

test "focus: it follows its element when the order changes" {
    var focus: Focus = .{};
    focus.press(&window, 4);
    const other = [_]Stop{
        stop_of(5, none, .{ .takes_focus = true }),
        stop_of(2, none, .{ .takes_focus = true }),
    };
    focus.settle(&other, true);
    try expect_equal(id_of(5), focus.current.?);
    focus.move(&other, .forward);
    try expect_equal(id_of(2), focus.current.?);
}

test "focus: an action goes outwards to the first one that answers" {
    var focus: Focus = .{};
    const open: Action = .of(Sample.open);
    const close: Action = .of(Sample.close);
    // Without a focus only the window is asked.
    try expect_equal(null, focus.answer(&window, open));
    try expect_equal(@as(u64, 10), @backingInt(focus.answer(&window, close).?.function));
    focus.press(&window, 2);
    const found = focus.answer(&window, open).?;
    try expect_equal(@as(u64, 20), @backingInt(found.function));
    try expect_equal(@backingInt(Sample.open), found.argument);
    try expect_equal(@as(u64, 10), @backingInt(focus.answer(&window, close).?.function));
    // The same number of another enum is another action.
    try expect_equal(null, focus.answer(&window, .{ .group = 9, .value = 0 }));
}

test "focus: only the one that has it is written in, and whole characters arrive" {
    var focus: Focus = .{};
    const typed: Typed = .of("é");
    try expect_equal(null, focus.write(&window, typed));
    focus.press(&window, 3);
    try expect_equal(null, focus.write(&window, typed));
    focus.press(&window, 2);
    const handler = focus.write(&window, typed).?;
    var storage: [Typed.size_max]u8 = undefined;
    const arrived: Typed = @bitCast(handler.argument);
    try std.testing.expectEqualStrings("é", arrived.slice(&storage));
    try expect_equal(7, Typed.fitting("1234567"));
    try expect_equal(6, Typed.fitting("123456é"));
    try expect_equal(4, Typed.fitting("😀😀"));
}

test "focus: what was asked for waits for its frame, and not for ever" {
    var focus: Focus = .{};
    focus.ask(id_of(4));
    // The frame was already on its way.
    focus.settle(window[0..2], false);
    try expect_equal(null, focus.current);
    focus.settle(&window, true);
    try expect_equal(id_of(4), focus.current.?);
    focus.ask(id_of(99));
    focus.settle(&window, true);
    try expect_equal(id_of(4), focus.current.?);
    try expect_equal(null, focus.wanted);
}

test "focus: when a dialog takes away who had it, the closest one around that one has it" {
    var page = [_]Stop{
        stop_of(1, none, .{ .takes_focus = true }),
        stop_of(10, 0, .{ .takes_focus = true }),
        stop_of(7, none, .{ .takes_focus = true }),
        stop_of(20, none, .{ .is_modal = true }),
        stop_of(21, 3, .{ .takes_focus = true }),
    };
    var focus: Focus = .{};
    focus.press(&page, 1);
    part_from_modal(&page);
    focus.settle(&page, false);
    try expect_equal(id_of(21), focus.current.?);
    // The dialog closes, and the row that it asked about is gone with it.
    var after = [_]Stop{ page[0], page[2] };
    part_from_modal(&after);
    focus.settle(&after, false);
    try expect_equal(id_of(1), focus.current.?);
}

test "focus: pressing where nobody can have it changes nothing" {
    var focus: Focus = .{};
    focus.press(&window, 0);
    try expect_equal(null, focus.current);
    focus.press(&window, 4);
    focus.press(&window, 0);
    focus.press(&window, none);
    try expect_equal(id_of(5), focus.current.?);
}

test "focus: a function that was given its argument has it, whatever is written" {
    const send = handler_of(42);
    const keys: Keys = .{ .takes_focus = true, .on_text = send.ignoring(Typed) };
    const stops = [_]Stop{stop_of(1, none, keys)};
    var focus: Focus = .{};
    focus.move(&stops, .forward);
    try expect_equal(send, focus.write(&stops, .of("a")).?);
}

test "focus: when nobody around it can have it, tab goes on from where it was" {
    const field: Keys = .{ .takes_focus = true };
    const whole = [_]Stop{
        stop_of(1, none, .{}),
        stop_of(2, 0, field),
        stop_of(3, 0, field),
        // It takes what is inside with it.
        stop_of(4, 2, field),
        stop_of(5, 0, field),
    };
    const left = [_]Stop{ whole[0], whole[1], stop_of(5, 0, field) };
    for ([_]Focus.Direction{ .forward, .backward }, [_]u64{ 5, 2 }) |direction, key| {
        var focus: Focus = .{};
        focus.press(&whole, 2);
        focus.settle(&left, true);
        try expect_equal(null, focus.current);
        focus.move(&left, direction);
        try expect_equal(id_of(key), focus.current.?);
    }
    // Another page has nothing of that, so there it starts from the edge.
    const other = [_]Stop{ stop_of(7, none, field), stop_of(8, none, field) };
    var focus: Focus = .{};
    focus.press(&whole, 2);
    focus.settle(&other, true);
    focus.move(&other, .forward);
    try expect_equal(id_of(7), focus.current.?);
}

test "focus: in what is modal, one that goes away gives it to the next one" {
    const field: Keys = .{ .takes_focus = true };
    const page = [_]Stop{
        stop_of(1, none, .{ .is_modal = true }),
        stop_of(2, 0, field),
        stop_of(3, 0, field),
        stop_of(4, 0, field),
    };
    const left = [_]Stop{ page[0], page[1], stop_of(4, 0, field) };
    var focus: Focus = .{};
    focus.settle(&page, true);
    focus.press(&page, 2);
    focus.settle(&left, true);
    try expect_equal(id_of(4), focus.current.?);
}
