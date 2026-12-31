//! The gallery, read and used by a screen reader that never sees it (U18). This program is the
//! session, the bus of the readers and the reader, at the other end of real sockets.
//!
//! accessibility [--ledger FILE]

const std = @import("std");
const gpuzi = @import("gpuzi");
const ledger = @import("ledger");
const platform = @import("platform");
const files = @import("test_fonts");
const view = @import("gallery_view");
const Reader = @import("reader.zig").Reader;

const root_path = "/org/a11y/atspi/accessible/root";
const nothing_path = "/org/a11y/atspi/null";
const atspi = "org.a11y.atspi.";
const properties = "org.freedesktop.DBus.Properties";

/// As a person would hear it: what each thing is, its name, its state, and what can be done.
const outline =
    \\application "Gallery" | Application
    \\  window "Gallery" active | Component
    \\    button "Press me" focusable | Action Component
    \\    check box "Wifi" checkable focusable | Action Component
    \\    switch "Dark" checkable focusable | Action Component
    \\    radio group "" focusable | Component
    \\      radio button "Small" checkable checked | Action Component
    \\      radio button "Medium" checkable | Action Component
    \\      radio button "Large" checkable | Action Component
    \\    progress bar "Done" | Component Value
    \\    slider "Level" focusable | Component Value
    \\    combo box "Drink" expandable focusable | Action Component
    \\    text field "Name" editable focusable | Component Text
    \\    text area "Notes" editable focusable | Component Text
    \\    label "Pressed 0, sent 0, at 40" | Component
    \\    image "Mark" | Component
    \\    image "Chart" | Component
    \\
;

const Gallery = struct {
    const View = view.Gallery;
    const name = "Gallery";
    const options = view.options;
    const size = view.size;
    const create = view.create_gallery;
};

const Case = CaseOf(Gallery);

