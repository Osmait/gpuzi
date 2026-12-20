//! What an input method has to know of whoever writes in the window.

pub const Writing = struct {
    /// Another number when another field has the focus, or when the app put an end to what was
    /// being composed. Then the input method starts again.
    session: u32,
    place: Place,
    /// Nobody should learn from it, nor offer it later.
    is_private: bool = false,

    /// Around the caret, in units of the app. The words to choose from appear next to it.
    pub const Place = struct { x: i32, y: i32, width: i32, height: i32 };
};
