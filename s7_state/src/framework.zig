//! What the framework would give to the app for the rule to work. Counted apart from the cases.

const std = @import("std");
const assert = std.debug.assert;

pub const Handle = struct { index: u32, generation: u32 };

/// An immutable piece of text that lives in `Texts`. Copying it does not copy the bytes.
pub const Text = struct { start: u32 = 0, len: u32 = 0 };

/// The error names the field, so nobody has to guess which one broke the rule.
pub fn check_state(comptime T: type) void {
    check_field(T, @typeName(T));
}

fn check_field(comptime T: type, comptime path: []const u8) void {
    switch (@typeInfo(T)) {
        .pointer => @compileError(path ++ " is a pointer. Keep a Text or a Handle instead"),
        .@"struct" => |info| for (info.field_names, info.field_types) |name, Field| {
            check_field(Field, path ++ "." ++ name);
        },
        .@"union" => |info| for (info.field_names, info.field_types) |name, Field| {
            check_field(Field, path ++ "." ++ name);
        },
        .array => |array| check_field(array.child, path ++ "[]"),
        .optional => |optional| check_field(optional.child, path ++ ".?"),
        else => {},
    }
}

/// Owns the state of one view. Saving is a copy, because the state has no pointers.
pub fn View(comptime State: type) type {
    check_state(State);
    return struct {
        const Self = @This();

        state: State,
        saved: ?State = null,

        pub fn save(view: *Self) void {
            view.saved = view.state;
        }

        pub fn restore(view: *Self) void {
            view.state = view.saved orelse return;
        }

        fn states(view: *Self) [2]?*State {
            return .{ &view.state, if (view.saved) |*saved| saved else null };
        }
    };
}

/// Two halves. When one fills up, the texts that some state still names move to the other.
pub const Texts = struct {
    halves: [2][]u8,
    active: u1 = 0,
    used: u32 = 0,

    pub fn init(allocator: std.mem.Allocator, capacity: u32) !Texts {
        const first = try allocator.alloc(u8, capacity);
        errdefer allocator.free(first);
        return .{ .halves = .{ first, try allocator.alloc(u8, capacity) } };
    }

    pub fn deinit(texts: *Texts, allocator: std.mem.Allocator) void {
        for (texts.halves) |half| allocator.free(half);
    }

    /// Valid until the next `write`.
    pub fn read(texts: *const Texts, text: Text) []const u8 {
        return texts.halves[texts.active][text.start..][0..text.len];
    }

    /// `view` holds every state that may name a text. In the framework it is the pool of views.
    pub fn write(texts: *Texts, view: anytype, bytes: []const u8) error{TextBudget}!Text {
        if (texts.used + bytes.len > texts.halves[0].len) texts.compact(view);
        if (texts.used + bytes.len > texts.halves[0].len) return error.TextBudget;
        return texts.append(bytes);
    }

    fn append(texts: *Texts, bytes: []const u8) Text {
        const half = texts.halves[texts.active];
        const text: Text = .{ .start = texts.used, .len = @intCast(bytes.len) };
        @memcpy(half[text.start..][0..text.len], bytes);
        texts.used += text.len;
        return text;
    }

    /// A text named by two states is copied twice. The real one would need to notice.
    fn compact(texts: *Texts, view: anytype) void {
        const source = texts.halves[texts.active];
        texts.active ^= 1;
        texts.used = 0;
        for (view.states()) |state| if (state) |live| texts.move(source, live);
    }

    fn move(texts: *Texts, source: []const u8, value: anytype) void {
        const T = @typeInfo(@TypeOf(value)).pointer.child;
        if (T == Text) {
            value.* = texts.append(source[value.start..][0..value.len]);
            return;
        }
        switch (@typeInfo(T)) {
            .@"struct" => |info| inline for (info.field_names) |name| {
                texts.move(source, &@field(value, name));
            },
            .array => for (value) |*item| texts.move(source, item),
            .optional => if (value.*) |*item| texts.move(source, item),
            else => {},
        }
    }
};

pub fn Pool(comptime T: type) type {
    return struct {
        const Self = @This();

        values: []T,
        generations: []u32,
        free: []u32,
        free_count: u32,

        pub fn init(allocator: std.mem.Allocator, capacity: u32) !Self {
            const values = try allocator.alloc(T, capacity);
            errdefer allocator.free(values);
            const generations = try allocator.alloc(u32, capacity);
            errdefer allocator.free(generations);
            const free = try allocator.alloc(u32, capacity);
            @memset(generations, 0);
            for (free, 0..) |*slot, position| slot.* = capacity - 1 - @as(u32, @intCast(position));
            return .{
                .values = values,
                .generations = generations,
                .free = free,
                .free_count = capacity,
            };
        }

        pub fn deinit(pool: *Self, allocator: std.mem.Allocator) void {
            allocator.free(pool.values);
            allocator.free(pool.generations);
            allocator.free(pool.free);
        }

        pub fn create(pool: *Self, value: T) error{PoolExhausted}!Handle {
            if (pool.free_count == 0) return error.PoolExhausted;
            pool.free_count -= 1;
            const index = pool.free[pool.free_count];
            pool.generations[index] += 1;
            pool.values[index] = value;
            return .{ .index = index, .generation = pool.generations[index] };
        }

        pub fn get(pool: *const Self, handle: Handle) ?*T {
            if (pool.generations[handle.index] != handle.generation) return null;
            return &pool.values[handle.index];
        }

        pub fn destroy(pool: *Self, handle: Handle) void {
            assert(pool.get(handle) != null);
            pool.generations[handle.index] += 1;
            pool.free[pool.free_count] = handle.index;
            pool.free_count += 1;
        }
    };
}