/// `made` has the options of an app, what it is called, its size and its first view.
fn CaseOf(comptime made: type) type {
    return struct {
        const Self = @This();

        stage: @import("stage").Stage(made.View),
        reader: Reader,

        fn init(case: *Self, gpa: std.mem.Allocator, is_enabled: ?bool) !void {
            try case.reader.init(gpa);
            errdefer case.reader.deinit(gpa);
            case.reader.is_enabled = is_enabled;
            var options: gpuzi.Ui.Options = made.options;
            options.fonts = .{ .families = &.{.{ .name = "sans", .bytes = files.latin }} };
            options.sources.voice = .{ .name = made.name };
            const readers = if (is_enabled == null)
                case.reader.readers_listener.address()
            else
                null;
            options.sources.linux = .{
                .session_bus = case.reader.session_listener.address(),
                .readers_bus = readers,
            };
            var ui: gpuzi.Ui = try .init(gpa, options);
            errdefer ui.deinit(gpa);
            const root = try made.create(&ui, gpa);
            ui.show(root);
            const app: gpuzi.testing.HeadlessApp = try .init(gpa, .{ .size = made.size });
            case.stage = .{ .ui = ui, .app = app, .root = root };
            try case.settle();
        }

        fn deinit(case: *Self, gpa: std.mem.Allocator) void {
            case.stage.deinit(gpa);
            case.reader.deinit(gpa);
        }

        /// Until both have said all they had to say.
        fn settle(case: *Self) !void {
            for (0..6) |_| {
                try case.stage.run(&.{});
                try case.reader.serve();
            }
        }

        // Questions, in the words of the bus.

        fn ask(
            case: *Self,
            path: []const u8,
            interface: []const u8,
            member: []const u8,
            arguments: anytype,
        ) !platform.BusMessage {
            const signature = comptime signature_of(@TypeOf(arguments));
            var draft = case.reader.ask(path, interface, member, signature);
            inline for (arguments) |argument| switch (@TypeOf(argument)) {
                i32, u32 => draft.values.number(@TypeOf(argument), argument),
                f64 => {
                    draft.values.variant("d");
                    draft.values.number(f64, argument);
                },
                []const u8 => draft.values.string(argument),
                else => comptime unreachable,
            };
            try case.reader.send(&draft);
            try case.stage.run(&.{});
            return case.reader.answer();
        }

        fn signature_of(comptime Arguments: type) []const u8 {
            var signature: []const u8 = "";
            for (@typeInfo(Arguments).@"struct".field_types) |Argument| {
                signature = signature ++ switch (Argument) {
                    i32 => "i",
                    u32 => "u",
                    f64 => "v",
                    else => "s",
                };
            }
            return signature;
        }

        /// One that has to be answered, and with values of this kind.
        fn get(
            case: *Self,
            path: []const u8,
            interface: []const u8,
            member: []const u8,
            arguments: anytype,
            signature: []const u8,
        ) !platform.BusReader {
            const message = try case.ask(path, interface, member, arguments);
            if (message.head.kind != .reply) {
                const failure = message.head.failure;
                std.debug.print("accessibility: {s} {s}: {s}\n", .{ path, member, failure });
                return error.Refused;
            }
            try std.testing.expectEqualStrings(signature, message.head.signature);
            try std.testing.expectEqualStrings(":1.9", message.head.destination);
            return message.body;
        }

        fn property(
            case: *Self,
            path: []const u8,
            interface: []const u8,
            name: []const u8,
        ) !platform.BusReader {
            var body = try case.get(path, properties, "Get", .{
                @as([]const u8, interface),
                @as([]const u8, name),
            }, "v");
            return body.open(.variant);
        }

        fn expect_failure(
            case: *Self,
            path: []const u8,
            interface: []const u8,
            member: []const u8,
            arguments: anytype,
            failure: []const u8,
        ) !void {
            const message = try case.ask(path, interface, member, arguments);
            try std.testing.expectEqual(.failure, message.head.kind);
            const prefix = "org.freedesktop.DBus.Error.";
            try std.testing.expectEqualStrings(prefix, message.head.failure[0..prefix.len]);
            try std.testing.expectEqualStrings(failure, message.head.failure[prefix.len..]);
        }

        // What a reader wants to know of a thing. All that is given is kept in `arena`.

        fn arena(case: *Self) std.mem.Allocator {
            return case.reader.arena.allocator();
        }

        fn name_of(case: *Self, path: []const u8) ![]const u8 {
            var held = try case.property(path, atspi ++ "Accessible", "Name");
            return case.arena().dupe(u8, try held.string());
        }

        fn role_of(case: *Self, path: []const u8) ![]const u8 {
            var body = try case.get(path, atspi ++ "Accessible", "GetRoleName", .{}, "s");
            return case.arena().dupe(u8, try body.string());
        }

        fn states_of(case: *Self, path: []const u8) !u64 {
            var body = try case.get(path, atspi ++ "Accessible", "GetState", .{}, "au");
            var list = try body.open(.array);
            const low = try list.number(u32);
            const high = try list.number(u32);
            try expect(!list.has_more(), "states are two numbers");
            return @as(u64, high) << 32 | low;
        }

        fn has_state(case: *Self, path: []const u8, state: State) !bool {
            return try case.states_of(path) >> @backingInt(state) & 1 != 0;
        }

        fn reference(case: *Self, body: *platform.BusReader) ![]const u8 {
            var pair = try body.open(.structure);
            const name = try pair.string();
            const path = try case.arena().dupe(u8, try pair.string());
            if (std.mem.eql(u8, path, nothing_path)) {
                try std.testing.expectEqualStrings("", name);
            } else try std.testing.expectEqualStrings(Reader.app_name, name);
            return path;
        }

        fn children_of(case: *Self, path: []const u8) ![]const []const u8 {
            var body = try case.get(path, atspi ++ "Accessible", "GetChildren", .{}, "a(so)");
            var list = try body.open(.array);
            var children: std.ArrayList([]const u8) = .empty;
            while (list.has_more()) {
                try children.append(case.arena(), try case.reference(&list));
            }
            return children.items;
        }

        /// The first one with this role and name, from the root down.
        fn find(case: *Self, role: []const u8, name: []const u8) ![]const u8 {
            var waiting: std.ArrayList([]const u8) = .empty;
            try waiting.append(case.arena(), root_path);
            while (waiting.pop()) |path| {
                if (std.mem.eql(u8, role, try case.role_of(path)) and
                    std.mem.eql(u8, name, try case.name_of(path))) return path;
                const children = try case.children_of(path);
                for (0..children.len) |index| {
                    try waiting.append(case.arena(), children[children.len - 1 - index]);
                }
            }
            std.debug.print("accessibility: there is no {s} \"{s}\"\n", .{ role, name });
            return error.NotFound;
        }

        fn press(case: *Self, path: []const u8) !void {
            var body = try case.get(path, atspi ++ "Action", "DoAction", .{@as(i32, 0)}, "b");
            try expect(try body.boolean(), "what can be pressed is pressed");
            try case.settle();
        }

        fn focus(case: *Self, path: []const u8) !void {
            var body = try case.get(path, atspi ++ "Component", "GrabFocus", .{}, "b");
            try expect(try body.boolean(), "what takes the focus gets it");
            try case.settle();
            try expect(try case.has_state(path, .focused), "and says that it has it");
        }

        fn number_of(case: *Self, path: []const u8, interface: []const u8, name: []const u8) !f64 {
            var held = try case.property(path, interface, name);
            const kind = held.next_type() orelse return error.Empty;
            return switch (kind[0]) {
                'd' => held.number(f64),
                'i' => @floatFromInt(try held.number(i32)),
                'u' => @floatFromInt(try held.number(u32)),
                else => error.NotANumber,
            };
        }

        /// What was told since the last time, one in each line, and forgets it.
        fn told(case: *Self) ![]const u8 {
            var lines: std.Io.Writer.Allocating = .init(case.arena());
            for (case.reader.news.items) |news| {
                try lines.writer.print("{s} {s} {d} {d} {s}\n", .{
                    news.member,
                    news.detail,
                    news.first,
                    news.second,
                    news.text,
                });
            }
            case.reader.forget_news();
            return lines.written();
        }

        fn expect_told(case: *Self, wanted: []const u8) !void {
            try case.settle();
            try std.testing.expectEqualStrings(wanted, try case.told());
        }
    };
}

/// The bits that `atspi-constants.h` gives them.
const State = enum(u6) {
    active = 1,
    checked = 4,
    collapsed = 5,
    editable = 7,
    expandable = 9,
    expanded = 10,
    focusable = 11,
    focused = 12,
    multi_line = 17,
    multiselectable = 18,
    selectable = 22,
    selected = 23,
    sensitive = 24,
    showing = 25,
    single_line = 26,
    checkable = 41,
    indeterminate = 32,
    required = 33,
    invalid_entry = 36,
};

fn expect(is_true: bool, comptime what: []const u8) !void {
    if (is_true) return;
    std.debug.print("accessibility: not so: {s}\n", .{what});
    return error.CheckFailed;
}

