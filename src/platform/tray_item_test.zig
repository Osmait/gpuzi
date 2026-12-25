//! The test is the bus, the list of the icons and the tray, at the other end of the connection.

const std = @import("std");
const stdx = @import("stdx");
const system = @import("system.zig");
const Bus = @import("bus/bus.zig").Bus;
const Message = @import("bus/envelope.zig").Message;
const Reader = @import("bus/reader.zig").Reader;
const TrayBooks = @import("tray.zig").TrayBooks;
const TrayItem = @import("tray_item.zig").TrayItem;
const TwoEnds = @import("bus/two_ends.zig").TwoEnds;
const watcher = @import("tray_item.zig").watcher;
const expect = std.testing.expect;
const expect_equal = std.testing.expectEqual;
const expect_text = std.testing.expectEqualStrings;

const service = "org.freedesktop.DBus";
const icon = "org.kde.StatusNotifierItem";
const menu = "com.canonical.dbusmenu";
const list = ":1.3";
const tray = ":1.4";

const Entry = enum { show, sound, quit };
const sample: stdx.Tray = .{
    .title = "Notes",
    .picture = .{ .side = 1, .bytes = &.{ 1, 2, 3, 4 } },
    .menu = &.{
        .of("Show_it", Entry.show),
        .line,
        .{ .menu = .{ .title = "More", .items = &.{
            .{ .action = .{
                .title = "Sound",
                .action = .of(Entry.sound),
                .is_checked = true,
                .is_disabled = true,
            } },
        } } },
        .of("Quit", Entry.quit),
    },
};

