//! The icon of the app in the tray of a Linux desktop, over D-Bus: a `StatusNotifierItem`, which
//! the tray finds by a name of its own on the bus. What is in it is in `TrayBooks`, and the
//! desktop asks for it and draws it.

const std = @import("std");
const stdx = @import("stdx");
const system = @import("system.zig");
const Bus = @import("bus/bus.zig").Bus;
const Message = @import("bus/envelope.zig").Message;
const Serial = @import("bus/envelope.zig").Serial;
const Owner = @import("bus/owner.zig").Owner;
const Reader = @import("bus/reader.zig").Reader;
const TrayBooks = @import("tray.zig").TrayBooks;
const Writer = @import("bus/writer.zig").Writer;
const tray_menu = @import("tray_menu.zig");
const assert = stdx.assert;

const service = "org.freedesktop.DBus";
const properties = service ++ ".Properties";
/// Who has the list of the icons. It is not the tray itself, which there may be several of.
pub const watcher = "org.kde.StatusNotifierWatcher";
const watcher_path = "/StatusNotifierWatcher";
const interface = "org.kde.StatusNotifierItem";
const path = "/StatusNotifierItem";
/// Where the menu is of an icon that has none.
const no_menu_path = "/NO_DBUSMENU";
/// What the bus answers to who asks for a name.
const name_is_ours = 1;
const name_was_ours = 4;
/// Do not wait for the name.
const no_queue = 4;

/// What the bus has to hear at the start.
pub const rules = [_][]const u8{
    "type='signal',sender='" ++ service ++ "',interface='" ++ service ++
        "',member='NameOwnerChanged',arg0='" ++ watcher ++ "'",
    "type='signal',sender='" ++ watcher ++ "',interface='" ++ watcher ++ "'",
};

const Property = enum {
    Category,
    Id,
    Title,
    Status,
    WindowId,
    IconName,
    IconPixmap,
    ToolTip,
    ItemIsMenu,
    Menu,
};

/// The most bytes of the answers that have all of it: the picture, and each entry with the names of
/// its properties.
pub fn answer_size(options: stdx.TrayOptions) u32 {
    const side: u32 = options.side_max;
    const texts = 2 * options.text_bytes_max;
    const entries: u32 = options.entries_max;
    return (4 << 10) + 4 * side * side + 2 * texts + 256 * entries;
}

