//! What the store knows about one type of entity. The rules of ADR 0005 are checked here, while
//! compiling, and the errors name what breaks them.

const std = @import("std");
const builtin = @import("builtin");
const stdx = @import("stdx");
const Builder = @import("element.zig").Builder;
const Context = @import("entity.zig").Context;
const Function = @import("handler.zig").Function;
const Store = @import("entity.zig").Store;
const handler = @import("handler.zig");
const assert = stdx.assert;

/// Enough for anything that a processor loads at once.
pub const alignment_max = 16;

/// Loading the code of an app again is for who writes it (ADR 0065).
pub const can_reload = builtin.mode == .debug;

/// What the code of a library and the one of the app that loads it both touch.
pub fn shared_shape() u64 {
    return stdx.shape_of(struct { store: Store, builder: Builder, kind: Kind });
}

pub const TypeId = enum(u64) {
    _,

    /// The name has the file and not the module, so the `controls.Button` of an app has the name
    /// of the one of gpuzi. How they are in memory tells them apart.
    pub fn of(comptime T: type) TypeId {
        return @fromBackingInt(comptime handler.hash(@typeName(T)) ^ stdx.shape_of(T));
    }
};

/// A function that a `Handler` can name.
pub const Method = struct {
    function: Function,
    /// False when the argument means nothing for the function, which then does not run.
    call: *const fn (value: *anyopaque, store: *Store, entity: stdx.Handle, argument: u64) bool,
};

pub const Kind = struct {
    name: []const u8,
    id: TypeId,
    size: u32,
    entities_max: u32,
    methods: []const Method,
    /// Null when the entity is not a view. False when the description did not fit: the code may
    /// come from a library, where an error has another number.
    describe: ?*const fn (
        value: *const anyopaque,
        store: *Store,
        entity: stdx.Handle,
        builder: *Builder,
    ) bool,
    /// Null when the entity has no data.
    deinit: ?*const fn (value: *anyopaque) void,
    /// Null for one that leaves nothing behind (ADR 0089).
    before_destroy: ?*const fn (value: *anyopaque, store: *Store, entity: stdx.Handle) void,
    /// Where its state is, to copy it (ADR 0066).
    state_offset: u32,
    state_size: u32,
    /// Writes what it wants back of its data, and says how much, or `maxInt` when there is no room.
    /// Null when its data does not go back in time.
    snapshot: ?*const fn (value: *const anyopaque, room: []u8) usize,
    /// Its state is already the one of then.
    restore: ?*const fn (value: *anyopaque, bytes: []const u8) void,
    /// How it is in memory, to know whether other code can go on with it. Zero in a build that
    /// never loads its code again.
    shape: u64,

    /// `entities_max` is how many can live at the same time.
    pub fn of(comptime T: type, entities_max: u32) Kind {
        comptime check(T);
        assert(entities_max > 0);
        const Erased = Erase(T);
        return .{
            .name = @typeName(T),
            .id = .of(T),
            .size = @sizeOf(T),
            .entities_max = entities_max,
            .methods = Erased.methods,
            .describe = if (comptime is_view(T)) Erased.describe else null,
            .deinit = if (@hasField(T, "data")) Erased.deinit else null,
            .before_destroy = if (@hasDecl(T, "before_destroy")) Erased.before_destroy else null,
            .state_offset = @offsetOf(T, "state"),
            .state_size = @sizeOf(@FieldType(T, "state")),
            .snapshot = if (comptime goes_back(T)) Erased.snapshot else null,
            .restore = if (comptime goes_back(T)) Erased.restore else null,
            .shape = if (can_reload) stdx.shape_of(T) else 0,
        };
    }

    pub fn find(kind: *const Kind, function: Function) ?*const Method {
        for (kind.methods) |*method| if (method.function == function) return method;
        return null;
    }
};

/// Whether its data can be as it was at another moment.
fn goes_back(comptime T: type) bool {
    return @hasDecl(T, "snapshot");
}

pub fn is_view(comptime T: type) bool {
    return @hasDecl(T, "describe");
}