const Case = struct {
    ends: TwoEnds,
    books: TrayBooks,
    item: TrayItem = .{},
    serial: u32 = 0,
    word: ?[]const u8 = null,
    /// Of the entries that `write_menu` wrote last. The first one is the menu itself.
    numbers: [16]i32 = undefined,
    number_count: u32 = 0,
    name: [64]u8 = undefined,

    fn init() !Case {
        var ends: TwoEnds = try .init();
        errdefer ends.deinit();
        return .{ .ends = ends, .books = try .init(std.testing.allocator, .{}) };
    }

    fn deinit(case: *Case) void {
        case.books.deinit(std.testing.allocator);
        case.ends.deinit();
    }

    fn show(case: *Case, shown: stdx.Tray) !void {
        try case.books.fill(shown);
        case.item.show(&case.ends.near, &case.books);
    }

    fn hide(case: *Case) !void {
        try case.books.fill(null);
        case.item.hide(&case.ends.near);
    }

    /// The next thing that the app says is this call.
    fn expect_call(case: *Case, interface: []const u8, member: []const u8) !Reader {
        const message = try case.ends.heard();
        try expect(message.is_call(interface, member));
        case.serial = message.head.serial;
        return message.body;
    }

    fn expect_signal(case: *Case, interface: []const u8, member: []const u8) !Reader {
        const message = try case.ends.heard();
        try expect_text(member, message.head.member);
        try expect(message.is_signal(interface, member));
        return message.body;
    }

    fn hear_answer(case: *Case) !void {
        const message = try case.ends.said();
        try expect(case.item.hear_answer(&case.ends.near, &case.books, &message));
    }

    fn answer_name(case: *Case, code: u32) !void {
        var draft = case.ends.answer(case.serial, service, "u");
        draft.values.number(u32, code);
        _ = try draft.send();
        try case.hear_answer();
    }

    /// Whoever has the list takes the icon, and says whether there is a tray. Returns the name that
    /// it was given.
    fn enlist(case: *Case, has_tray: bool) ![]const u8 {
        var body = try case.expect_call(watcher, "RegisterStatusNotifierItem");
        // The bytes of the message stay only until the next one.
        const name = try std.fmt.bufPrint(&case.name, "{s}", .{try body.string()});
        var draft = case.ends.answer(case.serial, list, "");
        _ = try draft.send();
        try case.hear_answer();
        try case.say_tray(has_tray);
        return name;
    }

    fn say_tray(case: *Case, has_tray: bool) !void {
        _ = try case.expect_call(service ++ ".Properties", "Get");
        var draft = case.ends.answer(case.serial, list, "v");
        draft.values.variant("b");
        draft.values.boolean(has_tray);
        _ = try draft.send();
        try case.hear_answer();
    }

    fn expect_news(case: *Case, what: ?stdx.TrayNews.What) !void {
        const news = case.books.next();
        const wanted = what orelse return expect_equal(null, news);
        try expect_equal(wanted, news.?.what);
        try expect(case.books.hears(news.?, false));
    }

    fn ask(
        case: *Case,
        path: []const u8,
        interface: []const u8,
        member: []const u8,
        signature: []const u8,
    ) Bus.Draft {
        return case.ends.start(.{
            .kind = .call,
            .path = path,
            .interface = interface,
            .member = member,
            .sender = tray,
            .signature = signature,
        });
    }

    fn ask_menu(case: *Case, member: []const u8, signature: []const u8) Bus.Draft {
        return case.ask("/StatusNotifierItem/Menu", menu, member, signature);
    }

    /// Null when the app does not answer it.
    fn answer_to(case: *Case, draft: *Bus.Draft) !?Message {
        const serial = try draft.send();
        const message = try case.ends.said();
        const called = case.item.hear_call(
            &case.ends.near,
            &case.books,
            "org.example.Notes",
            &message,
        ) catch null;
        case.word = (called orelse return null).word;
        const answer = try case.ends.heard();
        try expect_equal(.reply, answer.head.kind);
        try expect(answer.head.answers(serial));
        try expect_text(tray, answer.head.destination);
        return answer;
    }

    fn click_entry(case: *Case, number: i32, what: []const u8) !void {
        var draft = case.ask_menu("Event", "isvu");
        draft.values.number(i32, number);
        draft.values.string(what);
        draft.values.variant("i");
        draft.values.number(i32, 0);
        draft.values.number(u32, 7);
        try expect(try case.answer_to(&draft) != null);
    }

    /// The entries as the tray sees them, in one line: `[` and `]` around the ones of a menu.
    fn write_menu(case: *Case, from: i32, deepest: i32, room: []u8) ![]const u8 {
        var draft = case.ask_menu("GetLayout", "iias");
        draft.values.number(i32, from);
        draft.values.number(i32, deepest);
        draft.values.close_array(draft.values.open_array("s"));
        var body = (try case.answer_to(&draft)).?.body;
        try expect_equal(case.item.revision, try body.number(u32));
        var writer: std.Io.Writer = .fixed(room);
        case.number_count = 0;
        var levels: [stdx.menu_depth_max + 2]Reader = undefined;
        var level = try body.open(.structure);
        try write_entry(&writer, &level, &case.numbers, &case.number_count);
        levels[0] = try level.open(.array);
        var depth: usize = 1;
        while (depth > 0) {
            if (!levels[depth - 1].has_more()) {
                depth -= 1;
                try writer.writeByte(']');
                continue;
            }
            var held = try levels[depth - 1].open(.variant);
            var entry = try held.open(.structure);
            try write_entry(&writer, &entry, &case.numbers, &case.number_count);
            levels[depth] = try entry.open(.array);
            depth += 1;
        }
        return writer.buffered();
    }

    fn write_entry(writer: *std.Io.Writer, entry: *Reader, numbers: []i32, count: *u32) !void {
        numbers[count.*] = try entry.number(i32);
        count.* += 1;
        try writer.writeByte('[');
        try write_traits(writer, entry);
    }

    fn write_traits(writer: *std.Io.Writer, entry: *Reader) !void {
        var traits = try entry.open(.array);
        while (traits.has_more()) {
            var pair = try traits.open(.entry);
            const name = try pair.string();
            var held = try pair.open(.variant);
            try writer.print("{s}=", .{name});
            switch (held.next_type().?[0]) {
                's' => try writer.print("{s} ", .{try held.string()}),
                'b' => try writer.print("{} ", .{try held.boolean()}),
                'i' => try writer.print("{d} ", .{try held.number(i32)}),
                else => return error.UnknownTrait,
            }
        }
    }
};

/// One that is seen.
fn seen() !Case {
    var case: Case = try .init();
    errdefer case.deinit();
    try case.show(sample);
    _ = try case.expect_call(service, "RequestName");
    try case.answer_name(1);
    _ = try case.enlist(true);
    try case.expect_news(.shown);
    return case;
}