/// Goes through everything, as somebody who explores the window does.
fn explore(gpa: std.mem.Allocator) !void {
    var case: Case = undefined;
    try case.init(gpa, true);
    defer case.deinit(gpa);
    try expect(case.reader.embed_count == 1, "the app says once that it is there");
    var said: std.Io.Writer.Allocating = .init(case.arena());
    const At = struct { path: []const u8, parent: []const u8, index: i32, depth: u32 };
    var waiting: std.ArrayList(At) = .empty;
    try waiting.append(case.arena(), .{ .path = root_path, .parent = "", .index = -1, .depth = 0 });
    while (waiting.pop()) |at| {
        try said.writer.splatByteAll(' ', at.depth * 2);
        try describe(&case, at.path, &said.writer);
        var body = try case.get(at.path, atspi ++ "Accessible", "GetIndexInParent", .{}, "i");
        try std.testing.expectEqual(at.index, try body.number(i32));
        if (at.depth > 0) {
            var held = try case.property(at.path, atspi ++ "Accessible", "Parent");
            try std.testing.expectEqualStrings(at.parent, try case.reference(&held));
        }
        const children = try case.children_of(at.path);
        const count = try case.number_of(at.path, atspi ++ "Accessible", "ChildCount");
        try std.testing.expectEqual(@as(f64, @floatFromInt(children.len)), count);
        for (0..children.len) |back| {
            const index: i32 = @intCast(children.len - 1 - back);
            const child = children[@intCast(index)];
            var one = try case.get(at.path, atspi ++ "Accessible", "GetChildAtIndex", .{
                index,
            }, "(so)");
            try std.testing.expectEqualStrings(child, try case.reference(&one));
            try waiting.append(case.arena(), .{
                .path = child,
                .parent = at.path,
                .index = index,
                .depth = at.depth + 1,
            });
        }
    }
    try std.testing.expectEqualStrings(outline, said.written());
}

fn describe(case: *Case, path: []const u8, said: *std.Io.Writer) !void {
    try said.print("{s} \"{s}\"", .{ try case.role_of(path), try case.name_of(path) });
    const states = try case.states_of(path);
    for ([_]State{ .active, .checkable, .checked, .editable, .expandable, .focusable }) |state| {
        if (states >> @backingInt(state) & 1 != 0) try said.print(" {t}", .{state});
    }
    var body = try case.get(path, atspi ++ "Accessible", "GetInterfaces", .{}, "as");
    var list = try body.open(.array);
    try said.writeAll(" |");
    while (list.has_more()) {
        const interface = try list.string();
        if (std.mem.endsWith(u8, interface, ".Accessible")) continue;
        try said.print(" {s}", .{interface[atspi.len..]});
    }
    try said.writeByte('\n');
}

/// Readers throw away a number of another type than the one of the protocol, so each property has
/// to have its own: those of the files `Accessible.xml`, `Action.xml` and so on of AT-SPI.
fn expect_types(case: *Case) !void {
    const Typed = struct { []const u8, []const u8 };
    const button = [_]Typed{
        .{ "Accessible.version", "u" },      .{ "Accessible.Name", "s" },
        .{ "Accessible.Description", "s" },  .{ "Accessible.Parent", "(so)" },
        .{ "Accessible.ChildCount", "i" },   .{ "Accessible.Locale", "s" },
        .{ "Accessible.AccessibleId", "s" }, .{ "Accessible.HelpText", "s" },
        .{ "Action.version", "u" },          .{ "Action.NActions", "i" },
        .{ "Component.version", "u" },
    };
    const slider = [_]Typed{
        .{ "Value.version", "u" },      .{ "Value.MinimumValue", "d" },
        .{ "Value.MaximumValue", "d" }, .{ "Value.MinimumIncrement", "d" },
        .{ "Value.CurrentValue", "d" }, .{ "Value.Text", "s" },
    };
    const field = [_]Typed{
        .{ "Text.version", "u" }, .{ "Text.CharacterCount", "i" }, .{ "Text.CaretOffset", "i" },
    };
    const app = [_]Typed{
        .{ "Application.version", "u" },          .{ "Application.ToolkitName", "s" },
        .{ "Application.Version", "s" },          .{ "Application.ToolkitVersion", "s" },
        .{ "Application.AtspiVersion", "s" },     .{ "Application.Id", "i" },
        .{ "Application.InterfaceVersion", "u" },
    };
    for ([_][]const u8{
        try case.find("button", "Press me"),
        try case.find("slider", "Level"),
        try case.find("text field", "Name"),
        root_path,
    }, [_][]const Typed{ &button, &slider, &field, &app }) |path, all| for (all) |typed| {
        const dot = std.mem.indexOfScalar(u8, typed[0], '.').?;
        const interface = try std.mem.concat(case.arena(), u8, &.{ atspi, typed[0][0..dot] });
        const held = try case.property(path, interface, typed[0][dot + 1 ..]);
        try std.testing.expectEqualStrings(typed[1], held.next_type() orelse return error.Empty);
    };
    const actions = atspi ++ "Action";
    const button_path = try case.find("button", "Press me");
    try std.testing.expectEqual(1, try case.number_of(button_path, actions, "NActions"));
}