/// The functions of `T` for who does not know the type.
fn Erase(comptime T: type) type {
    return struct {
        const methods: []const Method = blk: {
            var list: []const Method = &.{};
            for (@typeInfo(T).@"struct".decl_names) |name| {
                if (!handler.can_be_told(T, name)) continue;
                list = list ++ &[_]Method{.{ .function = .of(T, name), .call = Call(name).call }};
            }
            break :blk list;
        };

        fn Call(comptime name: []const u8) type {
            return struct {
                fn call(value: *anyopaque, store: *Store, entity: stdx.Handle, number: u64) bool {
                    const Argument = handler.ArgumentOf(T, name);
                    const argument = handler.decode(Argument, number) orelse return false;
                    var context: Context(T) = .{ .inner = store, .entity = .{ .handle = entity } };
                    const typed: *T = @ptrCast(@alignCast(value));
                    const function = @field(T, name);
                    if (Argument == void) {
                        function(typed, &context);
                    } else {
                        function(typed, &context, argument);
                    }
                    return true;
                }
            };
        }

        fn describe(
            value: *const anyopaque,
            store: *Store,
            entity: stdx.Handle,
            builder: *Builder,
        ) bool {
            const context: Context(T) = .{ .inner = store, .entity = .{ .handle = entity } };
            const typed: *const T = @ptrCast(@alignCast(value));
            T.describe(typed, &context, builder) catch |failure| switch (failure) {
                error.DescriptionFull => return false,
            };
            return true;
        }

        fn snapshot(value: *const anyopaque, room: []u8) usize {
            const typed: *const T = @ptrCast(@alignCast(value));
            return typed.snapshot(room) orelse std.math.maxInt(usize);
        }

        fn restore(value: *anyopaque, bytes: []const u8) void {
            const typed: *T = @ptrCast(@alignCast(value));
            typed.restore(bytes);
        }

        fn before_destroy(value: *anyopaque, store: *Store, entity: stdx.Handle) void {
            var context: Context(T) = .{ .inner = store, .entity = .{ .handle = entity } };
            const typed: *T = @ptrCast(@alignCast(value));
            typed.before_destroy(&context);
        }

        fn deinit(value: *anyopaque) void {
            const typed: *T = @ptrCast(@alignCast(value));
            typed.deinit();
        }
    };
}

fn check(comptime T: type) void {
    const name = @typeName(T);
    if (@typeInfo(T) != .@"struct") @compileError(name ++ " is not a struct");
    if (@alignOf(T) > alignment_max) @compileError(name ++ " needs a larger alignment");
    if (!@hasField(T, "state")) @compileError(name ++ " has no field `state`");
    for (@typeInfo(T).@"struct".field_names) |field| {
        if (std.mem.eql(u8, field, "state") or std.mem.eql(u8, field, "data")) continue;
        @compileError(name ++ "." ++ field ++ " is outside `state` and `data`. " ++
            "What is saved and restored goes in `state`, and what has its own memory " ++
            "goes in `data`");
    }
    if (@hasField(T, "data") and !@hasDecl(T, "deinit")) {
        @compileError(name ++ " has data and no public `deinit` that frees it");
    }
    if (@hasDecl(T, "snapshot") != @hasDecl(T, "restore")) {
        @compileError(name ++ " has only one of `snapshot` and `restore`");
    }
    if (@hasDecl(T, "snapshot") and !@hasField(T, "data")) {
        @compileError(name ++ " has a `snapshot` and no data. Its state is copied without it");
    }
    if (@hasDecl(T, "before_destroy") and @TypeOf(T.before_destroy) != fn (*T, *Context(T)) void) {
        @compileError(name ++ ".before_destroy has to be `fn (*" ++ name ++ ", *Context(" ++ name ++
            ")) void`: it runs right before the entity is destroyed");
    }
    check_state(@FieldType(T, "state"), name ++ ".state");
    if (is_view(T)) check_describe(T);
}

/// Follows every type inside the state. Without pointers no type contains itself, so this ends.
fn check_state(comptime State: type, comptime path: []const u8) void {
    const Place = struct { type: type, path: []const u8 };
    var pending: []const Place = &.{.{ .type = State, .path = path }};
    @setEvalBranchQuota(100_000);
    while (pending.len > 0) {
        const place = pending[0];
        pending = pending[1..];
        switch (@typeInfo(place.type)) {
            .pointer, .@"fn", .@"opaque", .@"anyframe" => @compileError(place.path ++
                " is a pointer, and the state of an entity cannot have any: it is copied, saved " ++
                "and restored. Keep an Entity, or move the field to `data`"),
            inline .@"struct", .@"union" => |info| {
                for (info.field_names, info.field_types) |field, Field| {
                    pending = pending ++ &[_]Place{.{
                        .type = Field,
                        .path = place.path ++ "." ++ field,
                    }};
                }
            },
            .array => |info| pending = pending ++
                &[_]Place{.{ .type = info.child, .path = place.path ++ "[]" }},
            .vector => |info| pending = pending ++
                &[_]Place{.{ .type = info.child, .path = place.path ++ "[]" }},
            .optional => |info| pending = pending ++
                &[_]Place{.{ .type = info.child, .path = place.path ++ ".?" }},
            .error_union => |info| pending = pending ++
                &[_]Place{.{ .type = info.payload, .path = place.path ++ ".!" }},
            else => {},
        }
    }
}

fn check_describe(comptime T: type) void {
    const good = switch (@typeInfo(@TypeOf(T.describe))) {
        .@"fn" => |info| !info.is_generic and info.param_types.len == 3 and
            info.param_types[0] == *const T and
            info.param_types[1] == *const Context(T) and
            info.param_types[2] == *Builder,
        else => false,
    };
    const name = @typeName(T);
    if (!good) @compileError(name ++ ".describe has to be `fn (*const " ++ name ++
        ", *const Context(" ++ name ++ "), *Builder) error{DescriptionFull}!void`");
}