test "tray item: it is seen once the list has it and there is a tray" {
    var case: Case = try .init();
    defer case.deinit();
    try case.show(sample);
    var body = try case.expect_call(service, "RequestName");
    var room: [64]u8 = undefined;
    const name = try std.fmt.bufPrint(&room, icon ++ "-{d}-1", .{system.process_id()});
    try expect_text(name, try body.string());
    try expect_equal(4, try body.number(u32));
    try case.expect_news(null);
    try case.answer_name(1);
    try expect_text(name, try case.enlist(false));
    // It is in the list, and nobody draws it.
    try case.expect_news(.missing);
    for ([_]bool{ true, false }) |has_come| {
        const host = "StatusNotifierHost";
        const member = if (has_come) host ++ "Registered" else host ++ "Unregistered";
        // Another program says it first, which is of no use.
        for ([_][]const u8{ tray, list }) |sender| {
            var draft = case.ends.start(.{
                .kind = .signal,
                .path = "/StatusNotifierWatcher",
                .interface = watcher,
                .member = member,
                .sender = sender,
            });
            _ = try draft.send();
            const message = try case.ends.said();
            case.item.hear_signal(&case.ends.near, &message);
            if (sender.ptr == tray.ptr) try case.ends.expect_quiet();
        }
        try case.say_tray(has_come);
        try case.expect_news(if (has_come) .shown else .missing);
    }
    try case.ends.expect_quiet();
}

test "tray item: without a name of its own the list takes the connection" {
    var case: Case = try .init();
    defer case.deinit();
    try case.show(sample);
    _ = try case.expect_call(service, "RequestName");
    // Another process has it, as all of them have the same number in a sandbox.
    try case.answer_name(3);
    try expect_text("/StatusNotifierItem", try case.enlist(true));
    try case.expect_news(.shown);
    // There is no name to give back, so it says that it is not to be seen.
    try case.hide();
    var body = try case.expect_signal(icon, "NewStatus");
    try expect_text("Passive", try body.string());
    try case.show(sample);
    body = try case.expect_signal(icon, "NewStatus");
    try expect_text("Active", try body.string());
    try case.expect_news(.shown);
}

test "tray item: to take it away is to give its name back" {
    var case: Case = try seen();
    defer case.deinit();
    try case.hide();
    var body = try case.expect_call(service, "ReleaseName");
    try expect(std.mem.startsWith(u8, try body.string(), icon));
    try case.ends.expect_quiet();
    try case.expect_news(null);
    // Again, and away before the bus says whether the name is ours.
    try case.show(sample);
    _ = try case.expect_call(service, "RequestName");
    const asked = case.serial;
    try case.hide();
    _ = try case.expect_call(service, "ReleaseName");
    var draft = case.ends.answer(asked, service, "u");
    draft.values.number(u32, 1);
    _ = try draft.send();
    const message = try case.ends.said();
    try expect(!case.item.hear_answer(&case.ends.near, &case.books, &message));
    try case.ends.expect_quiet();
    var question = case.ask("/StatusNotifierItem", service ++ ".Properties", "GetAll", "s");
    question.values.string(icon);
    try expect_equal(null, try case.answer_to(&question));
}

test "tray item: a list that is not there may come later, and go away" {
    var case: Case = try .init();
    defer case.deinit();
    try case.show(sample);
    _ = try case.expect_call(service, "RequestName");
    try case.answer_name(1);
    _ = try case.expect_call(watcher, "RegisterStatusNotifierItem");
    try case.ends.refuse(case.serial);
    try case.hear_answer();
    try case.expect_news(.missing);
    try case.show(sample);
    try case.ends.expect_quiet();
    case.item.hear_owner(&case.ends.near, &case.books, list);
    _ = try case.enlist(true);
    try case.expect_news(.shown);
    case.item.hear_owner(&case.ends.near, &case.books, "");
    try case.expect_news(.missing);
    case.item.hear_owner(&case.ends.near, &case.books, list);
    _ = try case.enlist(true);
    try case.expect_news(.shown);
    case.item.give_up(&case.books);
    try case.expect_news(.missing);
}

