//! The keychain of macOS, for `Context.find_secret` (ADR 0111). It answers when it likes, and it
//! may ask the person first, so each question has a thread of its own.

const std = @import("std");
const stdx = @import("stdx");
const post_wake = @import("window.zig").post_wake;
const shared_application = @import("window.zig").shared_application;
const Room = @import("../secrets.zig").Room;
const objc = stdx.objc;
const send = objc.send;
const Id = objc.Id;

extern fn SecItemCopyMatching(query: Id, result: ?*Id) callconv(.c) i32;
extern fn SecItemAdd(attributes: Id, result: ?*Id) callconv(.c) i32;
extern fn SecItemUpdate(query: Id, changed: Id) callconv(.c) i32;
extern fn SecItemDelete(query: Id) callconv(.c) i32;
extern const kSecClass: Id;
extern const kSecClassInternetPassword: Id;
extern const kSecAttrServer: Id;
extern const kSecAttrAccount: Id;
extern const kSecValueData: Id;
extern const kSecReturnAttributes: Id;
extern const kSecReturnData: Id;

const no_error = 0;
const not_found = -25300;
const cancelled = -128;
const not_allowed = -25293;

/// One question. The app and the thread have it together, and the last one of them frees it.
pub const Job = struct {
    kind: stdx.SecretAsked.Kind,
    place: [stdx.secret_place_max]u8 = undefined,
    place_size: u16,
    room: Room = .{},
    answer: stdx.SecretAnswer = .failed,
    is_done: std.atomic.Value(bool) = .init(false),
    users: std.atomic.Value(u32) = .init(2),

    pub const Ask = *const fn (job: *Job) void;

    /// Null when there is no memory or no thread for it. `asked` is good.
    pub fn start(asked: stdx.SecretAsked, ask: Ask) ?*Job {
        // The allocator of the app may not be one for two threads.
        const job = std.heap.c_allocator.create(Job) catch return null;
        job.* = .{ .kind = asked.kind, .place_size = @intCast(asked.place.len) };
        @memcpy(job.place[0..asked.place.len], asked.place);
        stdx.assert(job.room.put(asked.account, asked.secret));
        const thread = std.Thread.spawn(.{}, work, .{ job, ask }) catch {
            job.free();
            return null;
        };
        thread.detach();
        return job;
    }

    fn work(job: *Job, ask: Ask) void {
        const pool: objc.Pool = .start();
        defer pool.end();
        ask(job);
        job.is_done.store(true, .release);
        // Before it lets go of the job: afterwards the app may be gone, and its loop with it.
        post_wake(shared_application());
        job.leave();
    }

    pub fn leave(job: *Job) void {
        if (job.users.fetchSub(1, .acq_rel) == 1) job.free();
    }

    fn free(job: *Job) void {
        job.room.wipe();
        std.heap.c_allocator.destroy(job);
    }
};

pub fn ask_keychain(job: *Job) void {
    const query = send(Id, objc.class("NSMutableDictionary"), "dictionary", .{});
    put(query, kSecClass, kSecClassInternetPassword);
    put(query, kSecAttrServer, text_of(job.place[0..job.place_size]));
    job.answer = switch (job.kind) {
        .find => find(query, &job.room),
        .keep => keep(query, &job.room),
        .forget => switch (SecItemDelete(query)) {
            not_found => .done,
            else => |said| answer_of(said),
        },
    };
}

fn find(query: Id, room: *Room) stdx.SecretAnswer {
    const yes = send(Id, objc.class("NSNumber"), "numberWithBool:", .{objc.bool_of(true)});
    put(query, kSecReturnAttributes, yes);
    put(query, kSecReturnData, yes);
    var found: Id = null;
    const said = SecItemCopyMatching(query, &found);
    if (said != no_error) return answer_of(said);
    defer objc.release(found);
    const account = send(Id, found, "objectForKey:", .{kSecAttrAccount});
    const data = send(Id, found, "objectForKey:", .{kSecValueData});
    const size = send(usize, data, "length", .{});
    // Null when it is empty.
    const bytes = send(?[*]const u8, data, "bytes", .{});
    const secret: []const u8 = if (bytes) |some| some[0..size] else "";
    return if (room.put(objc.bytes_of(account), secret)) .done else .failed;
}

fn keep(query: Id, room: *const Room) stdx.SecretAnswer {
    const secret = room.secret_of();
    const changed = send(Id, objc.class("NSMutableDictionary"), "dictionary", .{});
    put(changed, kSecAttrAccount, text_of(room.account_of()));
    put(changed, kSecValueData, send(Id, objc.class("NSData"), "dataWithBytes:length:", .{
        secret.ptr, secret.len,
    }));
    const said = SecItemUpdate(query, changed);
    if (said != not_found) return answer_of(said);
    send(void, query, "addEntriesFromDictionary:", .{changed});
    return answer_of(SecItemAdd(query, null));
}

fn answer_of(said: i32) stdx.SecretAnswer {
    return switch (said) {
        no_error => .done,
        not_found => .nothing,
        cancelled, not_allowed => .refused,
        else => .failed,
    };
}

fn put(dictionary: Id, key: Id, value: Id) void {
    send(void, dictionary, "setObject:forKey:", .{ value, key });
}

/// Of bytes that are text, as `SecretAsked.is_good` says.
fn text_of(bytes: []const u8) Id {
    const encoding_utf8: usize = 4;
    const text = send(Id, objc.class("NSString"), "alloc", .{});
    const made = send(Id, text, "initWithBytes:length:encoding:", .{
        bytes.ptr, bytes.len, encoding_utf8,
    });
    return send(Id, made, "autorelease", .{});
}
