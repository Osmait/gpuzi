//! How AT-SPI calls what the app has: paths for its windows and what is in them, and numbers for
//! roles and states.

const std = @import("std");
const stdx = @import("stdx");
const core = @import("core");
const platform = @import("platform");
const WindowIndex = stdx.WindowIndex;
const windows_max = platform.windows_max;

pub const Object = union(enum) {
    app,
    window: WindowIndex,
    thing: struct { window: WindowIndex, thing: core.Thing },
};

const prefix = "/org/a11y/atspi/accessible/";
/// What takes the place of an object that there is not.
pub const nothing_path = "/org/a11y/atspi/null";
/// Where an app may give all that it has at once. This one does not, and says it in the way that
/// readers expect.
pub const cache_path = "/org/a11y/atspi/cache";

pub const Room = [prefix.len + 48]u8;

pub fn path_of(room: *Room, object: Object) []const u8 {
    return switch (object) {
        .app => platform.Voice.root_path,
        .window => |window| std.fmt.bufPrint(room, prefix ++ "{d}", .{window}),
        .thing => |of| std.fmt.bufPrint(room, prefix ++ "{d}/{d}/{d}", .{
            of.window,
            of.thing.node,
            of.thing.made,
        }),
    } catch unreachable;
}

/// Null for what is no path of ours. The thing may be gone.
pub fn object_of(path: []const u8) ?Object {
    if (std.mem.eql(u8, path, platform.Voice.root_path)) return .app;
    if (!std.mem.startsWith(u8, path, prefix)) return null;
    var parts = std.mem.splitScalar(u8, path[prefix.len..], '/');
    const window = std.fmt.parseInt(u8, parts.first(), 10) catch return null;
    if (window >= windows_max) return null;
    const node = parts.next() orelse return .{ .window = .of(window) };
    const made = parts.next() orelse return null;
    if (parts.next() != null) return null;
    return .{ .thing = .{ .window = .of(window), .thing = .{
        .node = std.fmt.parseInt(u32, node, 10) catch return null,
        .made = std.fmt.parseInt(u64, made, 10) catch return null,
    } } };
}

pub const application_role = 75;

/// As `atspi-constants.h` counts them.
pub fn role_number(role: core.Role, is_private: bool) u32 {
    return switch (role) {
        .label => 29,
        .heading => 83,
        .link => 88,
        .image => 27,
        .button => 43,
        .menu_button => 129,
        .check_box => 7,
        .switch_ => 130,
        .radio_button => 44,
        .slider => 51,
        .number_field => 52,
        .progress_bar => 42,
        .combo_box => 11,
        .text_field, .text_area => if (is_private) 40 else 79,
        .menu_item => 35,
        .menu_item_check => 8,
        .tab => 37,
        .list_item => 32,
        .tree_item => 91,
        .cell => 56,
        .column_header => 57,
        .row_header => 58,
        .separator => 50,
        .tooltip => 64,
        .alert => 2,
        .status => 54,
        .window => 23,
        .group => 39,
        .radio_group => 99,
        .list => 98,
        .tree => 65,
        .table => 55,
        .table_row => 90,
        .menu => 33,
        .tab_list => 38,
        .tool_bar => 63,
        .dialog => 16,
    };
}

pub fn role_name(role: core.Role) []const u8 {
    return switch (role) {
        inline else => |known| comptime name: {
            const tag = std.mem.trimEnd(u8, @tagName(known), "_");
            var name: [tag.len]u8 = undefined;
            for (tag, &name) |from, *to| to.* = if (from == '_') ' ' else from;
            const fixed = name;
            break :name &fixed;
        },
    };
}

/// The number of each one is its bit.
pub const State = enum(u6) {
    active = 1,
    busy = 3,
    checked = 4,
    collapsed = 5,
    editable = 7,
    enabled = 8,
    expandable = 9,
    expanded = 10,
    focusable = 11,
    focused = 12,
    horizontal = 14,
    modal = 16,
    multi_line = 17,
    multiselectable = 18,
    selectable = 22,
    selected = 23,
    sensitive = 24,
    showing = 25,
    single_line = 26,
    /// Nobody is told of what changes away from the focus, so nobody has to remember any of it.
    transient = 28,
    vertical = 29,
    visible = 30,
    indeterminate = 32,
    required = 33,
    invalid_entry = 36,
    checkable = 41,
    read_only = 43,
};