pub const TrayItem = struct {
    step: Step = .off,
    /// Of the question that waits for an answer.
    serial: ?Serial = null,
    watcher_owner: Owner = .{},
    /// The app has a name on the bus only for its icon. To give it back is the one way to take
    /// the icon away.
    has_name: bool = false,
    has_tray: bool = false,
    said: Marks = .{},
    revision: u32 = 1,

    const Step = enum {
        /// Nobody knows of the icon.
        off,
        asks_name,
        registers,
        asks_tray,
        /// In the list, and `has_tray` says whether somebody shows it.
        listed,
        /// There is no list, and there may be one later.
        waits,
    };

    /// What the desktop was told of last.
    const Marks = struct {
        picture: u64 = 0,
        title: u64 = 0,
        menu: u64 = 0,
        is_menu: bool = false,

        fn of(books: *const TrayBooks) Marks {
            const shown = &(books.shown orelse return .{});
            const hash = std.hash.Wyhash.hash;
            var menu: std.hash.Wyhash = .init(0);
            for (books.shown_entries()) |entry| switch (entry) {
                .line => menu.update("-"),
                .system => unreachable,
                .menu => |inside| {
                    menu.update(inside.title[0 .. inside.title.len + 1]);
                    menu.update(std.mem.asBytes(&@as(u64, inside.items.len)));
                },
                .action => |action| {
                    menu.update(action.title[0 .. action.title.len + 1]);
                    const mark: stdx.TrayNews = .choice(action.action);
                    menu.update(std.mem.asBytes(&mark));
                    menu.update(&.{@intFromBool(action.is_checked)});
                    menu.update(&.{@intFromBool(action.is_disabled)});
                },
            };
            return .{
                .picture = hash(shown.picture.side, shown.picture.bytes),
                .title = hash(0, shown.title),
                .menu = menu.final(),
                .is_menu = is_menu(shown),
            };
        }
    };

    /// Whether a click opens the menu. The app hears it otherwise.
    fn is_menu(shown: *const stdx.Tray) bool {
        return shown.click == .opens_menu and shown.menu.len > 0;
    }

    /// The books have an icon, a new one or another. The app hears later whether it is seen.
    pub fn show(item: *TrayItem, bus: *Bus, books: *TrayBooks) void {
        assert(books.shown != null);
        switch (item.step) {
            .off => item.ask_name(bus, books),
            // What they have then is asked for later.
            .asks_name, .registers, .asks_tray => {},
            .waits => books.say_place(false),
            .listed => {
                item.tell_changes(bus, books);
                books.say_place(item.has_tray);
            },
        }
    }

    /// The books have none any more.
    pub fn hide(item: *TrayItem, bus: *Bus) void {
        if (item.step == .off) return;
        // The bus answers in order, so a name that was only asked for is given back too.
        if (item.has_name or item.step == .asks_name) {
            var draft = call_bus(bus, "ReleaseName", "s");
            var room: [name_max]u8 = undefined;
            draft.values.string(own_name(&room));
            // Without room for it the icon goes when the app ends.
            _ = draft.send() catch null;
            item.has_name = false;
            item.step = .off;
            item.serial = null;
        } else if (item.step == .listed) {
            item.say(bus, "NewStatus", "Passive");
        }
        item.said = .{};
    }

    /// The bus is gone, and with it the icon.
    pub fn give_up(item: *TrayItem, books: *TrayBooks) void {
        item.* = .{ .revision = item.revision };
        if (books.shown != null) books.say_place(false);
    }

    const name_max = 64;

    fn own_name(room: *[name_max]u8) []const u8 {
        const process = system.process_id();
        return std.fmt.bufPrint(room, interface ++ "-{d}-1", .{process}) catch unreachable;
    }

    fn call_bus(bus: *Bus, member: []const u8, signature: []const u8) Bus.Draft {
        return bus.start(.{
            .kind = .call,
            .destination = service,
            .path = "/org/freedesktop/DBus",
            .interface = service,
            .member = member,
            .signature = signature,
        });
    }

    fn ask_name(item: *TrayItem, bus: *Bus, books: *TrayBooks) void {
        var draft = call_bus(bus, "RequestName", "su");
        var room: [name_max]u8 = undefined;
        draft.values.string(own_name(&room));
        draft.values.number(u32, no_queue);
        item.wait(.asks_name, &draft) catch return books.say_place(false);
    }

    fn wait(item: *TrayItem, step: Step, draft: *Bus.Draft) error{NotSent}!void {
        item.serial = try draft.send();
        item.step = step;
    }

    /// Without a name of its own, as in a sandbox, the list takes the one of the connection.
    fn register(item: *TrayItem, bus: *Bus, books: *const TrayBooks) error{NotSent}!void {
        // Whoever hears of the icon asks for all of it, so only what changes later is told.
        item.said = .of(books);
        var draft = bus.start(.{
            .kind = .call,
            .destination = watcher,
            .path = watcher_path,
            .interface = watcher,
            .member = "RegisterStatusNotifierItem",
            .signature = "s",
        });
        var room: [name_max]u8 = undefined;
        draft.values.string(if (item.has_name) own_name(&room) else path);
        try item.wait(.registers, &draft);
    }

    fn ask_tray(item: *TrayItem, bus: *Bus) error{NotSent}!void {
        var draft = bus.start(.{
            .kind = .call,
            .destination = watcher,
            .path = watcher_path,
            .interface = properties,
            .member = "Get",
            .signature = "ss",
        });
        draft.values.string(watcher);
        draft.values.string("IsStatusNotifierHostRegistered");
        try item.wait(.asks_tray, &draft);
    }

    /// True when it was the answer to a question of here.
    pub fn hear_answer(
        item: *TrayItem,
        bus: *Bus,
        books: *TrayBooks,
        message: *const Message,
    ) bool {
        if (!message.head.answers(item.serial)) return false;
        item.serial = null;
        item.go_on(bus, books, message) catch item.miss(books);
        return true;
    }

    fn go_on(item: *TrayItem, bus: *Bus, books: *TrayBooks, message: *const Message) !void {
        const is_good = message.head.kind == .reply;
        var body = message.body;
        switch (item.step) {
            .asks_name => {
                const answer: u32 = if (is_good) body.number(u32) catch 0 else 0;
                item.has_name = answer == name_is_ours or answer == name_was_ours;
                try item.register(bus, books);
            },
            .registers => {
                if (!is_good) return error.NoList;
                item.watcher_owner.keep(message.head.sender);
                try item.ask_tray(bus);
            },
            .asks_tray => {
                var held = if (is_good) body.open(.variant) catch null else null;
                // Who has a list and does not say it is a tray itself.
                item.has_tray = if (held) |*some| some.boolean() catch true else true;
                item.step = .listed;
                if (books.shown == null) return item.say(bus, "NewStatus", "Passive");
                // It may have changed since it was asked for.
                item.tell_changes(bus, books);
                books.say_place(item.has_tray);
            },
            .off, .listed, .waits => return error.NotAsked,
        }
    }

    fn miss(item: *TrayItem, books: *TrayBooks) void {
        item.step = .waits;
        item.has_tray = false;
        if (books.shown != null) books.say_place(false);
    }

    /// The list went to another program, or nobody has it now.
    pub fn hear_owner(item: *TrayItem, bus: *Bus, books: *TrayBooks, owner: []const u8) void {
        item.watcher_owner.keep(owner);
        // An icon without a name of its own that the app does not want is not listed again.
        if (item.step == .off or item.step == .asks_name) return;
        if (books.shown == null) {
            item.* = .{ .revision = item.revision };
        } else if (owner.len == 0) {
            item.serial = null;
            item.miss(books);
        } else item.register(bus, books) catch item.miss(books);
    }

    /// A tray came or went. Another one may still be there, so the list is asked.
    pub fn hear_signal(item: *TrayItem, bus: *Bus, message: *const Message) void {
        if (item.step != .listed or !item.watcher_owner.said(&message.head)) return;
        const has_come = message.is_signal(watcher, "StatusNotifierHostRegistered");
        const has_gone = message.is_signal(watcher, "StatusNotifierHostUnregistered");
        // Without room it stays as it was said last.
        if (has_come or has_gone) item.ask_tray(bus) catch return;
    }

    // What the desktop is told.

    fn tell_changes(item: *TrayItem, bus: *Bus, books: *const TrayBooks) void {
        const now: Marks = .of(books);
        const before = item.said;
        item.said = now;
        const is_new = before.title == 0 and before.picture == 0;
        if (is_new) item.say(bus, "NewStatus", "Active");
        if (now.title != before.title) {
            item.say(bus, "NewTitle", null);
            item.say(bus, "NewToolTip", null);
        }
        if (now.picture != before.picture) item.say(bus, "NewIcon", null);
        if (now.is_menu != before.is_menu) item.say(bus, "NewMenu", null);
        if (now.menu == before.menu) return;
        item.revision +%= 1;
        var draft = bus.start(.{
            .kind = .signal,
            .path = tray_menu.path,
            .interface = tray_menu.interface,
            .member = "LayoutUpdated",
            .signature = "ui",
        });
        draft.values.number(u32, item.revision);
        draft.values.number(i32, 0);
        // It asks again when it opens the menu.
        _ = draft.send() catch return;
    }

    fn say(_: *const TrayItem, bus: *Bus, member: []const u8, status: ?[]const u8) void {
        var draft = bus.start(.{
            .kind = .signal,
            .path = path,
            .interface = interface,
            .member = member,
            .signature = if (status != null) "s" else "",
        });
        if (status) |word| draft.values.string(word);
        // What it shows is old until the next change.
        _ = draft.send() catch return;
    }

    // What the desktop asks.

    /// The word for a window to come to the front, which comes before the click that needs it.
    pub const Called = struct { word: ?[]const u8 = null };

    /// Null when it was about something else, or cannot be answered.
    pub fn hear_call(
        item: *TrayItem,
        bus: *Bus,
        books: *TrayBooks,
        id: []const u8,
        message: *const Message,
    ) Reader.Error!?Called {
        const head = &message.head;
        if (item.step == .off or message.is_cut) return null;
        const is_menu_path = std.mem.eql(u8, head.path, tray_menu.path);
        if (!is_menu_path and !std.mem.eql(u8, head.path, path)) return null;
        const own = if (is_menu_path) tray_menu.interface else interface;
        const is_property = std.mem.eql(u8, head.interface, properties);
        if (!is_property and !std.mem.eql(u8, head.interface, own)) return null;
        if (!is_property and !is_menu_path) return hear_person(bus, books, message);
        const asked: Asked = .{ .books = books, .id = id };
        const menu: tray_menu.Menu = .{ .books = books, .revision = item.revision };
        const is_heard = if (!is_property)
            try menu.hear_call(bus, message)
        else if (is_menu_path)
            try answer_property(tray_menu.Property, own, bus, message, {})
        else
            try answer_property(Property, own, bus, message, asked);
        return if (is_heard) .{} else null;
    }

    fn hear_person(bus: *Bus, books: *TrayBooks, message: *const Message) Reader.Error!?Called {
        const known = enum { Activate, SecondaryActivate, Scroll, ProvideXdgActivationToken };
        var body = message.body;
        var called: Called = .{};
        switch (std.meta.stringToEnum(known, message.head.member) orelse return null) {
            .Activate => {
                const shown = &(books.shown orelse return null);
                // Some trays only open the menu once they hear that nothing else happens.
                if (is_menu(shown)) return null;
                books.press();
            },
            .SecondaryActivate, .Scroll => {},
            .ProvideXdgActivationToken => called.word = try body.string(),
        }
        var draft = bus.reply(&message.head, "");
        _ = draft.send() catch return null;
        return called;
    }

    const Asked = struct { books: *const TrayBooks, id: []const u8 };

    /// One of them, or all.
    fn answer_property(
        comptime Known: type,
        name: []const u8,
        bus: *Bus,
        message: *const Message,
        asked: anytype,
    ) Reader.Error!bool {
        var body = message.body;
        if (!std.mem.eql(u8, try body.string(), name)) return false;
        const put = if (Known == Property) put_property else put_property_of_menu;
        if (std.mem.eql(u8, message.head.member, "Get")) {
            const which = std.meta.stringToEnum(Known, try body.string()) orelse return false;
            var draft = bus.reply(&message.head, "v");
            put(&draft.values, asked, which);
            _ = draft.send() catch return false;
            return true;
        }
        if (!std.mem.eql(u8, message.head.member, "GetAll")) return false;
        var draft = bus.reply(&message.head, "a{sv}");
        const all = draft.values.open_array("{sv}");
        for (std.enums.values(Known)) |which| {
            draft.values.structure();
            draft.values.string(@tagName(which));
            put(&draft.values, asked, which);
        }
        draft.values.close_array(all);
        _ = draft.send() catch return false;
        return true;
    }

    fn put_property_of_menu(values: *Writer, _: void, which: tray_menu.Property) void {
        tray_menu.put_property(values, which);
    }

    /// Of an icon that the app does not want, whoever still asks hears that it is not seen.
    fn put_property(values: *Writer, asked: Asked, which: Property) void {
        const shown: ?*const stdx.Tray = if (asked.books.shown) |*some| some else null;
        const title = if (shown) |some| some.title else "";
        switch (which) {
            .Category => put_text(values, "ApplicationStatus"),
            .Id => put_text(values, asked.id),
            .Title => put_text(values, title),
            .Status => put_text(values, if (shown != null) "Active" else "Passive"),
            .WindowId => {
                values.variant("i");
                values.number(i32, 0);
            },
            .IconName => put_text(values, ""),
            .IconPixmap => {
                values.variant("a(iiay)");
                put_picture(values, if (shown) |some| &some.picture else null);
            },
            .ToolTip => {
                values.variant("(sa(iiay)ss)");
                values.structure();
                values.string("");
                put_picture(values, null);
                values.text(title);
                values.string("");
            },
            .ItemIsMenu => {
                values.variant("b");
                values.boolean(if (shown) |some| is_menu(some) else false);
            },
            .Menu => {
                values.variant("o");
                const has_menu = if (shown) |some| some.menu.len > 0 else false;
                values.path(if (has_menu) tray_menu.path else no_menu_path);
            },
        }
    }

    fn put_text(values: *Writer, text: []const u8) void {
        values.variant("s");
        values.text(text);
    }

    /// Here the first byte of a pixel is how much it covers.
    fn put_picture(values: *Writer, picture: ?*const stdx.WindowIcon.Pixels) void {
        const all = values.open_array("(iiay)");
        if (picture) |some| {
            values.structure();
            values.number(i32, @intCast(some.side));
            values.number(i32, @intCast(some.side));
            const bytes = values.open_array("y");
            var pixels = std.mem.window(u8, some.bytes, 4, 4);
            while (pixels.next()) |pixel| {
                values.number(u8, pixel[3]);
                for (pixel[0..3]) |byte| values.number(u8, byte);
            }
            values.close_array(bytes);
        }
        values.close_array(all);
    }
};
