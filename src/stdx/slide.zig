/// What two fingers do over a touchpad apart from moving, which the wheel says.
pub const Slide = enum(u2) {
    /// They came down and are about to move.
    begin,
    /// They went up. What they moved may go on by itself, until `rest`.
    lift,
    /// They went up if nobody said so, and nothing moves any more.
    rest,
    /// The desktop took them for something else.
    cancel,
};