/// Each control is used from the outside, and the window is not touched.
fn use(gpa: std.mem.Allocator) !void {
    var case: Case = undefined;
    try case.init(gpa, true);
    defer case.deinit(gpa);
    const stage = &case.stage;
    const s = stage.state();
    try expect_types(&case);
    try case.press(try case.find("button", "Press me"));
    try expect(stage.state().pressed == 1, "the button is pressed");
    const check_box = try case.find("check box", "Wifi");
    try case.press(check_box);
    try expect(stage.read(s.check_box).state.is_on, "the box is checked");
    try expect(try case.has_state(check_box, .checked), "and says so");
    try case.press(try case.find("switch", "Dark"));
    try expect(stage.read(s.switch_).state.is_on, "the switch is on");
    try case.press(try case.find("radio button", "Large"));
    try expect(stage.read(s.radio).state.chosen == 2, "one of the group is chosen");

    const select = try case.find("combo box", "Drink");
    try expect(!try case.has_state(select, .expanded), "the select is closed");
    try case.press(select);
    try expect(try case.has_state(select, .expanded), "it opens");
    const latte = try case.find("list item", "Latte");
    try std.testing.expectEqualStrings("4 of 6", try place_of(&case, latte));
    try case.press(latte);
    try expect(stage.read(s.select).state.chosen == 3, "an option of the list is chosen");
    try expect(!try case.has_state(select, .expanded), "it closes");
    try std.testing.expectEqualStrings("Latte", try attribute(&case, select, "valuetext"));
    try case.expect_failure(latte, atspi ++ "Accessible", "GetRole", .{}, "UnknownObject");

    const slider = try case.find("slider", "Level");
    const value = atspi ++ "Value";
    try std.testing.expectEqual(40, try case.number_of(slider, value, "CurrentValue"));
    try std.testing.expectEqual(0, try case.number_of(slider, value, "MinimumValue"));
    try std.testing.expectEqual(100, try case.number_of(slider, value, "MaximumValue"));
    try case.focus(slider);
    case.reader.forget_news();
    try stage.keys(&.{"right"});
    try case.expect_told("PropertyChange accessible-value 0 0 \n");
    try std.testing.expectEqual(41, try case.number_of(slider, value, "CurrentValue"));

    // By voice: a number, and not so many steps.
    const slider_interface: []const u8 = value;
    const current: []const u8 = "CurrentValue";
    _ = try case.get(slider, properties, "Set", .{ slider_interface, current, @as(f64, 75) }, "");
    try std.testing.expectEqual(75, stage.read(s.slider).state.value);
    try std.testing.expectEqual(75, try case.number_of(slider, value, current));
    const lowest: []const u8 = "MinimumValue";
    const wrong = .{ slider_interface, lowest, @as(f64, 1) };
    try case.expect_failure(slider, properties, "Set", wrong, "NotSupported");
}

/// What the controls of gpuzi do not say by themselves, and an app does.
const Sheet = struct {
    const View = Page;
    const name = "Sheet";
    const options: gpuzi.Ui.Options = .{ .entities = &.{.of(Page, 1)} };
    const size: gpuzi.Size = .{ .width = 300, .height = 200 };

    fn create(ui: *gpuzi.Ui, _: std.mem.Allocator) !gpuzi.Entity(Page) {
        return ui.inner.store.create(Page, .{});
    }

    const Page = struct {
        state: struct { is_later: bool = false } = .{},

        pub fn go_on(page: *Page, context: *gpuzi.Context(Page)) void {
            page.state.is_later = true;
            context.notify();
        }

        pub fn describe(
            page: *const Page,
            _: *const gpuzi.Context(Page),
            builder: *gpuzi.Builder,
        ) !void {
            try builder.open(.{ .style = .{ .grow = 1 } });
            try add_table(builder);
            try builder.open(.{});
            try builder.say(.{ .role = .tree, .name = "Folders" });
            try builder.leaf(.{ .text = .{ .bytes = "src" } });
            try builder.say(.{
                .role = .tree_item,
                .level = 2,
                .states = .{ .can_open = true, .is_chosen = true },
            });
            builder.close();
            try builder.leaf(.{ .text = .{ .bytes = "Send" } });
            try builder.say(.{
                .role = .button,
                .description = "To everybody in the list",
                .shortcut = "Ctrl+Enter",
                .id = "send",
            });
            const is_later = page.state.is_later;
            const alert = if (is_later) "The disk is full" else "No network";
            try builder.leaf(.{ .text = .{ .bytes = alert } });
            try builder.say(.{ .role = .alert });
            try builder.leaf(.{ .text = .{ .bytes = if (is_later) "Saved" else "Saving" } });
            try builder.say(.{ .role = .status });
            try builder.leaf(.{});
            try builder.say(.{
                .role = .number_field,
                .name = "Heat",
                .value = .{ .now = 2, .max = 3, .step = 1, .text = "medium" },
                .states = .{ .is_required = true, .is_wrong = true, .is_read_only = true },
            });
            try builder.leaf(.{ .text = .{ .bytes = "All" } });
            try builder.say(.{ .role = .check_box, .states = .{ .is_mixed = true } });
            builder.close();
        }

        fn add_table(builder: *gpuzi.Builder) !void {
            try builder.open(.{});
            try builder.say(.{
                .role = .table,
                .name = "Sums",
                .cells = .{ .rows = 900, .columns = 2 },
                .states = .{ .is_multiple = true },
            });
            try builder.open(.{ .style = .{ .direction = .row } });
            try builder.say(.{ .role = .table_row });
            try builder.leaf(.{ .text = .{ .bytes = "Total" } });
            try builder.say(.{ .role = .row_header, .cell = .{ .row = 41, .column = 0 } });
            try builder.leaf(.{ .text = .{ .bytes = "12" } });
            try builder.say(.{ .role = .cell, .cell = .{ .row = 41, .column = 1 } });
            builder.close();
            builder.close();
        }
    };
};

