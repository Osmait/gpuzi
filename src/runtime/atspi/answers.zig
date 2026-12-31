//! What a screen reader asks over AT-SPI, answered from the window as it was laid out last. Each
//! answer is written straight into the message, and nothing is kept of any.

const std = @import("std");
const core = @import("core");
const platform = @import("platform");
const stdx = @import("stdx");
const field_text = @import("field_text.zig");
const names = @import("names.zig");
const WindowIndex = stdx.WindowIndex;
const Letters = stdx.Letters;
const Range = field_text.Range;
const Writer = platform.BusWriter;
const assert = stdx.assert;
const windows_max = platform.windows_max;

/// A window that is open, while it is asked about.
pub const Seen = struct { reading: core.Reading, title: []const u8 };

pub const Answers = struct {
    bus: *platform.Bus,
    /// What the app is a part of.
    parent: platform.Voice.Parent,
    /// Of the app, for people.
    name: []const u8,
    windows: *const [windows_max]?Seen,
    /// The window with the focus.
    active: ?WindowIndex,
    /// How the desktop counts the app. It says it once, and may ask.
    id: *i32,
    /// What the last question wants to be done, if it is more than a question.
    asked: ?platform.Asked = null,

    const Error = error{
        NotSent,
        UnknownObject,
        UnknownInterface,
        UnknownMethod,
        UnknownProperty,
        InvalidArgs,
        NotSupported,
    };

    const Found = union(enum) {
        app,
        thing: struct { window: WindowIndex, seen: *const Seen, thing: core.Thing },
    };
    pub const Of = @FieldType(Found, "thing");

    const Interface = enum { Accessible, Action, Application, Component, Text, Value };
    const interface_prefix = "org.a11y.atspi.";
    const properties = "org.freedesktop.DBus.Properties";

    /// Always says something, also that it does not know.
    pub fn answer(answers: *Answers, message: *const platform.BusMessage) void {
        const head = &message.head;
        assert(head.kind == .call);
        answers.asked = null;
        answers.try_answer(message) catch |failure| answers.bus.refuse(head, switch (failure) {
            error.NotSent => "org.freedesktop.DBus.Error.LimitsExceeded",
            error.UnknownObject => platform.Voice.unknown_object,
            error.UnknownInterface => "org.freedesktop.DBus.Error.UnknownInterface",
            error.UnknownMethod => "org.freedesktop.DBus.Error.UnknownMethod",
            error.UnknownProperty => "org.freedesktop.DBus.Error.UnknownProperty",
            error.InvalidArgs => "org.freedesktop.DBus.Error.InvalidArgs",
            error.NotSupported => "org.freedesktop.DBus.Error.NotSupported",
        });
    }

    fn try_answer(answers: *Answers, message: *const platform.BusMessage) Error!void {
        const head = &message.head;
        if (message.is_cut) return error.InvalidArgs;
        const found = answers.find(head.path) orelse {
            const is_cache = std.mem.eql(u8, head.path, names.cache_path);
            return if (is_cache) error.UnknownMethod else error.UnknownObject;
        };
        if (std.mem.eql(u8, head.interface, properties)) {
            return answers.answer_properties(message, found);
        }
        const interface = interface_of(head.interface) orelse return error.UnknownInterface;
        if (!has(found, interface)) return error.UnknownInterface;
        switch (interface) {
            .Accessible => try answers.answer_accessible(message, found),
            .Application => try answers.answer_application(message),
            .Component => try answers.answer_component(message, found.thing),
            .Action => try answers.answer_action(message, found.thing),
            .Text => try answers.answer_text(message, found.thing),
            .Value => return error.UnknownMethod,
        }
    }

    fn interface_of(name: []const u8) ?Interface {
        if (!std.mem.startsWith(u8, name, interface_prefix)) return null;
        return std.meta.stringToEnum(Interface, name[interface_prefix.len..]);
    }

    fn find(answers: *const Answers, path: []const u8) ?Found {
        switch (names.object_of(path) orelse return null) {
            .app => return .app,
            .window => |window| {
                const seen = &(answers.windows[window.index()] orelse return null);
                const thing = seen.reading.window();
                return .{ .thing = .{ .window = window, .seen = seen, .thing = thing } };
            },
            .thing => |of| {
                const seen = &(answers.windows[of.window.index()] orelse return null);
                if (!seen.reading.has(of.thing)) return null;
                return .{ .thing = .{ .window = of.window, .seen = seen, .thing = of.thing } };
            },
        }
    }

    fn has(found: Found, interface: Interface) bool {
        const of = switch (found) {
            .app => return interface == .Accessible or interface == .Application,
            .thing => |of| of,
        };
        const reading = &of.seen.reading;
        return switch (interface) {
            .Accessible, .Component => true,
            .Application => false,
            .Action => reading.click(of.thing) != null,
            .Text => reading.written(of.thing) != null,
            .Value => reading.access(of.thing).value != null,
        };
    }

    // Who is who.

    fn is_window(of: Of) bool {
        return std.meta.eql(of.thing, of.seen.reading.window());
    }

    fn object_of(of: Of, thing: core.Thing) names.Object {
        const inside: Of = .{ .window = of.window, .seen = of.seen, .thing = thing };
        if (is_window(inside)) return .{ .window = of.window };
        return .{ .thing = .{ .window = of.window, .thing = thing } };
    }

    fn put_reference(answers: *const Answers, values: *Writer, object: ?names.Object) void {
        values.structure();
        var room: names.Room = undefined;
        if (object) |some| {
            values.string(answers.bus.name());
            values.path(names.path_of(&room, some));
        } else {
            values.string("");
            values.path(names.nothing_path);
        }
    }

    fn put_parent(answers: *const Answers, values: *Writer, found: Found) void {
        switch (found) {
            .app => {
                values.structure();
                values.string(answers.parent.name);
                values.path(answers.parent.path);
            },
            .thing => |of| {
                const outer = of.seen.reading.parent(of.thing);
                const object: names.Object = if (outer) |thing| object_of(of, thing) else .app;
                answers.put_reference(values, object);
            },
        }
    }

    /// What is right inside of something, in order.
    const Inside = struct {
        answers: *const Answers,
        found: Found,
        window: WindowIndex = .main,
        things: ?core.ReadingChildren = null,

        fn of(answers: *const Answers, found: Found) Inside {
            return .{ .answers = answers, .found = found, .things = switch (found) {
                .app => null,
                .thing => |thing| thing.seen.reading.children(thing.thing),
            } };
        }

        fn next(inside: *Inside) ?names.Object {
            if (inside.things) |*things| {
                const thing = things.next() orelse return null;
                return object_of(inside.found.thing, thing);
            }
            while (inside.window.index() < windows_max) {
                const window = inside.window;
                inside.window = .of(window.index() + 1);
                if (inside.answers.windows[window.index()] != null) return .{ .window = window };
            }
            return null;
        }
    };

    fn count_inside(answers: *const Answers, found: Found) i32 {
        var inside: Inside = .of(answers, found);
        var count: i32 = 0;
        while (inside.next()) |_| count += 1;
        return count;
    }

    fn child_at(answers: *const Answers, found: Found, wanted: i32) ?names.Object {
        const index = std.math.cast(u32, wanted) orelse return null;
        switch (found) {
            .app => {
                var windows: Inside = .of(answers, found);
                for (0..index) |_| _ = windows.next() orelse return null;
                return windows.next();
            },
            .thing => |of| {
                const thing = of.seen.reading.child_at(of.thing, index) orelse return null;
                return object_of(of, thing);
            },
        }
    }

    fn index_in_parent(answers: *const Answers, found: Found) i32 {
        const of = switch (found) {
            .app => return -1,
            .thing => |of| of,
        };
        const reading = &of.seen.reading;
        if (reading.parent(of.thing)) |outer| {
            return @intCast(reading.index_in(outer, of.thing) orelse return -1);
        }
        const own = object_of(of, of.thing);
        var windows: Inside = .of(answers, .app);
        var index: i32 = 0;
        while (windows.next()) |object| : (index += 1) {
            if (std.meta.eql(object, own)) return index;
        }
        return -1;
    }

    // What everything has.

    const AccessibleMethod = enum {
        GetApplication,
        GetAttributes,
        GetChildAtIndex,
        GetChildren,
        GetIndexInParent,
        GetInterfaces,
        GetLocalizedRoleName,
        GetRelationSet,
        GetRole,
        GetRoleName,
        GetState,
    };

    fn answer_accessible(
        answers: *Answers,
        message: *const platform.BusMessage,
        found: Found,
    ) Error!void {
        const head = &message.head;
        const method = method_of(AccessibleMethod, head) orelse return error.UnknownMethod;
        var arguments = message.body;
        const wanted = if (method == .GetChildAtIndex) try number_in(&arguments) else 0;
        var draft = answers.bus.reply(head, switch (method) {
            .GetApplication, .GetChildAtIndex => "(so)",
            .GetAttributes => "a{ss}",
            .GetChildren => "a(so)",
            .GetIndexInParent => "i",
            .GetInterfaces => "as",
            .GetLocalizedRoleName, .GetRoleName => "s",
            .GetRelationSet => "a(ua(so))",
            .GetRole => "u",
            .GetState => "au",
        });
        const values = &draft.values;
        switch (method) {
            .GetApplication => answers.put_reference(values, .app),
            .GetAttributes => put_attributes(values, found),
            .GetChildAtIndex => answers.put_reference(values, answers.child_at(found, wanted)),
            .GetChildren => {
                const list = values.open_array("(so)");
                var inside: Inside = .of(answers, found);
                while (inside.next()) |object| answers.put_reference(values, object);
                values.close_array(list);
            },
            .GetIndexInParent => values.number(i32, answers.index_in_parent(found)),
            .GetInterfaces => put_interfaces(values, found),
            .GetLocalizedRoleName, .GetRoleName => values.string(switch (found) {
                .app => "application",
                .thing => |of| names.role_name(of.seen.reading.access(of.thing).role),
            }),
            .GetRelationSet => values.close_array(values.open_array("(ua(so))")),
            .GetRole => values.number(u32, switch (found) {
                .app => names.application_role,
                .thing => |of| names.role_number(
                    of.seen.reading.access(of.thing).role,
                    of.seen.reading.is_private(of.thing),
                ),
            }),
            .GetState => {
                const states = answers.states_of(found);
                const list = values.open_array("u");
                values.number(u32, @truncate(states.bits));
                values.number(u32, @truncate(states.bits >> 32));
                values.close_array(list);
            },
        }
        _ = try draft.send();
    }

    fn put_interfaces(values: *Writer, found: Found) void {
        const list = values.open_array("s");
        for (std.enums.values(Interface)) |interface| {
            if (!has(found, interface)) continue;
            var room: [interface_prefix.len + 16]u8 = undefined;
            const name = std.fmt.bufPrint(&room, interface_prefix ++ "{t}", .{interface});
            values.string(name catch unreachable);
        }
        values.close_array(list);
    }

    fn states_of(answers: *const Answers, found: Found) names.States {
        const of = switch (found) {
            .app => return .{},
            .thing => |of| of,
        };
        const reading = &of.seen.reading;
        const is_active = answers.active == of.window;
        const at = if (is_active) reading.attention() else null;
        const is_attended = if (at) |thing| std.meta.eql(thing, of.thing) else false;
        var states = names.states_of(&reading.access(of.thing), is_attended);
        if (is_window(of)) states.set(.active, is_active);
        return states;
    }

    fn put_attributes(values: *Writer, found: Found) void {
        const list = values.open_array("{ss}");
        defer values.close_array(list);
        put_attribute(values, "toolkit", "gpuzi");
        const of = switch (found) {
            .app => return,
            .thing => |of| of,
        };
        const reading = &of.seen.reading;
        const access = reading.access(of.thing);
        put_places(values, &access);
        const said = if (access.value) |value| value.text else "";
        if (access.role == .combo_box) {
            var room: [text_max]u8 = undefined;
            put_attribute(values, "valuetext", reading.texts(of.thing, &room));
        } else if (said.len > 0) put_attribute(values, "valuetext", said);
        if (access.shortcut.len > 0) put_attribute(values, "keyshortcuts", access.shortcut);
        const hint = reading.hint(of.thing);
        if (hint.len > 0) put_attribute(values, "placeholder-text", hint);
        // `News` tells each change, and this says how it is meant.
        switch (access.role) {
            .alert => put_attribute(values, "live", "assertive"),
            .status => put_attribute(values, "live", "polite"),
            else => {},
        }
    }

    /// People count from 1.
    fn put_places(values: *Writer, access: *const core.Access) void {
        if (access.row) |row| {
            put_count(values, "posinset", @as(u64, row.index) + 1);
            put_count(values, "setsize", row.count);
        }
        if (access.cell) |cell| {
            put_count(values, "rowindex", @as(u64, cell.row) + 1);
            put_count(values, "colindex", @as(u64, cell.column) + 1);
        }
        if (access.cells) |cells| {
            put_count(values, "rowcount", cells.rows);
            put_count(values, "colcount", cells.columns);
        }
        if (access.level > 0) put_count(values, "level", access.level);
    }

    fn put_count(values: *Writer, name: []const u8, number: u64) void {
        var digits: [20]u8 = undefined;
        put_attribute(values, name, std.fmt.bufPrint(&digits, "{d}", .{number}) catch unreachable);
    }

    fn put_attribute(values: *Writer, name: []const u8, value: []const u8) void {
        values.structure();
        values.string(name);
        values.text(value);
    }

    // What it is made of, by name.

    const Property = union(Interface) {
        Accessible: enum {
            version,
            Name,
            Description,
            Parent,
            ChildCount,
            Locale,
            AccessibleId,
            HelpText,
        },
        Action: enum { version, NActions },
        Application: enum {
            version,
            ToolkitName,
            Version,
            ToolkitVersion,
            AtspiVersion,
            InterfaceVersion,
            Id,
        },
        Component: enum { version },
        Text: enum { version, CharacterCount, CaretOffset },
        Value: enum {
            version,
            MinimumValue,
            MaximumValue,
            MinimumIncrement,
            CurrentValue,
            Text,
        },
    };

    fn property_of(interface: Interface, name: []const u8) ?Property {
        return switch (interface) {
            inline else => |known| @unionInit(
                Property,
                @tagName(known),
                std.meta.stringToEnum(@FieldType(Property, @tagName(known)), name) orelse
                    return null,
            ),
        };
    }

    fn answer_properties(
        answers: *Answers,
        message: *const platform.BusMessage,
        found: Found,
    ) Error!void {
        const Method = enum { Get, GetAll, Set };
        const method = method_of(Method, &message.head) orelse return error.UnknownMethod;
        var arguments = message.body;
        const interface_name = arguments.string() catch return error.InvalidArgs;
        const interface = interface_of(interface_name) orelse return error.UnknownInterface;
        if (!has(found, interface)) return error.UnknownInterface;
        if (method == .GetAll) return answers.answer_all(&message.head, found, interface);
        const name = arguments.string() catch return error.InvalidArgs;
        const property = property_of(interface, name) orelse return error.UnknownProperty;
        if (method == .Set) {
            if (property == .Value and property.Value == .CurrentValue) {
                return answers.answer_set(&message.head, &arguments, found.thing);
            }
            // Nothing else is written from outside.
            const is_id = property == .Application and property.Application == .Id;
            if (!is_id) return error.NotSupported;
            var held = arguments.open(.variant) catch return error.InvalidArgs;
            answers.id.* = held.number(i32) catch return error.InvalidArgs;
            var draft = answers.bus.reply(&message.head, "");
            _ = try draft.send();
            return;
        }
        var draft = answers.bus.reply(&message.head, "v");
        answers.put_property(&draft.values, found, property);
        _ = try draft.send();
    }

    fn answer_set(
        answers: *Answers,
        head: *const platform.BusHead,
        arguments: *platform.BusReader,
        of: Of,
    ) Error!void {
        const value = of.seen.reading.access(of.thing).value.?;
        if (value.on_set == null) return error.NotSupported;
        var held = arguments.open(.variant) catch return error.InvalidArgs;
        const wanted: f32 = @floatCast(held.number(f64) catch return error.InvalidArgs);
        answers.ask(of, .value, .{ .start = 0, .end = 0 });
        answers.asked.?.value = wanted;
        var draft = answers.bus.reply(head, "");
        _ = try draft.send();
    }

    fn answer_all(
        answers: *Answers,
        head: *const platform.BusHead,
        found: Found,
        interface: Interface,
    ) Error!void {
        var draft = answers.bus.reply(head, "a{sv}");
        const values = &draft.values;
        const list = values.open_array("{sv}");
        switch (interface) {
            inline else => |known| {
                const Names = @FieldType(Property, @tagName(known));
                for (std.enums.values(Names)) |name| {
                    values.structure();
                    values.string(@tagName(name));
                    const property = @unionInit(Property, @tagName(known), name);
                    answers.put_property(values, found, property);
                }
            },
        }
        values.close_array(list);
        _ = try draft.send();
    }

    /// As a variant.
    fn put_property(
        answers: *const Answers,
        values: *Writer,
        found: Found,
        property: Property,
    ) void {
        switch (property) {
            .Accessible => |name| answers.put_accessible(values, found, name),
            .Action => |name| switch (name) {
                .version => put_number(values, u32, 1),
                .NActions => put_number(values, i32, 1),
            },
            .Component => put_number(values, u32, 1),
            .Application => |name| switch (name) {
                .version, .InterfaceVersion => put_number(values, u32, 1),
                .ToolkitName => put_text(values, "gpuzi"),
                .Version, .ToolkitVersion => put_text(values, ""),
                .AtspiVersion => put_text(values, "2.1"),
                .Id => put_number(values, i32, answers.id.*),
            },
            .Text => |name| {
                const written = found.thing.seen.reading.written(found.thing.thing).?;
                switch (name) {
                    .version => put_number(values, u32, 1),
                    .CharacterCount => put_number(values, i32, whole(Letters.count(written.bytes))),
                    .CaretOffset => put_number(values, i32, caret_of(written)),
                }
            },
            .Value => |name| {
                const reading = &found.thing.seen.reading;
                const value = reading.access(found.thing.thing).value.?;
                switch (name) {
                    .version => put_number(values, u32, 1),
                    .MinimumValue => put_number(values, f64, value.min),
                    .MaximumValue => put_number(values, f64, value.max),
                    .MinimumIncrement => put_number(values, f64, value.step),
                    .CurrentValue => put_number(values, f64, value.now),
                    .Text => put_text(values, value.text),
                }
            },
        }
    }

    fn put_accessible(
        answers: *const Answers,
        values: *Writer,
        found: Found,
        name: @FieldType(Property, "Accessible"),
    ) void {
        switch (name) {
            .version => put_number(values, u32, 1),
            .Name => {
                var room: [asked_max]u8 = undefined;
                put_text(values, switch (found) {
                    .app => answers.name,
                    .thing => |of| name_of(of, &room),
                });
            },
            .Parent => {
                values.variant("(so)");
                answers.put_parent(values, found);
            },
            .ChildCount => put_number(values, i32, answers.count_inside(found)),
            .Description, .AccessibleId => {
                const access: ?core.Access = switch (found) {
                    .app => null,
                    .thing => |of| of.seen.reading.access(of.thing),
                };
                const some = access orelse return put_text(values, "");
                put_text(values, if (name == .Description) some.description else some.id);
            },
            .Locale, .HelpText => put_text(values, ""),
        }
    }

    fn put_number(values: *Writer, comptime T: type, number: T) void {
        values.variant(switch (T) {
            u32 => "u",
            i32 => "i",
            f64 => "d",
            else => comptime unreachable,
        });
        values.number(T, number);
    }

    fn put_text(values: *Writer, bytes: []const u8) void {
        values.variant("s");
        values.text(bytes);
    }

    // The app, and where things are.

    fn answer_application(answers: *Answers, message: *const platform.BusMessage) Error!void {
        const Method = enum { GetLocale };
        const method = method_of(Method, &message.head) orelse return error.UnknownMethod;
        assert(method == .GetLocale);
        var draft = answers.bus.reply(&message.head, "s");
        draft.values.string("");
        _ = try draft.send();
    }

    const ComponentMethod = enum {
        Contains,
        GetAccessibleAtPoint,
        GetAlpha,
        GetExtents,
        GetLayer,
        GetMDIZOrder,
        GetPosition,
        GetSize,
        GrabFocus,
    };

    fn answer_component(
        answers: *Answers,
        message: *const platform.BusMessage,
        of: Of,
    ) Error!void {
        const head = &message.head;
        const method = method_of(ComponentMethod, head) orelse return error.UnknownMethod;
        const reading = &of.seen.reading;
        var arguments = message.body;
        const point: [2]f32 = switch (method) {
            .Contains, .GetAccessibleAtPoint => .{
                @floatFromInt(try number_in(&arguments)),
                @floatFromInt(try number_in(&arguments)),
            },
            else => .{ 0, 0 },
        };
        const corner = switch (method) {
            .Contains, .GetAccessibleAtPoint, .GetExtents, .GetPosition => try start_of(
                of,
                &arguments,
            ),
            else => .{ 0, 0 },
        };
        const box = reading.bounds(of.thing);
        const x, const y = .{ point[0] + corner[0], point[1] + corner[1] };
        var draft = answers.bus.reply(head, switch (method) {
            .Contains, .GrabFocus => "b",
            .GetAccessibleAtPoint => "(so)",
            .GetAlpha => "d",
            .GetExtents => "(iiii)",
            .GetLayer => "u",
            .GetMDIZOrder => "n",
            .GetPosition, .GetSize => "ii",
        });
        const values = &draft.values;
        switch (method) {
            .Contains => values.boolean(x >= box.x and x < box.x + box.width and
                y >= box.y and y < box.y + box.height),
            .GetAccessibleAtPoint => answers.put_reference(
                values,
                if (reading.thing_at(x, y)) |thing| object_of(of, thing) else null,
            ),
            .GetAlpha => values.number(f64, 1),
            .GetExtents => {
                values.structure();
                put_place(values, box.x - corner[0], box.y - corner[1]);
                put_place(values, box.width, box.height);
            },
            // Of a window, and of what is in one.
            .GetLayer => values.number(u32, if (is_window(of)) 7 else 3),
            .GetMDIZOrder => values.number(i16, -1),
            .GetPosition => put_place(values, box.x - corner[0], box.y - corner[1]),
            .GetSize => put_place(values, box.width, box.height),
            .GrabFocus => {
                const takes_focus = reading.access(of.thing).states.takes_focus;
                if (takes_focus) answers.ask(of, .focus, .{ .start = 0, .end = 0 });
                values.boolean(takes_focus);
            },
        }
        _ = try draft.send();
    }

    /// Where the numbers of a question count from, in the window. Nobody but the compositor knows
    /// where the window is on the screen.
    fn start_of(of: Of, arguments: *platform.BusReader) Error![2]f32 {
        return switch (arguments.number(u32) catch return error.InvalidArgs) {
            0 => error.NotSupported,
            1 => .{ 0, 0 },
            2 => {
                const reading = &of.seen.reading;
                const outer = reading.parent(of.thing) orelse return .{ 0, 0 };
                const box = reading.bounds(outer);
                return .{ box.x, box.y };
            },
            else => error.InvalidArgs,
        };
    }

    // What can be done with it.

    fn answer_action(
        answers: *Answers,
        message: *const platform.BusMessage,
        of: Of,
    ) Error!void {
        const Method = enum {
            DoAction,
            GetActions,
            GetDescription,
            GetKeyBinding,
            GetLocalizedName,
            GetName,
        };
        const head = &message.head;
        const method = method_of(Method, head) orelse return error.UnknownMethod;
        var arguments = message.body;
        const is_known = method == .GetActions or try number_in(&arguments) == 0;
        var draft = answers.bus.reply(head, switch (method) {
            .DoAction => "b",
            .GetActions => "a(sss)",
            else => "s",
        });
        const values = &draft.values;
        const name = "click";
        switch (method) {
            .DoAction => {
                if (is_known) answers.ask(of, .click, .{ .start = 0, .end = 0 });
                values.boolean(is_known);
            },
            .GetActions => {
                const list = values.open_array("(sss)");
                values.structure();
                for ([_][]const u8{ name, "", "" }) |bytes| values.string(bytes);
                values.close_array(list);
            },
            .GetName, .GetLocalizedName => values.string(if (is_known) name else ""),
            .GetDescription, .GetKeyBinding => values.string(""),
        }
        _ = try draft.send();
    }

    fn ask(answers: *Answers, of: Of, what: platform.Asked.What, range: Range) void {
        answers.asked = .{
            .window = of.window,
            .what = what,
            .node = of.thing.node,
            .made = of.thing.made,
            .start = range.start,
            .end = range.end,
        };
    }

    // What is written in a field.

    const TextMethod = enum {
        AddSelection,
        GetAttributeRun,
        GetAttributes,
        GetCharacterAtOffset,
        GetCharacterExtents,
        GetDefaultAttributeSet,
        GetDefaultAttributes,
        GetNSelections,
        GetOffsetAtPoint,
        GetRangeExtents,
        GetSelection,
        GetStringAtOffset,
        GetText,
        RemoveSelection,
        SetCaretOffset,
        SetSelection,
    };

    fn answer_text(answers: *Answers, message: *const platform.BusMessage, of: Of) Error!void {
        const head = &message.head;
        const method = method_of(TextMethod, head) orelse return error.UnknownMethod;
        const written = of.seen.reading.written(of.thing).?;
        const bytes = written.bytes;
        var arguments = message.body;
        switch (method) {
            .GetText => {
                const range = try range_in(&arguments, bytes);
                var draft = answers.bus.reply(head, "s");
                draft.values.text(bytes[range.start..range.end]);
                _ = try draft.send();
            },
            .GetStringAtOffset => {
                const offset = try offset_in(&arguments, bytes);
                const wanted = arguments.number(u32) catch return error.InvalidArgs;
                const piece = std.enums.fromInt(field_text.Piece, wanted) orelse
                    return error.InvalidArgs;
                const reading = &of.seen.reading;
                const range = field_text.piece_at(reading, of.thing, bytes, offset, piece);
                var draft = answers.bus.reply(head, "sii");
                draft.values.text(bytes[range.start..range.end]);
                put_range(&draft.values, bytes, range);
                _ = try draft.send();
            },
            .GetCharacterAtOffset => {
                const offset = try offset_in(&arguments, bytes);
                var letters: Letters = .{ .bytes = bytes, .at = offset };
                const letter = letters.next();
                var draft = answers.bus.reply(head, "i");
                draft.values.number(i32, if (letter) |some|
                    std.unicode.utf8Decode(some.bytes) catch unreachable
                else
                    0);
                _ = try draft.send();
            },
            .GetAttributeRun,
            .GetAttributes,
            .GetDefaultAttributeSet,
            .GetDefaultAttributes,
            => try answers.answer_looks(head, method, bytes),
            .GetCharacterExtents,
            .GetRangeExtents,
            .GetOffsetAtPoint,
            => try answers.answer_place(message, of, method, bytes),
            else => try answers.answer_selection(message, of, method, written),
        }
    }

    /// How a text looks is not told: all of it is the same to who hears it.
    fn answer_looks(
        answers: *Answers,
        head: *const platform.BusHead,
        method: TextMethod,
        bytes: []const u8,
    ) Error!void {
        const has_range = method == .GetAttributeRun or method == .GetAttributes;
        var draft = answers.bus.reply(head, if (has_range) "a{ss}ii" else "a{ss}");
        draft.values.close_array(draft.values.open_array("{ss}"));
        if (has_range) put_range(&draft.values, bytes, .{
            .start = 0,
            .end = @intCast(bytes.len),
        });
        _ = try draft.send();
    }

    fn answer_place(
        answers: *Answers,
        message: *const platform.BusMessage,
        of: Of,
        method: TextMethod,
        bytes: []const u8,
    ) Error!void {
        const reading = &of.seen.reading;
        var arguments = message.body;
        if (method == .GetOffsetAtPoint) {
            const x: f32 = @floatFromInt(try number_in(&arguments));
            const y: f32 = @floatFromInt(try number_in(&arguments));
            const corner = try start_of(of, &arguments);
            // An empty field shows a hint, and that is not written in it.
            const offset = field_text.letter_under(reading, of.thing, x + corner[0], y + corner[1]);
            var draft = answers.bus.reply(&message.head, "i");
            draft.values.number(i32, index_of(bytes, @min(offset, @as(u32, @intCast(bytes.len)))));
            _ = try draft.send();
            return;
        }
        var range: Range = undefined;
        if (method == .GetRangeExtents) {
            range = try range_in(&arguments, bytes);
        } else {
            const start = try offset_in(&arguments, bytes);
            range = field_text.piece_at(reading, of.thing, bytes, start, .letter);
        }
        const corner = try start_of(of, &arguments);
        // From the first letter to the last one. Of several rows, all of the rows.
        const first = reading.caret_box(of.thing, range.start);
        const last = reading.caret_box(of.thing, range.end);
        const is_one_row = last.y == first.y;
        const field = reading.bounds(of.thing);
        const left = if (is_one_row) @min(first.x, last.x) else field.x;
        const width = if (is_one_row) @abs(last.x - first.x) else field.width;
        var draft = answers.bus.reply(&message.head, "iiii");
        put_place(&draft.values, left - corner[0], first.y - corner[1]);
        put_place(&draft.values, width, last.y + last.height - first.y);
        _ = try draft.send();
    }

    fn answer_selection(
        answers: *Answers,
        message: *const platform.BusMessage,
        of: Of,
        method: TextMethod,
        written: core.Written,
    ) Error!void {
        const bytes = written.bytes;
        const head = &message.head;
        var arguments = message.body;
        const now: Range = if (written.selection) |some|
            .{ .start = @min(some.start, some.end), .end = @max(some.start, some.end) }
        else
            .{ .start = 0, .end = 0 };
        const has_one = now.start < now.end;
        if (method == .GetNSelections) {
            var draft = answers.bus.reply(head, "i");
            draft.values.number(i32, @intFromBool(has_one));
            _ = try draft.send();
            return;
        }
        // There is one at most, so its number says nothing but that.
        const is_first = switch (method) {
            .GetSelection, .RemoveSelection, .SetSelection => try number_in(&arguments) == 0,
            else => true,
        };
        if (method == .GetSelection) {
            var draft = answers.bus.reply(head, "ii");
            put_range(&draft.values, bytes, if (is_first) now else .{ .start = 0, .end = 0 });
            _ = try draft.send();
            return;
        }
        const caret = written.caret orelse now.end;
        const range: Range = switch (method) {
            .SetCaretOffset => caret: {
                const offset = try offset_in(&arguments, bytes);
                break :caret .{ .start = offset, .end = offset };
            },
            .RemoveSelection => .{ .start = caret, .end = caret },
            .AddSelection, .SetSelection => try range_in(&arguments, bytes),
            else => unreachable,
        };
        const is_done = is_first and of.seen.reading.pointed(of.thing) != null;
        const what: platform.Asked.What = if (range.start == range.end) .caret else .select;
        if (is_done) answers.ask(of, what, range);
        var draft = answers.bus.reply(head, "b");
        draft.values.boolean(is_done);
        _ = try draft.send();
    }

    fn put_range(values: *Writer, bytes: []const u8, range: Range) void {
        values.number(i32, index_of(bytes, range.start));
        values.number(i32, index_of(bytes, range.end));
    }
};