test "tray item: only what changed is told" {
    var case: Case = try seen();
    defer case.deinit();
    var other = sample;
    try case.show(other);
    try case.ends.expect_quiet();
    other.title = "Notes, 2 new";
    try case.show(other);
    _ = try case.expect_signal(icon, "NewTitle");
    _ = try case.expect_signal(icon, "NewToolTip");
    try case.ends.expect_quiet();
    other.picture.bytes = &.{ 4, 3, 2, 1 };
    try case.show(other);
    _ = try case.expect_signal(icon, "NewIcon");
    try case.ends.expect_quiet();
    const before = case.item.revision;
    other.menu = &.{.of("Quit", Entry.quit)};
    try case.show(other);
    var body = try case.expect_signal(menu, "LayoutUpdated");
    try expect(try body.number(u32) != before);
    try expect_equal(0, try body.number(i32));
    try case.ends.expect_quiet();
    other.menu = &.{.{ .action = .{
        .title = "Quit",
        .action = .of(Entry.quit),
        .is_disabled = true,
    } }};
    try case.show(other);
    _ = try case.expect_signal(menu, "LayoutUpdated");
    other.click = .is_told;
    try case.show(other);
    _ = try case.expect_signal(icon, "NewMenu");
    try case.ends.expect_quiet();
}

test "tray item: what the tray reads of it" {
    var case: Case = try seen();
    defer case.deinit();
    var question = case.ask("/StatusNotifierItem", service ++ ".Properties", "GetAll", "s");
    question.values.string(icon);
    var body = (try case.answer_to(&question)).?.body;
    var all = try body.open(.array);
    var count: u32 = 0;
    while (all.has_more()) : (count += 1) {
        var pair = try all.open(.entry);
        const name = try pair.string();
        var held = try pair.open(.variant);
        const texts = [_][2][]const u8{
            .{ "Category", "ApplicationStatus" },
            .{ "Id", "org.example.Notes" },
            .{ "Title", "Notes" },
            .{ "Status", "Active" },
            .{ "Menu", "/StatusNotifierItem/Menu" },
        };
        for (texts) |text| if (std.mem.eql(u8, text[0], name)) {
            try expect_text(text[1], try held.string());
        };
        if (std.mem.eql(u8, name, "ItemIsMenu")) try expect(try held.boolean());
        if (!std.mem.eql(u8, name, "IconPixmap")) continue;
        var pictures = try held.open(.array);
        var picture = try pictures.open(.structure);
        try expect_equal(1, try picture.number(i32));
        try expect_equal(1, try picture.number(i32));
        var bytes = try picture.open(.array);
        // How much it covers comes first.
        for ([_]u8{ 4, 1, 2, 3 }) |byte| try expect_equal(byte, try bytes.number(u8));
        try expect(!bytes.has_more() and !pictures.has_more());
    }
    try expect_equal(10, count);
    question = case.ask("/StatusNotifierItem/Menu", service ++ ".Properties", "Get", "ss");
    question.values.string(menu);
    question.values.string("Version");
    body = (try case.answer_to(&question)).?.body;
    var held = try body.open(.variant);
    try expect_equal(3, try held.number(u32));
    for ([_][2][]const u8{ .{ icon, "Nothing" }, .{ "org.example.Other", "Title" } }) |asked| {
        question = case.ask("/StatusNotifierItem", service ++ ".Properties", "Get", "ss");
        question.values.string(asked[0]);
        question.values.string(asked[1]);
        try expect_equal(null, try case.answer_to(&question));
    }
}

test "tray item: a click opens the menu, or the app hears it" {
    var case: Case = try seen();
    defer case.deinit();
    var click = case.ask("/StatusNotifierItem", icon, "Activate", "ii");
    click.values.number(i32, 5);
    click.values.number(i32, 5);
    // The tray opens the menu when nobody answers this.
    try expect_equal(null, try case.answer_to(&click));
    try case.expect_news(null);
    var other = sample;
    other.click = .is_told;
    try case.show(other);
    _ = try case.expect_signal(icon, "NewMenu");
    var word = case.ask("/StatusNotifierItem", icon, "ProvideXdgActivationToken", "s");
    word.values.string("word-1");
    try expect(try case.answer_to(&word) != null);
    try expect_text("word-1", case.word.?);
    click = case.ask("/StatusNotifierItem", icon, "Activate", "ii");
    click.values.number(i32, 5);
    click.values.number(i32, 5);
    try expect(try case.answer_to(&click) != null);
    // The word of before is still good.
    try expect_equal(null, case.word);
    try case.expect_news(.pressed);
    var wheel = case.ask("/StatusNotifierItem", icon, "Scroll", "is");
    wheel.values.number(i32, 1);
    wheel.values.string("vertical");
    try expect(try case.answer_to(&wheel) != null);
    try case.expect_news(null);
}