/// Tables, trees and what is said besides the name.
fn read_sheet(gpa: std.mem.Allocator) !void {
    var case: CaseOf(Sheet) = undefined;
    try case.init(gpa, true);
    defer case.deinit(gpa);
    const table = try case.find("table", "Sums");
    const cell = try case.find("cell", "12");
    const item = try case.find("tree item", "src");
    const button = try case.find("button", "Send");
    const heat = try case.find("number field", "Heat");
    for ([_]struct { []const u8, []const u8, []const u8 }{
        .{ table, "rowcount", "900" },
        .{ table, "colcount", "2" },
        .{ cell, "rowindex", "42" },
        .{ cell, "colindex", "2" },
        .{ item, "level", "2" },
        .{ button, "keyshortcuts", "Ctrl+Enter" },
        .{ heat, "valuetext", "medium" },
        .{ try case.find("alert", "No network"), "live", "assertive" },
    }) |wanted| {
        try std.testing.expectEqualStrings(wanted[2], try attribute(&case, wanted[0], wanted[1]));
    }
    for ([_]struct { []const u8, []const u8 }{
        .{ "Description", "To everybody in the list" },
        .{ "AccessibleId", "send" },
    }) |wanted| {
        var body = try case.property(button, atspi ++ "Accessible", wanted[0]);
        try std.testing.expectEqualStrings(wanted[1], try body.string());
    }
    try std.testing.expectEqual(1, try case.number_of(heat, atspi ++ "Value", "MinimumIncrement"));
    try expect(try case.has_state(table, .multiselectable), "several rows may be chosen");
    try expect(try case.has_state(item, .selected), "the folder is chosen");
    try expect(try case.has_state(item, .collapsed), "and closed");
    try expect(try case.has_state(heat, .required), "it has to be filled");
    try expect(try case.has_state(heat, .invalid_entry), "it is wrong");
    try expect(!try case.has_state(heat, .editable), "it is only read");
    const box = try case.find("check box", "All");
    try expect(try case.has_state(box, .indeterminate), "some of them are checked");

    // What is urgent interrupts what is being read, and the rest waits for its turn.
    try case.settle();
    case.reader.forget_news();
    _ = case.stage.ui.inner.store.dispatch(case.stage.root.on(.go_on));
    try case.settle();
    const news = try case.told();
    for ([_][]const u8{
        "Announcement  2 0 The disk is full\n",
        "Announcement  1 0 Saved\n",
    }) |wanted| {
        if (std.mem.find(u8, news, wanted) != null) continue;
        std.debug.print("accessibility: \"{s}\" is not in:\n{s}", .{ wanted, news });
        return error.CheckFailed;
    }
}

fn place_of(case: anytype, path: []const u8) ![]const u8 {
    return std.fmt.allocPrint(case.arena(), "{s} of {s}", .{
        try attribute(case, path, "posinset"),
        try attribute(case, path, "setsize"),
    });
}

fn attribute(case: anytype, path: []const u8, wanted: []const u8) ![]const u8 {
    var body = try case.get(path, atspi ++ "Accessible", "GetAttributes", .{}, "a{ss}");
    var list = try body.open(.array);
    while (list.has_more()) {
        var entry = try list.open(.entry);
        const name = try entry.string();
        const value = try entry.string();
        if (std.mem.eql(u8, name, wanted)) return case.arena().dupe(u8, value);
    }
    return error.NoAttribute;
}

/// What is written in a field, letter by letter and all at once.
fn write(gpa: std.mem.Allocator) !void {
    var case: Case = undefined;
    try case.init(gpa, true);
    defer case.deinit(gpa);
    const stage = &case.stage;
    const text = atspi ++ "Text";
    const field = try case.find("text field", "Name");
    case.reader.forget_news();
    try case.focus(field);
    try case.expect_told("StateChanged focused 1 0 \n");
    try std.testing.expectEqualStrings("Name", try attribute(&case, field, "placeholder-text"));
    try stage.type_text("Ada");
    try stage.run(&.{letter("ñ")});
    try case.expect_told("TextChanged insert 0 1 A\nTextCaretMoved  1 0 \n" ++
        "TextChanged insert 1 1 d\nTextCaretMoved  2 0 \n" ++
        "TextChanged insert 2 1 a\nTextCaretMoved  3 0 \n" ++
        "TextChanged insert 3 1 ñ\nTextCaretMoved  4 0 \n");
    try expect_text(&case, field, 0, -1, "Adañ");
    try expect_text(&case, field, 3, 2, "a");
    try std.testing.expectEqual(4, try case.number_of(field, text, "CharacterCount"));
    var code = try case.get(field, text, "GetCharacterAtOffset", .{@as(i32, 3)}, "i");
    try std.testing.expectEqual('ñ', try code.number(i32));

    var moved = try case.get(field, text, "SetCaretOffset", .{@as(i32, 1)}, "b");
    try expect(try moved.boolean(), "the caret moves");
    try case.expect_told("TextCaretMoved  1 0 \n");
    var chosen = try case.get(field, text, "SetSelection", .{
        @as(i32, 0),
        @as(i32, 1),
        @as(i32, 3),
    }, "b");
    try expect(try chosen.boolean(), "letters are selected");
    try case.expect_told("TextSelectionChanged  0 0 \nTextCaretMoved  3 0 \n");
    var selection = try case.get(field, text, "GetSelection", .{@as(i32, 0)}, "ii");
    try std.testing.expectEqual(1, try selection.number(i32));
    try std.testing.expectEqual(3, try selection.number(i32));
    try stage.type_text("X");
    try case.expect_told("TextChanged delete 1 2 da\nTextChanged insert 1 1 X\n" ++
        "TextSelectionChanged  0 0 \nTextCaretMoved  2 0 \n");

    // A field with rows, and where the letters are.
    const area = try case.find("text area", "Notes");
    try case.focus(area);
    try stage.type_text("One two. No");
    try stage.keys(&.{"enter"});
    try stage.type_text("three");
    try case.settle();
    const letters = [_]struct { i32, u32, []const u8 }{
        .{ 0, 0, "0 1 O" },
        .{ 5, 1, "4 9 two. " },
        .{ 2, 2, "0 9 One two. " },
        .{ 2, 3, "0 12 One two. No\n" },
        .{ 14, 3, "12 17 three" },
        .{ 14, 4, "12 17 three" },
        .{ 17, 3, "12 17 three" },
        .{ 99, 0, "17 17 " },
    };
    for (letters) |wanted| {
        var body = try case.get(area, text, "GetStringAtOffset", .{ wanted[0], wanted[1] }, "sii");
        const piece = try body.string();
        const start = try body.number(i32);
        const got = try std.fmt.allocPrint(case.arena(), "{d} {d} {s}", .{
            start,
            try body.number(i32),
            piece,
        });
        try std.testing.expectEqualStrings(wanted[2], got);
    }
    try expect_places(&case, area);
}

