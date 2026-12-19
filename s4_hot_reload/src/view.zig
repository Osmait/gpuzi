//! The view before any change. The host edits a copy of this file while it runs.

const contract = @import("contract");

const View = struct {
    pub const State = extern struct {
        count: u32,
        step: u32,
        unused: [2]u32,
    };

    pub fn increment(state: *State, _: u64) void {
        state.count += 1;
    }

    pub fn decrement(state: *State, _: u64) void {
        state.count -= 1;
    }

    pub fn set(state: *State, value: u32) void {
        state.count = value;
    }
};

export const views: contract.Library = contract.library(View);
