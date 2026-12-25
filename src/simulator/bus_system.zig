//! Drives `platform.Bus` without a socket. The other side writes messages with code of its own, in
//! either order of bytes, and they arrive in pieces of any size. Some are too long for us, and some
//! arrive spoiled: then anything may be heard, but nothing that breaks the rules.

const std = @import("std");
const platform = @import("platform");
const stdx = @import("stdx");
const model = @import("bus_model.zig");

/// Longer than any message that the model writes.
const message_max = 16 << 10;
const stream_max = 64 << 10;
const waiting_max = 64;

pub const BusSystem = struct {
    pub const name = "bus";
    pub const checks = [_][]const u8{
        "messages_arrive_as_they_were_sent",
        "what_is_written_follows_the_specification",
        "spoiled_messages_break_no_rule",
    };
    pub const Event = union(enum) {
        /// The other side writes one.
        say: struct { seed: u32, is_big: bool },
        /// So many bytes arrive.
        arrive: u32,
        /// A byte on its way is another one.
        spoil: struct { at: u32, bits: u8 },
        hear,
        send: u32,
        flush,
    };
    pub const Options = struct { in_size: u32, out_size: u32 };
    pub const Situation = enum {
        heard_whole,
        heard_cut,
        heard_other_order_of_bytes,
        lost_with_its_head,
        heard_after_spoiled,
        left_the_spoiled,
        sent,
        sent_without_room,
    };

    const Expected = struct {
        head_hash: u64,
        values: u64,
        head_size: u32,
        size: u32,
        is_big: bool,
    };

    bus: platform.Bus,
    /// What the other side wrote and has not arrived.
    stream: []u8,
    stream_size: u32 = 0,
    expected: [waiting_max]Expected = undefined,
    expected_count: u32 = 0,
    is_spoiled: bool = false,
    scratch: []u8,
    situations: *std.EnumArray(Situation, u64),

    pub fn random_options(prng: *stdx.Prng) Options {
        return .{ .in_size = prng.between(600, 3_000), .out_size = prng.between(600, 6_000) };
    }

    pub fn init(
        arena: std.mem.Allocator,
        options: Options,
        situations: *std.EnumArray(Situation, u64),
    ) !BusSystem {
        var bus: platform.Bus = try .init(arena, .{
            .in_size = options.in_size,
            .out_size = options.out_size,
        });
        bus.state = .open;
        return .{
            .bus = bus,
            .stream = try arena.alloc(u8, stream_max),
            .scratch = try arena.alloc(u8, message_max),
            .situations = situations,
        };
    }

    pub fn random_event(system: *const BusSystem, prng: *stdx.Prng) Event {
        return switch (prng.below(100)) {
            0...24 => .{ .say = .{ .seed = @truncate(prng.next()), .is_big = prng.chance(30) } },
            25...49 => .{ .arrive = if (prng.chance(30)) prng.below(20) else prng.below(2_000) },
            50...79 => .hear,
            80...91 => .{ .send = @truncate(prng.next()) },
            92...98 => .flush,
            else => .{ .spoil = .{
                .at = prng.below(@max(1, system.stream_size)),
                .bits = @intCast(prng.between(1, 255)),
            } },
        };
    }

    pub fn simpler(event: Event) ?Event {
        return switch (event) {
            .say => |said| if (said.seed == 0) null else .{
                .say = .{ .seed = said.seed / 2, .is_big = said.is_big },
            },
            .arrive => |size| if (size == 0) null else .{ .arrive = size / 2 },
            .spoil => |spoiled| if (spoiled.at == 0) null else .{
                .spoil = .{ .at = spoiled.at / 2, .bits = spoiled.bits },
            },
            .send => |seed| if (seed == 0) null else .{ .send = seed / 2 },
            .hear, .flush => null,
        };
    }

    fn note(system: *BusSystem, situation: Situation) void {
        system.situations.getPtr(situation).* += 1;
    }

    pub fn apply(system: *BusSystem, _: std.mem.Allocator, event: Event) !u64 {
        switch (event) {
            .say => |said| system.say(said.seed, said.is_big),
            .arrive => |size| system.arrive(size),
            .spoil => |spoiled| {
                if (spoiled.at >= system.stream_size) return 0;
                system.stream[spoiled.at] ^= spoiled.bits;
                system.is_spoiled = true;
            },
            .hear => return system.hear(),
            .send => |seed| return system.send(seed),
            .flush => {
                system.bus.out_start = 0;
                system.bus.out_end = 0;
            },
        }
        return 0;
    }

    fn random_head(prng: *stdx.Prng) platform.BusHead {
        const kinds = std.enums.values(@FieldType(platform.BusHead, "kind"));
        const kind = kinds[prng.below(kinds.len)];
        const is_about = kind == .call or kind == .signal;
        const endless = "/" ++ @as([900]u8, @splat('c'));
        const long = "org.gpuzi.A" ++ @as([200]u8, @splat('b'));
        return .{
            .kind = kind,
            .wants_no_reply = prng.chance(20),
            .serial = prng.between(1, 1 << 30),
            .path = if (!is_about) "" else if (prng.chance(5)) endless else "/org/gpuzi/a",
            .interface = if (!is_about) "" else if (prng.chance(20)) long else "org.gpuzi.A",
            .member = if (is_about) "Changed" else "",
            .failure = if (kind == .failure) "org.gpuzi.Error" else "",
            // Ours is the first one, and the bus answers that by itself.
            .reply_to = if (is_about) 0 else prng.between(2, 1 << 30),
            .destination = if (prng.chance(50)) ":1.7" else "",
            .sender = if (prng.chance(70)) ":1.42" else "",
            .signature = model.bodies[prng.below(model.bodies.len)],
        };
    }

    fn say(system: *BusSystem, seed: u32, is_big: bool) void {
        if (system.expected_count == waiting_max) return;
        var prng: stdx.Prng = .init(seed);
        const said = random_head(&prng);
        var encoder: model.Encoder = .{
            .room = system.scratch,
            .endian = if (is_big) .big else .little,
        };
        encoder.head(&said);
        const head_size = encoder.size;
        const values = model.write_values(&encoder, said.signature, &prng);
        // Sometimes far too long for whoever hears it.
        encoder.write_size(4, encoder.size - head_size);
        if (stream_max - system.stream_size < encoder.size) return;
        const written = encoder.room[0..encoder.size];
        @memcpy(system.stream[system.stream_size..][0..written.len], written);
        system.stream_size += encoder.size;
        system.expected[system.expected_count] = .{
            .head_hash = hash_head(&said),
            .values = values,
            .head_size = head_size,
            .size = encoder.size,
            .is_big = is_big,
        };
        system.expected_count += 1;
    }

    fn hash_head(head: *const platform.BusHead) u64 {
        var hash: std.hash.Wyhash = .init(0);
        std.hash.autoHashStrat(&hash, head.*, .Deep);
        return hash.final();
    }

    fn arrive(system: *BusSystem, size: u32) void {
        if (system.bus.state == .closed) return;
        const room = system.bus.room_for_more();
        const count = @min(size, room.len, system.stream_size);
        if (count == 0) return;
        @memcpy(room[0..count], system.stream[0..count]);
        const rest = system.stream[count..system.stream_size];
        @memmove(system.stream[0..rest.len], rest);
        system.stream_size -= @intCast(count);
        system.bus.arrived(@intCast(count));
    }

    fn hear(system: *BusSystem) !u64 {
        const heard = system.bus.next();
        if (system.bus.state == .closed) {
            if (!system.is_spoiled) return error.LeftGoodMessages;
            system.note(.left_the_spoiled);
            // Somebody else answers from here.
            system.bus.close();
            system.bus.state = .open;
            system.stream_size = 0;
            system.expected_count = 0;
            system.is_spoiled = false;
            return 1;
        }
        if (system.is_spoiled) {
            const message = heard orelse return 2;
            system.note(.heard_after_spoiled);
            return model.read_values(message.body);
        }
        // What nobody could tell us about.
        while (system.expected_count > 0 and
            system.expected[0].head_size > system.bus.in.len)
        {
            if (heard == null) return 3;
            system.note(.lost_with_its_head);
            system.forget_first();
        }
        const message = heard orelse {
            if (system.is_first_here()) return error.HeardNothing;
            return 4;
        };
        if (system.expected_count == 0) return error.HeardWhatNobodySaid;
        const expected = system.expected[0];
        system.forget_first();
        if (hash_head(&message.head) != expected.head_hash) return error.HeardAnotherHead;
        if (message.is_cut != (expected.size > system.bus.in.len)) return error.WrongCut;
        if (expected.is_big) system.note(.heard_other_order_of_bytes);
        if (message.is_cut) {
            system.note(.heard_cut);
            if (message.body.has_more()) return error.HeardHalf;
            return expected.head_hash;
        }
        const values = try model.read_values(message.body);
        if (values != expected.values) return error.HeardOtherValues;
        system.note(.heard_whole);
        return values;
    }

    /// Whether all that is needed of the next message has arrived.
    fn is_first_here(system: *const BusSystem) bool {
        if (system.expected_count == 0) return false;
        var said: u32 = 0;
        for (system.expected[0..system.expected_count]) |one| said += one.size;
        const first = system.expected[0];
        const needed = if (first.size > system.bus.in.len) first.head_size else first.size;
        // The end of one that was too long is not of these.
        const here = said + system.bus.skipping - system.stream_size;
        return here >= needed;
    }

    fn forget_first(system: *BusSystem) void {
        const rest = system.expected[1..system.expected_count];
        @memmove(system.expected[0..rest.len], rest);
        system.expected_count -= 1;
    }

    /// Ours and that of the model have to be the same bytes.
    fn send(system: *BusSystem, seed: u32) !u64 {
        const bus = &system.bus;
        if (bus.state == .closed) return 0;
        var prng: stdx.Prng = .init(seed);
        var head = random_head(&prng);
        const kept = bus.out_end - bus.out_start;
        const left = bus.out.len - kept;
        var other_prng = prng;
        var draft = bus.start(head);
        const values = model.write_values(&draft.values, head.signature, &prng);
        const sent = draft.send();

        head.serial = draft.serial;
        var encoder: model.Encoder = .{ .room = system.scratch };
        encoder.head(&head);
        const head_size = encoder.size;
        if (model.write_values(&encoder, head.signature, &other_prng) != values) {
            return error.WroteOtherValues;
        }
        encoder.write_size(4, encoder.size - head_size);
        const serial = sent catch {
            if (encoder.size <= left) return error.RefusedWithRoom;
            if (bus.out_end - bus.out_start != kept) return error.LeftHalfBehind;
            system.note(.sent_without_room);
            return 0;
        };
        if (@backingInt(serial) != head.serial) return error.WrongSerial;
        const written = bus.out[bus.out_start + kept .. bus.out_end];
        if (!std.mem.eql(u8, written, encoder.room[0..encoder.size])) return error.WroteOtherBytes;
        system.note(.sent);
        return values;
    }
};
