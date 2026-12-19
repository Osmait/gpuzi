//! Ready-made pieces of an interface, built only with what any app has.

pub const Editor = @import("editor.zig").Editor;
pub const TextAction = @import("text_field.zig").TextAction;
pub const TextField = @import("text_field.zig").TextField;
pub const text_shortcuts = @import("text_field.zig").shortcuts;

test {
    _ = @import("editor.zig");
    _ = @import("text_field.zig");
}
