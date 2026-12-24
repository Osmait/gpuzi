//! The passwords that an app keeps in the desktop, with the Secret Service of Linux (ADR 0111):
//! GNOME Keyring, KWallet, KeePassXC and others answer it on the bus of the session.
//!
//! One question at a time. Each one is a few calls, and each call waits for the answer of the one
//! before. The desktop may ask the person for a password of its own in the middle, which takes as
//! long as they like.

const std = @import("std");
const stdx = @import("stdx");
const Bus = @import("bus/bus.zig").Bus;
const Message = @import("bus/envelope.zig").Message;
const Owner = @import("bus/owner.zig").Owner;
const Reader = @import("bus/reader.zig").Reader;
const Writer = @import("bus/writer.zig").Writer;
const SecretAsked = stdx.SecretAsked;
const SecretAnswer = stdx.SecretAnswer;
const assert = stdx.assert;

pub const service = "org.freedesktop.secrets";
const service_path = "/org/freedesktop/secrets";
const interface = "org.freedesktop.Secret.Service";
const collection = "org.freedesktop.Secret.Collection";
const item = "org.freedesktop.Secret.Item";
const prompt = "org.freedesktop.Secret.Prompt";
const properties = "org.freedesktop.DBus.Properties";
/// Where whatever the person uses for this keeps what is new.
const collection_path = "/org/freedesktop/secrets/aliases/default";
/// The path that says that there is none.
const no_path = "/";
/// The names of what is searched. Those of GPUI, so that an app finds what it kept before.
const place_key = "url";
const account_key = "username";

/// The account and the secret of the question that is asked or answered, with a zero between them:
/// what `stdx.Secret.parse` reads.
pub const Room = struct {
    bytes: [stdx.secret_told_max]u8 = undefined,
    account_size: u16 = 0,
    secret_size: u16 = 0,

    /// False when it does not fit.
    pub fn put(room: *Room, account: []const u8, secret: []const u8) bool {
        if (account.len > stdx.secret_account_max or secret.len > stdx.secret_max) return false;
        @memcpy(room.bytes[0..account.len], account);
        room.bytes[account.len] = 0;
        @memcpy(room.bytes[account.len + 1 ..][0..secret.len], secret);
        room.account_size = @intCast(account.len);
        room.secret_size = @intCast(secret.len);
        return true;
    }

    pub fn account_of(room: *const Room) []const u8 {
        return room.bytes[0..room.account_size];
    }

    pub fn secret_of(room: *const Room) []const u8 {
        return room.told()[room.account_size + 1 ..];
    }

    pub fn told(room: *const Room) []const u8 {
        return room.bytes[0 .. room.account_size + 1 + room.secret_size];
    }

    pub fn wipe(room: *Room) void {
        std.crypto.secureZero(u8, &room.bytes);
        // The zero between two that are empty is one of them.
        room.account_size = 0;
        room.secret_size = 0;
    }
};

const Path = struct {
    bytes: [256]u8 = undefined,
    size: u16 = 0,

    fn keep(path: *Path, text: []const u8) error{NotSent}!void {
        if (text.len > path.bytes.len) return error.NotSent;
        @memcpy(path.bytes[0..text.len], text);
        path.size = @intCast(text.len);
    }

    fn slice(path: *const Path) []const u8 {
        return path.bytes[0..path.size];
    }
};