test "tray menu: what is in it, as deep as the tray asks" {
    var case: Case = try seen();
    defer case.deinit();
    var room: [512]u8 = undefined;
    const more = "[label=More children-display=submenu ";
    const whole = "[children-display=submenu " ++
        "[label=Show__it enabled=true ]" ++ "[type=separator ]" ++
        more ++ "[label=Sound enabled=false toggle-type=checkmark toggle-state=1 ]]" ++
        "[label=Quit enabled=true ]]";
    try expect_text(whole, try case.write_menu(0, -1, &room));
    const inside = case.numbers[3];
    try expect_text("[children-display=submenu ]", try case.write_menu(0, 0, &room));
    const one_level = try case.write_menu(0, 1, &room);
    try expect(std.mem.find(u8, one_level, more ++ "]") != null);
    const one_menu = try case.write_menu(inside, -1, &room);
    try expect(std.mem.startsWith(u8, one_menu, more ++ "[label=Sound"));
    var question = case.ask_menu("GetProperty", "is");
    question.values.number(i32, inside);
    question.values.string("label");
    var body = (try case.answer_to(&question)).?.body;
    var held = try body.open(.variant);
    try expect_text("More", try held.string());
    question = case.ask_menu("GetGroupProperties", "aias");
    var numbers = question.values.open_array("i");
    question.values.number(i32, inside);
    question.values.number(i32, 77);
    question.values.close_array(numbers);
    question.values.close_array(question.values.open_array("s"));
    body = (try case.answer_to(&question)).?.body;
    var all = try body.open(.array);
    var one = try all.open(.structure);
    try expect_equal(inside, try one.number(i32));
    // Of one that is not there nothing is said.
    try expect(!all.has_more());
    question = case.ask_menu("AboutToShow", "i");
    question.values.number(i32, 0);
    body = (try case.answer_to(&question)).?.body;
    try expect(!try body.boolean());
    question = case.ask_menu("AboutToShowGroup", "ai");
    numbers = question.values.open_array("i");
    question.values.close_array(numbers);
    try expect_text("aiai", (try case.answer_to(&question)).?.head.signature);
    question = case.ask_menu("Dance", "");
    try expect_equal(null, try case.answer_to(&question));
}

test "tray menu: the app hears the entry that the person saw" {
    var case: Case = try seen();
    defer case.deinit();
    var room: [512]u8 = undefined;
    _ = try case.write_menu(0, -1, &room);
    const quit = case.numbers[5];
    // A gray one, a line, a menu, one that is not there and one that the mouse is only over.
    for ([_]i32{ case.numbers[4], case.numbers[2], case.numbers[3], 0, -1, quit + 1 }) |number| {
        try case.click_entry(number, "clicked");
    }
    try case.click_entry(quit, "hovered");
    try case.expect_news(null);
    try case.click_entry(quit, "clicked");
    try expect_equal(stdx.TrayNews.choice(.of(Entry.quit)), case.books.next().?);
    try case.expect_news(.chosen);
    // The menu changes while the person chooses, and another entry is in that place.
    var other = sample;
    other.menu = &.{ .line, .line, .line, .of("Delete", Entry.show), .of("Delete", Entry.show) };
    try case.show(other);
    _ = try case.expect_signal(menu, "LayoutUpdated");
    try case.click_entry(quit, "clicked");
    try case.expect_news(null);
    _ = try case.write_menu(0, -1, &room);
    var draft = case.ask_menu("EventGroup", "a(isvu)");
    const several = draft.values.open_array("(isvu)");
    for ([_]i32{ case.numbers[1], case.numbers[4] }) |number| {
        draft.values.structure();
        draft.values.number(i32, number);
        draft.values.string("clicked");
        draft.values.variant("s");
        draft.values.string("");
        draft.values.number(u32, 0);
    }
    draft.values.close_array(several);
    try expect(try case.answer_to(&draft) != null);
    try case.expect_news(.chosen);
    try case.expect_news(null);
}
