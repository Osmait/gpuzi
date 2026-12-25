//! When the computer goes to sleep and wakes up, and whether it saves energy (ADR 0110). On Linux
//! both are said on the bus of the system, which is another one than that of the session.

const std = @import("std");
const Bus = @import("bus/bus.zig").Bus;
const Message = @import("bus/envelope.zig").Message;
const Serial = @import("bus/envelope.zig").Serial;
const Owner = @import("bus/owner.zig").Owner;
const PollList = @import("poll_list.zig").PollList;
const Reader = @import("bus/reader.zig").Reader;

/// What the app was not told yet. A sleep and the wake after it may arrive together, and both are
/// told, in that order.
pub const PowerNews = struct {
    fell_asleep: bool = false,
    woke: bool = false,
    is_saving: bool = false,
    saving_is_news: bool = false,

    pub fn sleep(news: *PowerNews, falls: bool) void {
        // It fell asleep again before anybody heard that it woke: one night is as good as two.
        if (falls) news.fell_asleep = true;
        news.woke = !falls;
    }

    pub fn save(news: *PowerNews, is_saving: bool) void {
        if (news.is_saving == is_saving) return;
        news.is_saving = is_saving;
        news.saving_is_news = true;
    }
};

const sleeper = "org.freedesktop.login1";
const sleeper_path = "/org/freedesktop/login1";
const sleeper_manager = sleeper ++ ".Manager";
const properties = "org.freedesktop.DBus.Properties";
const bus_name = "org.freedesktop.DBus";
const usual_address = "unix:path=/run/dbus/system_bus_socket";

/// The same service has had two names. The new one is asked first.
const Profiles = struct { name: []const u8, path: []const u8 };
const profiles = [_]Profiles{
    .{
        .name = "org.freedesktop.UPower.PowerProfiles",
        .path = "/org/freedesktop/UPower/PowerProfiles",
    },
    .{ .name = "net.hadess.PowerProfiles", .path = "/net/hadess/PowerProfiles" },
};

