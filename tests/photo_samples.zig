//! Photos of each kind, for the reference pictures. What another program reads in them is next to
//! each one in `tests/photos`.

pub const jpeg = @embedFile("photos/baseline_2x2.jpg");
pub const progressive = @embedFile("photos/progressive.jpg");
pub const turned = @embedFile("photos/turned.jpg");
pub const ink = @embedFile("photos/ink.jpg");
pub const lossy = @embedFile("photos/lossy.webp");
pub const clear = @embedFile("photos/lossy_alpha.webp");
pub const lossless = @embedFile("photos/lossless_noise.webp");
pub const still = @embedFile("photos/interlaced.gif");
pub const moving = @embedFile("photos/moves.gif");