fn letter(comptime written: []const u8) gpuzi.testing.Input {
    return .{ .key_pressed = .{
        .key = @fromBackingInt(30),
        .text = gpuzi.testing.KeyText.of(written).?,
    } };
}

fn expect_text(case: *Case, path: []const u8, start: i32, end: i32, wanted: []const u8) !void {
    var body = try case.get(path, atspi ++ "Text", "GetText", .{ start, end }, "s");
    try std.testing.expectEqualStrings(wanted, try body.string());
}

/// Where the window has it, against what the reader is told.
fn expect_places(case: *Case, area: []const u8) !void {
    const in_window: u32 = 1;
    const component = atspi ++ "Component";
    const wanted = case.stage.ui.inner.frame_of(.main).bounds(.{
        .view = case.stage.state().area.view(),
        .key = gpuzi.TextArea.key,
    }).?;
    var body = try case.get(area, component, "GetExtents", .{in_window}, "(iiii)");
    var box = try body.open(.structure);
    const x = try box.number(i32);
    const y = try box.number(i32);
    try std.testing.expectEqual(@as(i32, @intFromFloat(@round(wanted.x))), x);
    try std.testing.expectEqual(@as(i32, @intFromFloat(@round(wanted.y))), y);
    // The last letter, and which one is in the middle of it.
    var last = try case.get(area, atspi ++ "Text", "GetCharacterExtents", .{
        @as(i32, 16),
        in_window,
    }, "iiii");
    const left = try last.number(i32);
    const top = try last.number(i32);
    const width = try last.number(i32);
    const middle: [2]i32 = .{
        left + @divTrunc(width, 2) - 1,
        top + @divTrunc(try last.number(i32), 2),
    };
    try expect(left > x and top > y, "a letter of the second row is inside");
    // Also in its right half, where a click would put the caret after it.
    for ([_]i32{ middle[0], left + @divTrunc(3 * width, 4) }) |across| {
        var offset = try case.get(area, atspi ++ "Text", "GetOffsetAtPoint", .{
            across,
            middle[1],
            in_window,
        }, "i");
        try std.testing.expectEqual(16, try offset.number(i32));
    }
    var found = try case.get(area, component, "GetAccessibleAtPoint", .{
        middle[0],
        middle[1],
        in_window,
    }, "(so)");
    try std.testing.expectEqualStrings(area, try case.reference(&found));
}

/// Nothing of what is written in a field for passwords is told, nor that something was.
fn keep_secret(gpa: std.mem.Allocator) !void {
    var case: Case = undefined;
    try case.init(gpa, true);
    defer case.deinit(gpa);
    const stage = &case.stage;
    try set_private(stage, true);
    const field = try case.find("text field", "Name");
    try case.focus(field);
    case.reader.forget_news();
    try stage.type_text("Ada");
    try case.expect_told("");
    var role = try case.get(field, atspi ++ "Accessible", "GetRole", .{}, "u");
    try expect(try role.number(u32) == 40, "it says that it is for a password");
    try case.expect_failure(field, atspi ++ "Text", "GetText", .{
        @as(i32, 0),
        @as(i32, -1),
    }, "UnknownInterface");
    try expect(std.mem.eql(u8, "Ada", stage.read(stage.state().field).text()), "it is written");
    // Shown, hidden and shown again, what was written meanwhile is not told either.
    try set_private(stage, false);
    try case.settle();
    try set_private(stage, true);
    try stage.type_text("XY");
    case.reader.forget_news();
    try set_private(stage, false);
    try case.expect_told("TextCaretMoved  5 0 \n");
    try stage.type_text("Z");
    try case.expect_told("TextChanged insert 5 1 Z\nTextCaretMoved  6 0 \n");
}

fn set_private(stage: anytype, is_private: bool) !void {
    {
        var lease = stage.ui.lease(stage.state().field).?;
        defer lease.release();
        lease.value.data.options.is_private = is_private;
        lease.context.notify();
    }
    try stage.run(&.{});
}

/// Nobody who reads: one question, and nothing else for as long as it stays so.
fn silence(gpa: std.mem.Allocator) !void {
    var case: Case = undefined;
    try case.init(gpa, false);
    defer case.deinit(gpa);
    try case.stage.keys(&.{ "tab", "enter", "tab", "space", "tab", "enter" });
    try case.settle();
    // The greeting of the bus, what to be told of, and whether somebody reads.
    try expect(case.reader.session_count == 3, "one question to the desktop");
    try expect(case.reader.readers.state == .closed, "and no other connection");
    const ping = try case.reader.ping_session();
    try case.settle();
    try expect(case.reader.session_answered == ping, "whoever asks is answered");
    const hello = "ChildrenChanged add 0 0 \nActivate  0 0 \nStateChanged active 1 0 \n" ++
        "StateChanged focused 1 0 \n";
    for (1..4) |times| {
        try case.reader.enable(true);
        try case.expect_told(hello);
        try expect(case.reader.embed_count == times, "a reader that starts hears of the app");
        try case.stage.run(&.{.focus_lost});
        try case.reader.serve();
        try std.testing.expectEqualStrings(
            "Deactivate  0 0 \nStateChanged active 0 0 \n",
            try case.told(),
        );
        try case.reader.enable(false);
        try case.settle();
        try expect(case.reader.readers.state == .closed, "and nothing more once it ends");
    }
}

