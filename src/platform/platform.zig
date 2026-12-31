//! The operating system as the app sees it: windows, events and time.
//!
//! Every kind of window has `init`, `deinit`, `geometry`, `wait`, `prepare_commit`, `commit` and
//! `tell_writing`, and speaks through an `EventQueue`. `runtime` is written once for all of them.

const system = @import("system.zig");

pub const font_instances = @import("font_instances.zig");
pub const ChannelEnd = @import("channel_end.zig").ChannelEnd;
pub const ChannelIndex = @import("message.zig").ChannelIndex;
pub const ChannelNews = @import("message.zig").ChannelNews;
pub const Button = @import("input.zig").Button;
pub const Asked = @import("event.zig").Asked;
pub const Bus = @import("bus/bus.zig").Bus;
pub const BusHead = @import("bus/envelope.zig").Head;
pub const BusMessage = @import("bus/envelope.zig").Message;
pub const BusReader = @import("bus/reader.zig").Reader;
pub const BusWriter = @import("bus/writer.zig").Writer;
pub const Channels = @import("channels.zig").Channels;
pub const Clipboard = @import("clipboard.zig").Clipboard;
pub const ClipboardAnswer = @import("clipboard.zig").ClipboardAnswer;
pub const ClipboardKind = @import("clipboard.zig").Kind;
pub const ClipboardMemory = @import("clipboard.zig").ClipboardMemory;
pub const CodeCopies = system.CodeCopies;
pub const close_library = system.close_library;
pub const find_symbol = system.find_symbol;
pub const Desktop = @import("desktop.zig").Desktop;
/// What of PipeWire a test pretends to be.
pub const pipewire = @import("pipewire/library.zig");
pub const DropNews = @import("drop.zig").DropNews;
pub const paths_of_list = @import("drop.zig").paths_of_list;
pub const path_of = @import("desktop.zig").path_of;
pub const links_size_max = @import("instance.zig").links_size_max;
pub const DesktopNews = @import("desktop.zig").DesktopNews;
pub const Entry = @import("event.zig").Entry;
pub const windows_max = @import("event.zig").windows_max;
pub const Event = @import("event.zig").Event;
pub const FileWatch = system.FileWatch;
pub const EventQueue = @import("event.zig").EventQueue;
pub const FontFinder = system.FontFinder;
pub const list_families = system.list_families;
pub const IconFinder = @import("icons.zig").IconFinder;
pub const IconPath = @import("icons.zig").Path;
pub const FontCandidate = @import("font_files.zig").Candidate;
pub const FontFamily = @import("font_files.zig").Family;
pub const FontError = @import("font_lists.zig").Error;
pub const Framing = @import("message.zig").Framing;
pub const give_back = @import("memory.zig").give_back;
pub const Geometry = @import("event.zig").Geometry;
pub const HeadlessWindow = @import("headless.zig").HeadlessWindow;
pub const Input = @import("input.zig").Input;
pub const InputState = @import("input.zig").InputState;
pub const Key = @import("input.zig").Key;
pub const KeyPress = @import("input.zig").KeyPress;
pub const KeyRepeat = @import("key_repeat.zig").KeyRepeat;
pub const KeyText = @import("input.zig").KeyText;
pub const written_max = @import("input.zig").written_max;
pub const MemoryClipboard = @import("clipboard.zig").MemoryClipboard;
pub const Layer = @import("stdx").Layer;
pub const LineBuffer = @import("message.zig").LineBuffer;
pub const Message = @import("message.zig").Message;
pub const Moment = @import("headless.zig").Moment;
pub const Patience = @import("sources.zig").Patience;
pub const Pinch = @import("input.zig").Pinch;
pub const Push = @import("input.zig").Push;
pub const Point = @import("input.zig").Point;
pub const PopupBox = @import("popups.zig").Box;
pub const PopupShown = @import("popups.zig").Shown;
pub const PopupState = @import("popups.zig").State(*anyopaque);
pub const Reset = @import("input.zig").Reset;
pub const Selection = @import("clipboard.zig").Selection;
pub const Size = @import("event.zig").Size;
pub const SmallPages = @import("memory.zig").SmallPages;
pub const Sources = @import("sources.zig").Sources;
pub const Wanted = @import("event.zig").Wanted;
pub const require_size = @import("event.zig").require_size;
pub const Voice = @import("voice.zig").Voice;
/// The one of the system that this is compiled for.
pub const Window = system.Window;
pub const Writing = @import("writing.zig").Writing;
/// What every kind of window is tested with, for the one of Wayland, whose test is not here.
pub const window_script = @import("window_script.zig");
pub const channels_max = @import("message.zig").channels_max;
pub const coordinate_max = @import("input.zig").coordinate_max;
pub const notices_max = @import("desktop.zig").notices_max;
pub const now_ns = @import("clock.zig").now_ns;
pub const popups_max = @import("popups.zig").popups_max;

test {
    _ = @import("channel_end.zig");
    _ = @import("channels.zig");
    _ = @import("clipboard.zig");
    _ = @import("clock.zig");
    _ = @import("drop.zig");
    _ = @import("font_lists.zig");
    _ = @import("desktop.zig");
    _ = @import("popups.zig");
    _ = @import("instance.zig");
    _ = @import("event.zig");
    _ = @import("font_instances.zig");
    _ = @import("frame_clock.zig");
    _ = @import("global_shortcuts.zig");
    _ = @import("headless.zig");
    _ = @import("input.zig");
    _ = @import("key_repeat.zig");
    _ = @import("bus/signature.zig");
    _ = @import("bus/address.zig");
    _ = @import("bus/bus_test.zig");
    _ = @import("bus/owner.zig");
    _ = @import("power.zig");
    _ = @import("surroundings.zig");
    _ = @import("pipewire/library.zig");
    _ = @import("pipewire/pod.zig");
    _ = @import("pipewire/stream.zig");
    _ = @import("screen_cast.zig");
    _ = @import("secrets.zig");
    _ = @import("poll_list.zig");
    _ = @import("memory.zig");
    _ = @import("message.zig");
    _ = @import("sources.zig");
    _ = @import("shortcut_portal.zig");
    _ = @import("desktop_leave_test.zig");
    _ = @import("shortcut_portal_test.zig");
    _ = @import("tray.zig");
    _ = @import("tray_item_test.zig");
    _ = @import("voice.zig");
    _ = @import("strokes.zig");
    // They call no system, so they are looked at in all of them.
    _ = @import("macos/keys.zig");
    _ = @import("windows/keys.zig");
    _ = @import("windows/system_keys.zig");
    _ = system;
}