pub const Secrets = struct {
    state: State = .idle,
    kind: SecretAsked.Kind = .find,
    answer: SecretAnswer = .failed,
    room: Room = .{},
    place: [stdx.secret_place_max]u8 = undefined,
    place_size: u16 = 0,
    /// Of the call that waits for its answer.
    serial: u32 = 0,
    /// With whom the secrets are passed. It lasts as long as the connection.
    session: Path = .{},
    found: Path = .{},
    /// What the desktop asks the person.
    asking: Path = .{},
    /// The program that answers, so that no other one says that the person agreed.
    owner: Owner = .{},

    const State = enum {
        idle,
        opens_session,
        searches,
        unlocks,
        reads_account,
        reads_secret,
        keeps,
        forgets,
        /// The person is asked, and then what waited goes on.
        asks_to_unlock,
        asks_to_keep,
        asks_to_forget,
        answered,
        /// Something else than this bus looks for it: a Mac, or a script.
        elsewhere,
    };

    /// False when another question waits for its answer, and then nothing happens.
    pub fn ask(secrets: *Secrets, bus: *Bus, asked: SecretAsked) bool {
        if (secrets.state != .idle) return false;
        secrets.kind = asked.kind;
        if (!asked.is_good() or !secrets.room.put(asked.account, asked.secret)) {
            secrets.end(.failed);
            return true;
        }
        @memcpy(secrets.place[0..asked.place.len], asked.place);
        secrets.place_size = @intCast(asked.place.len);
        secrets.begin(bus) catch secrets.end(.failed);
        return true;
    }

    fn begin(secrets: *Secrets, bus: *Bus) error{NotSent}!void {
        if (secrets.session.size > 0) return secrets.start(bus);
        var draft = call(bus, service_path, interface, "OpenSession", "sv");
        draft.values.string("plain");
        draft.values.variant("s");
        draft.values.string("");
        try secrets.wait(.opens_session, &draft);
    }

    fn start(secrets: *Secrets, bus: *Bus) error{NotSent}!void {
        secrets.found.size = 0;
        var draft = call(bus, service_path, interface, "SearchItems", "a{ss}");
        const wanted = draft.values.open_array("{ss}");
        write_pair(&draft.values, place_key, secrets.place[0..secrets.place_size]);
        draft.values.close_array(wanted);
        try secrets.wait(.searches, &draft);
    }

    fn write_pair(values: *Writer, key: []const u8, value: []const u8) void {
        values.structure();
        values.string(key);
        values.string(value);
    }

    fn unlock(secrets: *Secrets, bus: *Bus, path: []const u8) error{NotSent}!void {
        var draft = call(bus, service_path, interface, "Unlock", "ao");
        const paths = draft.values.open_array("o");
        draft.values.path(path);
        draft.values.close_array(paths);
        try secrets.wait(.unlocks, &draft);
    }

    /// Nothing is locked any more.
    fn go_on(secrets: *Secrets, bus: *Bus) error{NotSent}!void {
        switch (secrets.kind) {
            .find => {
                var draft = call(bus, secrets.found.slice(), properties, "Get", "ss");
                draft.values.string(item);
                draft.values.string("Attributes");
                try secrets.wait(.reads_account, &draft);
            },
            .forget => {
                var draft = call(bus, secrets.found.slice(), item, "Delete", "");
                try secrets.wait(.forgets, &draft);
            },
            .keep => try secrets.keep(bus),
        }
    }

    fn keep(secrets: *Secrets, bus: *Bus) error{NotSent}!void {
        var draft = call(bus, collection_path, collection, "CreateItem", "a{sv}(oayays)b");
        const values = &draft.values;
        const fields = values.open_array("{sv}");
        const place = secrets.place[0..secrets.place_size];
        values.option(item ++ ".Label", .{ .string = place });
        values.structure();
        values.string(item ++ ".Attributes");
        values.variant("a{ss}");
        const attributes = values.open_array("{ss}");
        write_pair(values, place_key, place);
        write_pair(values, account_key, secrets.room.account_of());
        values.close_array(attributes);
        values.close_array(fields);
        values.structure();
        values.path(secrets.session.slice());
        values.close_array(values.open_array("y"));
        const bytes = values.open_array("y");
        for (secrets.room.secret_of()) |byte| values.number(u8, byte);
        values.close_array(bytes);
        values.string("application/octet-stream");
        // In the place of the one that there was.
        values.boolean(true);
        try secrets.wait(.keeps, &draft);
    }

    fn read_secret(secrets: *Secrets, bus: *Bus) error{NotSent}!void {
        var draft = call(bus, secrets.found.slice(), item, "GetSecret", "o");
        draft.values.path(secrets.session.slice());
        try secrets.wait(.reads_secret, &draft);
    }

    fn call(
        bus: *Bus,
        path: []const u8,
        whose: []const u8,
        member: []const u8,
        signature: []const u8,
    ) Bus.Draft {
        return bus.start(.{
            .kind = .call,
            .destination = service,
            .path = path,
            .interface = whose,
            .member = member,
            .signature = signature,
        });
    }

    fn wait(secrets: *Secrets, state: State, draft: *Bus.Draft) error{NotSent}!void {
        secrets.serial = try draft.send();
        secrets.state = state;
    }

    pub fn end(secrets: *Secrets, answer: SecretAnswer) void {
        if (answer != .done or secrets.kind != .find) secrets.room.wipe();
        secrets.answer = answer;
        secrets.state = .answered;
        secrets.serial = 0;
    }

    /// The app heard it.
    pub fn close(secrets: *Secrets) void {
        assert(secrets.state == .answered or secrets.state == .elsewhere);
        secrets.room.wipe();
        secrets.state = .idle;
    }

    /// Whoever kept them is gone, or the bus is.
    pub fn give_up(secrets: *Secrets) void {
        secrets.session.size = 0;
        switch (secrets.state) {
            .idle, .answered, .elsewhere => {},
            else => secrets.end(.failed),
        }
    }

    /// Whether the answer was for this.
    pub fn hear(secrets: *Secrets, bus: *Bus, message: *const Message) bool {
        const head = &message.head;
        if (secrets.serial == 0) return false;
        if (head.reply_to != 0) {
            if (head.reply_to != secrets.serial) return false;
            secrets.owner.keep(head.sender);
            if (head.kind != .reply) {
                // One that forgot who we are is asked from the start the next time.
                secrets.session.size = 0;
                secrets.end(.failed);
                return true;
            }
        } else {
            if (!message.is_signal(prompt, "Completed")) return false;
            if (!std.mem.eql(u8, head.path, secrets.asking.slice())) return false;
            if (!secrets.owner.said(head)) return true;
        }
        secrets.advance(bus, message) catch secrets.end(.failed);
        return true;
    }

    fn advance(
        secrets: *Secrets,
        bus: *Bus,
        message: *const Message,
    ) (Reader.Error || error{NotSent})!void {
        var body = message.body;
        if (message.is_cut) return error.NotSent;
        const is_answer = message.head.reply_to != 0;
        switch (secrets.state) {
            .idle, .answered, .elsewhere => unreachable,
            .opens_session => {
                try body.skip();
                try secrets.session.keep(try body.string());
                try secrets.start(bus);
            },
            .searches => {
                const is_open = try secrets.find_first(&body);
                const is_locked = !is_open and try secrets.find_first(&body);
                if (secrets.kind == .keep) return secrets.unlock(bus, collection_path);
                if (is_open) return secrets.go_on(bus);
                if (is_locked) return secrets.unlock(bus, secrets.found.slice());
                secrets.end(if (secrets.kind == .forget) .done else .nothing);
            },
            .unlocks => {
                try body.skip();
                if (try secrets.asks_person(bus, .asks_to_unlock, &body)) return;
                try secrets.go_on(bus);
            },
            .reads_account => {
                try secrets.keep_account(&body);
                try secrets.read_secret(bus);
            },
            .reads_secret => try secrets.keep_secret(&body),
            .keeps => {
                const kept = try body.string();
                if (try secrets.asks_person(bus, .asks_to_keep, &body)) return;
                try secrets.forget_other(bus, kept);
            },
            .forgets => {
                if (!try secrets.asks_person(bus, .asks_to_forget, &body)) secrets.end(.done);
            },
            .asks_to_unlock, .asks_to_keep, .asks_to_forget => {
                // It says that it is asking. What the person did comes later.
                if (is_answer) return;
                if (try body.boolean()) return secrets.end(.refused);
                switch (secrets.state) {
                    .asks_to_unlock => try secrets.go_on(bus),
                    .asks_to_keep => {
                        var kept = try body.open(.variant);
                        try secrets.forget_other(bus, try kept.string());
                    },
                    else => secrets.end(.done),
                }
            },
        }
    }

    /// A place has one account. The one that it had before was another item, unless its name was
    /// the same.
    fn forget_other(secrets: *Secrets, bus: *Bus, kept: []const u8) error{NotSent}!void {
        const other = secrets.found.slice();
        if (other.len == 0 or std.mem.eql(u8, other, kept)) return secrets.end(.done);
        var draft = call(bus, other, item, "Delete", "");
        try secrets.wait(.forgets, &draft);
    }

    fn find_first(secrets: *Secrets, body: *Reader) (Reader.Error || error{NotSent})!bool {
        var paths = try body.open(.array);
        if (!paths.has_more()) return false;
        try secrets.found.keep(try paths.string());
        return true;
    }

    /// Whether the desktop has to ask the person first.
    fn asks_person(
        secrets: *Secrets,
        bus: *Bus,
        state: State,
        body: *Reader,
    ) (Reader.Error || error{NotSent})!bool {
        const path = try body.string();
        if (std.mem.eql(u8, path, no_path)) return false;
        try secrets.asking.keep(path);
        var draft = call(bus, secrets.asking.slice(), prompt, "Prompt", "s");
        draft.values.string("");
        try secrets.wait(state, &draft);
        return true;
    }

    /// The account goes to the start of the room, and the secret after it.
    fn keep_account(secrets: *Secrets, body: *Reader) (Reader.Error || error{NotSent})!void {
        var held = try body.open(.variant);
        var attributes = try held.open(.array);
        secrets.room.wipe();
        while (attributes.has_more()) {
            var pair = try attributes.open(.entry);
            const key = try pair.string();
            const value = try pair.string();
            if (!std.mem.eql(u8, key, account_key)) continue;
            if (!secrets.room.put(value, "")) return error.NotSent;
        }
    }

    fn keep_secret(secrets: *Secrets, body: *Reader) (Reader.Error || error{NotSent})!void {
        var told = try body.open(.structure);
        try told.skip();
        try told.skip();
        var bytes = try told.open(.array);
        const room = &secrets.room;
        while (bytes.has_more()) {
            if (room.secret_size == stdx.secret_max) return error.NotSent;
            room.bytes[room.account_size + 1 + room.secret_size] = try bytes.number(u8);
            room.secret_size += 1;
        }
        secrets.end(.done);
    }
};