pub const States = struct {
    bits: u64 = 0,

    pub fn set(states: *States, state: State, is_set: bool) void {
        if (is_set) states.bits |= @as(u64, 1) << @backingInt(state);
    }

    pub fn has(states: States, state: State) bool {
        return states.bits >> @backingInt(state) & 1 != 0;
    }
};

/// Of a thing. `is_attended` says that the person is at it, which for an option of a list is not
/// the same as having the focus.
pub fn states_of(access: *const core.Access, is_attended: bool) States {
    const is = access.states;
    var states: States = .{};
    states.set(.enabled, !is.is_disabled);
    states.set(.sensitive, !is.is_disabled);
    states.set(.visible, true);
    states.set(.showing, is.is_seen);
    states.set(.transient, true);
    states.set(.modal, is.is_modal);
    states.set(.focusable, is.takes_focus or is_attended);
    states.set(.focused, is_attended);
    states.set(.checked, is.is_checked);
    states.set(.expandable, is.can_open);
    states.set(.expanded, is.can_open and is.is_open);
    states.set(.collapsed, is.can_open and !is.is_open);
    states.set(.selected, is.is_chosen);
    states.set(.indeterminate, is.is_mixed);
    states.set(.busy, is.is_busy);
    states.set(.required, is.is_required);
    states.set(.invalid_entry, is.is_wrong);
    states.set(.read_only, is.is_read_only);
    states.set(.multiselectable, is.is_multiple);
    states.set(.horizontal, access.orientation == .horizontal);
    states.set(.vertical, access.orientation == .vertical);
    switch (access.role) {
        .check_box, .switch_, .radio_button, .menu_item_check => states.set(.checkable, true),
        .list_item, .tree_item, .table_row, .tab, .menu_item => states.set(.selectable, true),
        .cell => states.set(.selectable, is.is_chosen),
        .number_field => states.set(.editable, !is.is_disabled and !is.is_read_only),
        .text_field, .text_area => {
            states.set(.editable, !is.is_disabled and !is.is_read_only);
            states.set(.multi_line, access.role == .text_area);
            states.set(.single_line, access.role == .text_field);
        },
        else => {},
    }
    return states;
}

test "atspi: a path says which thing it is, and others are none of ours" {
    var room: Room = undefined;
    for ([_]Object{
        .app,
        .{ .window = .of(2) },
        .{ .thing = .{ .window = .of(3), .thing = .{
            .node = std.math.maxInt(u32),
            .made = std.math.maxInt(u64),
        } } },
    }) |object| {
        try std.testing.expectEqualDeep(object, object_of(path_of(&room, object)).?);
    }
    for ([_][]const u8{
        "",
        "/",
        prefix,
        prefix ++ "16",
        prefix ++ "0/",
        prefix ++ "0/1",
        prefix ++ "0/1/",
        prefix ++ "0/1/2/3",
        prefix ++ "0/-1/2",
        prefix ++ "0/99999999999/2",
        nothing_path,
    }) |path| try std.testing.expectEqual(null, object_of(path));
}

test "atspi: the names of nine hundred things fit in one answer" {
    var answer: [platform.Voice.answer_size_max]u8 = undefined;
    // What goes before the values takes less than this.
    var values: platform.BusWriter = .{ .room = answer[0 .. answer.len - 256] };
    const list = values.open_array("(so)");
    for (0..900) |index| {
        var room: Room = undefined;
        values.structure();
        values.string(":1.123456");
        // As after some hours in an app that changes all the time.
        values.path(path_of(&room, .{ .thing = .{ .window = .main, .thing = .{
            .node = @intCast(100_000 + index),
            .made = 1 << 40,
        } } }));
    }
    values.close_array(list);
    try std.testing.expect(!values.is_full);
}

test "atspi: the names of the roles are words" {
    try std.testing.expectEqualStrings("menu item check", role_name(.menu_item_check));
    try std.testing.expectEqualStrings("switch", role_name(.switch_));
}
