//! What runs when somebody uses an element (D7). The tree stores it and compares it, nothing else.

const stdx = @import("stdx");

/// S4 decides how a function is named, so that the name survives reloading the code.
pub const Function = enum(u32) { _ };

pub const Handler = struct {
    function: Function,
    entity: stdx.Handle,
    argument: u64 = 0,
};