pub const Power = struct {
    bus: Bus,
    sleeper_asked: ?Serial = null,
    sleeper_owner: Owner = .{},
    profile_asked: ?Serial = null,
    /// Which of the two names is asked, or answered.
    profile_name: u8 = 0,
    profile_owner: Owner = .{},

    /// `address` is null for the bus that there is.
    pub fn init(allocator: std.mem.Allocator, address: ?[]const u8) error{OutOfMemory}!Power {
        var power: Power = .{ .bus = try .init(allocator, .{
            .in_size = 8 << 10,
            .out_size = 8 << 10,
        }) };
        const said = std.c.getenv("DBUS_SYSTEM_BUS_ADDRESS");
        const found = address orelse if (said) |some| std.mem.span(some) else usual_address;
        if (power.bus.connect(found)) power.greet();
        return power;
    }

    pub fn deinit(power: *Power, allocator: std.mem.Allocator) void {
        power.bus.deinit(allocator);
        power.* = undefined;
    }

    fn greet(power: *Power) void {
        inline for (.{ sleeper, profiles[0].name, profiles[1].name }) |name| {
            const member = if (name.ptr == sleeper.ptr) "PrepareForSleep" else "PropertiesChanged";
            for ([_][]const u8{
                "type='signal',sender='" ++ name ++ "',member='" ++ member ++ "'",
                "type='signal',sender='" ++ bus_name ++ "',member='NameOwnerChanged',arg0='" ++
                    name ++ "'",
                // All of it has room: nothing was sent before.
            }) |rule| power.bus.listen(rule) catch unreachable;
        }
        // What it answers does not matter, only who does.
        const whom: Profiles = .{ .name = sleeper, .path = sleeper_path };
        power.sleeper_asked = power.ask(whom, sleeper_manager, "PreparingForSleep") catch
            unreachable;
        power.ask_profile(0) catch unreachable;
    }

    fn ask_profile(power: *Power, which: u8) error{NotSent}!void {
        power.profile_name = which;
        const whom = profiles[which];
        power.profile_asked = try power.ask(whom, whom.name, "ActiveProfile");
    }

    fn ask(
        power: *Power,
        whom: Profiles,
        interface: []const u8,
        property: []const u8,
    ) error{NotSent}!Serial {
        var draft = power.bus.start(.{
            .kind = .call,
            .destination = whom.name,
            .path = whom.path,
            .interface = properties,
            .member = "Get",
            .signature = "ss",
        });
        draft.values.string(interface);
        draft.values.string(property);
        return draft.send();
    }

    pub fn prepare_wait(power: *Power, list: *PollList) void {
        power.bus.prepare_wait(list);
    }

    pub fn after_wait(power: *Power, list: *const PollList, news: *PowerNews) void {
        if (!power.bus.after_wait(list)) return;
        // A message of a type that nobody expected is let go.
        while (power.bus.next()) |message| power.hear(&message, news) catch continue;
    }

    fn hear(power: *Power, message: *const Message, news: *PowerNews) Reader.Error!void {
        const head = &message.head;
        var body = message.body;
        if (head.kind == .call) return power.bus.decline(message);
        if (head.reply_to != 0) return power.hear_answer(message, news);
        if (message.is_signal(sleeper_manager, "PrepareForSleep")) {
            if (power.sleeper_owner.said(head)) news.sleep(try body.boolean());
        } else if (message.is_signal(properties, "PropertiesChanged")) {
            if (!power.profile_owner.said(head)) return;
            if (!std.mem.eql(u8, try body.string(), profiles[power.profile_name].name)) return;
            var changed = try body.open(.array);
            while (changed.has_more()) {
                var pair = try changed.open(.entry);
                if (!std.mem.eql(u8, try pair.string(), "ActiveProfile")) continue;
                try hear_profile(&pair, news);
            }
        } else if (message.is_signal(bus_name, "NameOwnerChanged")) {
            if (!std.mem.eql(u8, head.sender, bus_name)) return;
            const name = try body.string();
            _ = try body.string();
            const owner = try body.string();
            if (std.mem.eql(u8, name, sleeper)) power.sleeper_owner.keep(owner);
            // It has both names, and one is enough.
            for (profiles, 0..) |each, which| if (std.mem.eql(u8, name, each.name)) {
                if (owner.len == 0) {
                    if (which != power.profile_name) continue;
                    power.profile_owner = .{};
                    news.save(false);
                } else if (power.profile_owner.size == 0 or which == power.profile_name) {
                    power.ask_profile(@intCast(which)) catch return;
                }
            };
        }
    }

    fn hear_answer(power: *Power, message: *const Message, news: *PowerNews) Reader.Error!void {
        const is_good = message.head.kind == .reply;
        var body = message.body;
        if (message.head.answers(power.sleeper_asked)) {
            power.sleeper_asked = null;
            if (is_good) power.sleeper_owner.keep(message.head.sender);
        } else if (message.head.answers(power.profile_asked)) {
            power.profile_asked = null;
            if (is_good) {
                power.profile_owner.keep(message.head.sender);
                return hear_profile(&body, news);
            }
            // A computer without either saves nothing that it could tell.
            if (power.profile_name + 1 < profiles.len) {
                power.ask_profile(power.profile_name + 1) catch return;
            }
        }
    }

    fn hear_profile(body: *Reader, news: *PowerNews) Reader.Error!void {
        var held = try body.open(.variant);
        news.save(std.mem.eql(u8, try held.string(), "power-saver"));
    }
};

test "power: a sleep and its end are told both, and a second sleep forgets the end of the first" {
    var news: PowerNews = .{};
    news.sleep(true);
    news.sleep(false);
    try std.testing.expect(news.fell_asleep and news.woke);
    news.sleep(true);
    try std.testing.expect(news.fell_asleep and !news.woke);
    news.save(false);
    try std.testing.expect(!news.saving_is_news);
    news.save(true);
    try std.testing.expect(news.saving_is_news);
}