/// A registry that answers nonsense, which may be any program that took its name. The app leaves,
/// and comes back with the next reader.
fn wrong_welcome(gpa: std.mem.Allocator) !void {
    var case: Case = undefined;
    try case.init(gpa, false);
    defer case.deinit(gpa);
    var times: u32 = 0;
    for ([_]@TypeOf(case.reader.welcome){ .no_path, .no_text }) |welcome| {
        case.reader.welcome = welcome;
        try case.reader.enable(true);
        for (0..8) |_| {
            try case.stage.run(&.{});
            try case.reader.serve();
        }
        times += 1;
        try expect(case.reader.embed_count == times, "it asks once and not for ever");
        try expect(!case.stage.ui.inner.sources.voice.?.is_heard(), "it is not among readers");
        try case.stage.keys(&.{ "tab", "enter" });
        try case.reader.enable(false);
        try case.settle();
    }
    case.reader.welcome = .right;
    try case.reader.enable(true);
    try case.settle();
    _ = try case.find("button", "Press me");
}

/// A desktop that cannot say whether somebody reads, but where.
fn told_where(gpa: std.mem.Allocator) !void {
    var case: Case = undefined;
    try case.init(gpa, null);
    defer case.deinit(gpa);
    try expect(case.reader.embed_count == 1, "the app goes where it was told");
    try expect(case.reader.session_count == 3, "and asks nobody for the place");
    _ = try case.find("button", "Press me");
}

/// Questions that make no sense, and more of them than a turn answers.
fn refuse(gpa: std.mem.Allocator) !void {
    var case: Case = undefined;
    try case.init(gpa, true);
    defer case.deinit(gpa);
    const accessible = atspi ++ "Accessible";
    const button = try case.find("button", "Press me");
    const field = try case.find("text field", "Name");
    for ([_][]const u8{ "/", nothing_path, "/org/a11y/atspi/accessible/3" }) |path| {
        try case.expect_failure(path, accessible, "GetRole", .{}, "UnknownObject");
    }
    const cache = "/org/a11y/atspi/cache";
    try case.expect_failure(cache, atspi ++ "Cache", "GetItems", .{}, "UnknownMethod");
    try case.expect_failure(button, atspi ++ "Text", "GetText", .{
        @as(i32, 0),
        @as(i32, 1),
    }, "UnknownInterface");
    try case.expect_failure(button, "org.example.Other", "GetRole", .{}, "UnknownInterface");
    try case.expect_failure(button, accessible, "GetEverything", .{}, "UnknownMethod");
    try case.expect_failure(button, accessible, "GetChildAtIndex", .{}, "InvalidArgs");
    const wrong: []const u8 = "one";
    try case.expect_failure(field, atspi ++ "Text", "GetText", .{ wrong, wrong }, "InvalidArgs");
    // Nobody but the desktop knows where on the screen the window is.
    const component = atspi ++ "Component";
    try case.expect_failure(button, component, "GetExtents", .{@as(u32, 0)}, "NotSupported");
    try case.expect_failure(button, component, "GetExtents", .{@as(u32, 9)}, "InvalidArgs");
    const property: []const u8 = "Name";
    const interface: []const u8 = accessible;
    try case.expect_failure(button, properties, "Get", .{ interface, wrong }, "UnknownProperty");
    try case.expect_failure(button, properties, "Set", .{
        interface,
        property,
        wrong,
    }, "NotSupported");

    const reader = &case.reader;
    const before = reader.answer_count;
    for (0..150) |_| {
        var draft = reader.ask(button, accessible, "GetRole", "");
        try reader.send(&draft);
    }
    for ([_]u32{ 64, 128, 150, 150 }) |count| {
        try case.stage.run(&.{});
        try reader.serve();
        try std.testing.expectEqual(count, reader.answer_count - before);
    }
}

/// A reader that asks and does not listen. The app goes on, and answers when it does.
fn never_listens(gpa: std.mem.Allocator) !void {
    var case: Case = undefined;
    try case.init(gpa, true);
    defer case.deinit(gpa);
    const window = (try case.children_of(root_path))[0];
    const button = case.stage.state().button.view();
    const reader = &case.reader;
    const before = reader.answer_count;
    const questions = 900;
    for (0..questions) |_| {
        var draft = reader.ask(window, atspi ++ "Accessible", "GetChildren", "");
        try reader.send(&draft);
    }
    for (0..20) |_| {
        reader.readers.flush();
        try case.stage.run(&.{});
    }
    try expect(case.stage.ui.inner.sources.voice.?.bus.is_crowded(), "nobody takes the answers");
    try case.stage.click(button, gpuzi.controls_key);
    try expect(case.stage.state().pressed == 1, "the app goes on");
    for (0..40) |_| {
        reader.readers.flush();
        try reader.serve();
        try case.stage.run(&.{});
    }
    try std.testing.expectEqual(questions, reader.answer_count - before);
}

const seeds = 200;
const steps = 30;

