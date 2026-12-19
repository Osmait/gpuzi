//! What the host and a library of views agree on. Both are compiled with it.

const std = @import("std");

pub const symbol = "views";
pub const abi_version = 1;

/// Takes the address of the state, whose layout the host does not know.
pub const Call = *const fn (state: *anyopaque, argument: u64) callconv(.c) void;

pub const Function = extern struct {
    call: Call,
    /// From the name alone.
    name: u64,
    /// From the name and the type of the argument.
    signature: u64,
};

pub const Library = extern struct {
    abi_version: u32,
    function_count: u32,
    functions: [*]const Function,
    /// From the name, the type and the place of every field.
    state_layout: u64,
};

/// Every public function of `View` that takes the state and one argument, in order of declaration.
pub fn library(comptime View: type) Library {
    const functions = comptime collect(View);
    return .{
        .abi_version = abi_version,
        .function_count = functions.len,
        .functions = functions.ptr,
        .state_layout = comptime state_layout(View.State),
    };
}

fn collect(comptime View: type) []const Function {
    var functions: []const Function = &.{};
    for (@typeInfo(View).@"struct".decl_names) |name| {
        const info = switch (@typeInfo(@TypeOf(@field(View, name)))) {
            .@"fn" => |info| info,
            else => continue,
        };
        if (info.param_types.len != 2 or info.param_types[0] != *View.State) continue;
        const Argument = info.param_types[1].?;
        functions = functions ++ &[_]Function{.{
            .call = Thunk(View, name, Argument).call,
            .name = hash(name),
            .signature = hash(name ++ "(" ++ @typeName(Argument) ++ ")"),
        }};
    }
    return functions;
}

fn Thunk(comptime View: type, comptime name: []const u8, comptime Argument: type) type {
    return struct {
        fn call(state: *anyopaque, argument: u64) callconv(.c) void {
            // Truncated like any union of 64 bits read as something else.
            @field(View, name)(@ptrCast(@alignCast(state)), @truncate(argument));
        }
        comptime {
            std.debug.assert(@bitSizeOf(Argument) <= 64);
        }
    };
}

fn state_layout(comptime State: type) u64 {
    var text: []const u8 = std.fmt.comptimePrint("{d}", .{@sizeOf(State)});
    const info = @typeInfo(State).@"struct";
    for (info.field_names, info.field_types) |name, Field| {
        const place = @offsetOf(State, name);
        text = text ++ std.fmt.comptimePrint(",{s}:{s}@{d}", .{ name, @typeName(Field), place });
    }
    return hash(text);
}

pub fn hash(comptime text: []const u8) u64 {
    @setEvalBranchQuota(100_000);
    return comptime std.hash.Fnv1a_64.hash(text);
}