/// Of a name or a value that is told by itself. More than that nobody wants to hear at once.
pub const text_max = 1 << 10;

/// Of a name that a reader asks for. A long message is the name of its row, and nothing else has
/// the rest of it. It is half of what an answer of the bus holds.
pub const asked_max = 32 << 10;

pub fn name_of(of: Answers.Of, room: []u8) []const u8 {
    const said = of.seen.reading.name(of.thing, room);
    return if (said.len == 0 and Answers.is_window(of)) of.seen.title else said;
}

/// Before which letter the caret is, or -1 without one.
pub fn caret_of(written: core.Written) i32 {
    return if (written.caret) |caret| index_of(written.bytes, caret) else -1;
}

fn method_of(comptime Method: type, head: *const platform.BusHead) ?Method {
    return std.meta.stringToEnum(Method, head.member);
}

fn number_in(arguments: *platform.BusReader) error{InvalidArgs}!i32 {
    return arguments.number(i32) catch error.InvalidArgs;
}

/// A letter, given by its number, in bytes. What is outside of the text is its end.
fn offset_in(arguments: *platform.BusReader, bytes: []const u8) error{InvalidArgs}!u32 {
    const index = try number_in(arguments);
    return if (index < 0) @intCast(bytes.len) else Letters.offset_of(bytes, @intCast(index));
}

fn range_in(arguments: *platform.BusReader, bytes: []const u8) error{InvalidArgs}!Range {
    const first = try offset_in(arguments, bytes);
    const last = try offset_in(arguments, bytes);
    return .{ .start = @min(first, last), .end = @max(first, last) };
}

fn index_of(bytes: []const u8, offset: u32) i32 {
    return whole(Letters.index_of(bytes, offset));
}

fn whole(count: u32) i32 {
    return @intCast(@min(count, std.math.maxInt(i32)));
}

fn put_place(values: *Writer, x: f32, y: f32) void {
    const limit = platform.coordinate_max;
    for ([_]f32{ x, y }) |length| {
        values.number(i32, @intFromFloat(std.math.clamp(@round(length), -limit, limit)));
    }
}
