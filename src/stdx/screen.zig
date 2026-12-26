//! What an app asks to see the screen or a window of another program, and what it hears of it
//! (ADR 0133). The person chooses which one, in a dialog of the desktop.

const VideoIndex = @import("video.zig").VideoIndex;

pub const ScreenAsked = struct {
    /// Which video shows it: `Image.video(0)`. It needs a place of the kind `pixels` in
    /// `Ui.Options.videos`, as large as the screens that it may be. A Mac needs none.
    video: VideoIndex = 0,
    kinds: Kinds = .any,
    /// Whether the pointer of the person is in the picture.
    shows_pointer: bool = true,

    /// What the dialog lets the person choose among.
    pub const Kinds = enum(u8) { any, screens, windows };
};

pub const ScreenNews = packed struct(u64) {
    what: What,
    video: VideoIndex,
    unused_video: @Int(.unsigned, 8 - @bitSizeOf(VideoIndex)) = 0,
    /// In pixels, when it is `shown`.
    width: u16 = 0,
    height: u16 = 0,
    unused: u16 = 0,

    pub const What = enum(u8) {
        /// Its first picture is there, or one of another size than the last one.
        shown,
        /// The person closed the dialog without choosing.
        cancelled,
        /// It does not fit in the room that the app gave to the video. It is over.
        too_large,
        /// This desktop has no way to do it, or something broke.
        failed,
        /// It was seen, and the person or the other program ended it.
        ended,
    };
};
