//! A file with the name of one of gpuzi, and in it a type with the name of one of its types.

const gpuzi = @import("gpuzi");

pub const Button = struct {
    const Context = gpuzi.Context(Button);

    state: struct { presses: u8 = 0 } = .{},

    pub fn press(button: *Button, _: *Context) void {
        button.state.presses += 1;
    }
};