/// A reader that asks anything of anything while a person uses the window. Every question gets one
/// answer.
fn anything(gpa: std.mem.Allocator, seed: u64) !void {
    var case: Case = undefined;
    try case.init(gpa, true);
    defer case.deinit(gpa);
    var source: std.Random.DefaultPrng = .init(seed);
    const random = source.random();
    var paths: std.ArrayList([]const u8) = .empty;
    try paths.append(case.arena(), root_path);
    try paths.append(case.arena(), nothing_path);
    // What it knows gets old, as the window changes.
    var known: usize = 0;
    while (known < paths.items.len) : (known += 1) {
        if (std.mem.eql(u8, paths.items[known], nothing_path)) continue;
        try paths.appendSlice(case.arena(), try case.children_of(paths.items[known]));
    }
    var asked: u32 = case.reader.answer_count;
    for (0..steps) |_| {
        for (0..random.uintLessThan(u32, 12)) |_| {
            try ask_anything(&case.reader, random, paths.items);
            asked += 1;
        }
        const inputs = [_]gpuzi.testing.Input{
            letter("x"),
            letter("ñ"),
            .pointer_left,
            .focus_lost,
            .{ .pointer_entered = .{
                .x = random.float(f32) * 460,
                .y = random.float(f32) * 380,
            } },
            .{ .button_pressed = .left },
            .{ .button_released = .left },
        };
        try case.stage.run(inputs[random.uintLessThan(usize, inputs.len)..][0..1]);
        try case.reader.serve();
    }
    try case.settle();
    if (case.reader.answer_count != asked) return error.NotAnsweredOnce;
}

fn ask_anything(reader: *Reader, random: std.Random, paths: []const []const u8) !void {
    const interfaces = [_][]const u8{
        "Accessible", "Action", "Application", "Component", "Text", "Value", "Other",
    };
    const members = [_][]const u8{
        "GetChildAtIndex", "GetChildren",         "GetIndexInParent", "GetAttributes",
        "GetState",        "GetRelationSet",      "GetInterfaces",    "GetApplication",
        "DoAction",        "GetActions",          "GetName",          "GetLocale",
        "GetExtents",      "GetPosition",         "Contains",         "GetAccessibleAtPoint",
        "GrabFocus",       "GetText",             "GetSelection",     "SetSelection",
        "SetCaretOffset",  "AddSelection",        "RemoveSelection",  "GetStringAtOffset",
        "GetRangeExtents", "GetCharacterExtents", "GetOffsetAtPoint", "GetCharacterAtOffset",
        "GetAttributeRun", "GetNSelections",      "GetSize",          "GetLayer",
    };
    const path = paths[random.uintLessThan(usize, paths.len)];
    const interface = interfaces[random.uintLessThan(usize, interfaces.len)];
    var name: [64]u8 = undefined;
    const whole_name = try std.fmt.bufPrint(&name, atspi ++ "{s}", .{interface});
    if (random.uintLessThan(u32, 4) == 0) {
        const names = [_][]const u8{ "Name", "Parent", "ChildCount", "CaretOffset", "Id", "No" };
        const is_all = random.boolean();
        var draft = reader.ask(path, properties, if (is_all) "GetAll" else "Get", "ss");
        draft.values.string(whole_name);
        draft.values.string(names[random.uintLessThan(usize, names.len)]);
        return reader.send(&draft);
    }
    const signatures = [_][]const u8{ "", "i", "u", "ii", "iu", "iii", "iiu", "iiiu", "s" };
    const signature = signatures[random.uintLessThan(usize, signatures.len)];
    const member = members[random.uintLessThan(usize, members.len)];
    var draft = reader.ask(path, whole_name, member, signature);
    for (signature) |kind| switch (kind) {
        'i' => draft.values.number(i32, any_number(random)),
        'u' => draft.values.number(u32, random.uintLessThan(u32, 6)),
        else => draft.values.string("word"),
    };
    try reader.send(&draft);
}

fn any_number(random: std.Random) i32 {
    return switch (random.uintLessThan(u32, 10)) {
        0 => std.math.minInt(i32),
        1 => std.math.maxInt(i32),
        2 => -1,
        3 => random.intRangeAtMost(i32, 0, 500),
        else => random.intRangeAtMost(i32, 0, 6),
    };
}

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const words = try init.minimal.args.toSlice(arena);
    var ledger_path: ?[]const u8 = null;
    if (words.len == 3 and std.mem.eql(u8, words[1], "--ledger")) {
        ledger_path = words[2];
    } else if (words.len != 1) return error.WrongArguments;
    var debug: std.heap.DebugAllocator(.{}) = .init;
    const gpa = debug.allocator();
    try explore(gpa);
    std.debug.print("accessibility: the gallery is explored without seeing it\n", .{});
    try use(gpa);
    try read_sheet(gpa);
    try write(gpa);
    try keep_secret(gpa);
    std.debug.print("accessibility: its controls are used, and its fields written\n", .{});
    try silence(gpa);
    try wrong_welcome(gpa);
    try told_where(gpa);
    try refuse(gpa);
    try never_listens(gpa);
    std.debug.print("accessibility: silent without a reader, and no question is too much\n", .{});
    for (0..seeds) |seed| anything(gpa, seed) catch |failure| {
        std.debug.print("accessibility: with seed {d}\n", .{seed});
        return failure;
    };
    std.debug.print("accessibility: {d} readers that ask anything\n", .{seeds});
    if (debug.deinit() == .leak) return error.MemoryLeaked;
    const checks = [_][]const u8{"accessibility.gallery"};
    if (ledger_path) |path| try ledger.write(init.io, path, &checks);
}
