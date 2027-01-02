//! Everything that an app uses. What is not named here is not for apps, and any version may change
//! it. The same goes for the fields of `Context`, `Ui`, `App`, `Builder`, `Pen`, `Timers`,
//! `ChannelEnd` and `Reading`, which are for the framework: an app uses their functions.
//! `Context.entity` is the exception (ADR 0075).
//!
//! What a test of an app needs is in `testing`, and what a window without a `Ui` needs is in `low`.

const std = @import("std");
const core = @import("core");
const elements = @import("elements");
const layout = @import("layout");
const options = @import("options");
const runtime = @import("runtime");
const scene = @import("scene");
const stdx = @import("stdx");

// An app and its windows.

/// Opens the first window and runs until it is closed. `App.Options` says how it looks.
pub const App = runtime.App;
/// Paints an app into an image, without a window.
pub const ImageApp = runtime.ImageApp;
/// The entities of the app and what it hears. `Ui.Options` says how much of everything there is.
pub const Ui = runtime.Ui;
/// In units of the app, which are pixels only at scale 1.
pub const Size = stdx.Size;
/// How long each part of a frame took: `App.Options.on_frame`.
pub const Times = runtime.Times;
/// How another window opens: `Context.open_window`.
pub const WindowAsked = core.WindowAsked;
/// What the desktop is asked for a window: `Context.ask_window`.
pub const WindowCommand = core.WindowCommand;
pub const WindowIcon = core.WindowIcon;
pub const Pace = runtime.Pace;
/// `.main` is the one that the app opens with, and `.of(1)` the next one of `Ui.Options.windows`.
pub const WindowIndex = core.WindowIndex;
pub const WindowEdge = core.WindowEdge;
/// What `Context.paint_window` made.
pub const WindowPicture = core.WindowPicture;
/// How the desktop shows a window: `Context.window_state`.
pub const WindowState = core.WindowState;
/// What is seen through a window: `App.Options.backdrop`.
pub const Backdrop = core.Backdrop;
pub const Smoothing = core.Smoothing;
/// Who draws the title bar.
pub const TitleBarBy = core.TitleBarBy;
/// What only a Mac has: `App.Options.mac`.
pub const MacOptions = core.MacOptions;
/// With the windows of a Mac that are tabs of one: `WindowCommand.tab`.
pub const TabCommand = core.TabCommand;
/// The menus at the top of the screen of a Mac: `Ui.set_menus`.
pub const AppMenus = core.AppMenus;
pub const AppMenu = core.AppMenu;
pub const AppMenuItem = core.AppMenuItem;
/// What the system does when it is chosen in one of them.
pub const SystemItem = core.SystemItem;

// Entities: what an app is made of.

/// One of the types in `Ui.Options.entities`, with how many there may be.
pub const Kind = core.Kind;
/// The name of an entity, which can be kept anywhere.
pub const Entity = core.Entity;
/// What an entity may do while one of its functions runs.
pub const Context = core.Context;
/// The right to change another entity, until it is released.
pub const Lease = core.Lease;
/// Any entity, without its type: `Entity.view` gives it, for `Element.view`.
pub const Handle = stdx.Handle;
/// As `alloc` of an allocator, without writing in what it gives: what your app reserves for its
/// limits takes no memory until it is used. In a debug build it is `alloc`.
pub const reserve = stdx.reserve;
/// The same with another alignment, as `alignedAlloc`.
pub const reserve_aligned = stdx.reserve_aligned;
/// What `reserve` gave.
pub const release = stdx.release;
/// A function of an entity with all that it takes, for a click: `Context.on`.
pub const Handler = core.Handler;
/// A function of an entity that is given something, such as a `Typed` in `Keys.on_text`.
pub const HandlerOf = core.HandlerOf;
/// Runs functions later: `Context.timers`.
pub const Timers = core.Timers;
pub const Timer = core.Timer;

// What a view describes.

/// Gets the elements of a view, in order.
pub const Builder = core.Builder;
pub const Element = core.Element;
/// Names an element that has a key, such as the one with the focus.
pub const ElementId = core.ElementId;
/// Where an element goes and how much it takes.
pub const Style = layout.Style;
/// Points, a part of what is around, or what is inside.
pub const Length = layout.Length;
pub const Edges = layout.Edges;
pub const Insets = layout.Insets;
pub const Align = layout.Align;
pub const AlignContent = layout.AlignContent;
pub const Justify = layout.Justify;
pub const Direction = layout.Direction;
pub const Position = layout.Position;
/// Which margins take what is left: `Style.margin_auto`.
pub const AutoMargins = layout.Sides;
/// What a leaf needs by itself: `Style.content`.
pub const ContentSize = layout.Size;
/// The columns and rows of `Builder.open_grid`.
pub const Template = layout.Template;
pub const Track = layout.Track;
/// Which columns or rows an element takes in a grid.
pub const Cells = layout.Cells;
/// The rows that `Builder.open_rows` asks for.
pub const Rows = core.Rows;
/// Of a list with rows of any height, for `Builder.open_measured_rows`.
pub const MeasuredRows = core.MeasuredRows;
/// Where somebody was in a list, for its `opens_at`.
pub const RowPlace = core.RowPlace;
pub const Stays = core.Stays;
/// For an element that moves what is inside it.
pub const Scroll = core.Scroll;
pub const ScrollAxes = core.ScrollAxes;
/// Up or down by rows of a text: `Context.move_rows`.
pub const RowsAsked = core.RowsAsked;
pub const RowTarget = core.RowTarget;

// How it looks.

pub const Color = scene.Color;
pub const Text = core.Text;
pub const TextAlignment = core.TextAlignment;
/// The shadow of an element.
pub const Shadow = core.Shadow;
pub const BoxShadow = core.BoxShadow;
pub const box_shadows_max = core.box_shadows_max;
/// Gradients, and corners and sides that are not equal: `Element.paint`.
pub const Paint = core.Paint;
pub const Gradient = scene.Gradient;
pub const Pattern = scene.Pattern;
pub const Corners = scene.Corners;
pub const Sides = scene.Sides;
pub const Rect = scene.Rect;
/// Something that goes from one value to another in some time.
pub const Transition = core.Transition;
pub const Easing = core.Easing;
pub const Spring = core.Spring;
pub const SpringFeel = core.SpringFeel;
/// How the drawing of `Builder.open_drawing` is measured.
pub const Drawing = core.Drawing;
/// Draws lines and shapes: `Builder.open_drawing` gives it.
pub const Pen = core.Pen;
/// The color of `Pen.box`.
pub const DrawingBoxLook = scene.drawing.BoxLook;
/// How `Pen.paint` paints a shape.
pub const DrawingLook = scene.drawing.Look;
pub const DrawingFill = scene.drawing.Fill;
pub const DrawingLine = scene.drawing.Line;
pub const DrawingRule = scene.drawing.Rule;
pub const DrawingCap = scene.drawing.Cap;
pub const DrawingJoin = scene.drawing.Join;
/// How many shapes an app keeps ready to paint, and how large: `Ui.Options.drawings`.
pub const DrawingLimits = runtime.Drawings.Limits;
pub const FontOptions = runtime.FontOptions;
pub const FontFamily = runtime.FontFamily;
/// The names of all the families that this computer has, for a page of settings. They live in the
/// memory of the arena. It reads the fonts of the system, so ask once and keep them.
pub const list_font_families = runtime.list_families;
pub const FontFeature = runtime.FontFeature;
pub const FontSource = runtime.FontSource;
/// What `FontSource.load` returns.
pub const FontFile = runtime.FontFile;

// Images.

/// An image that was kept, for `Element.image`.
pub const Image = core.Image;
pub const ImageFit = scene.ImageFit;
pub const Pose = scene.Pose;
/// The same with its size: `Ui.load_image`.
pub const LoadedImage = core.LoadedImage;
pub const ImageError = core.ImageError;
/// An image that the app made: `Ui.load_pixels`.
pub const Pixels = core.Pixels;
pub const PixelsError = core.PixelsError;
/// How many images an app keeps, and how large: `Ui.Options.images`. None by default.
pub const ImageLimits = runtime.Images.Limits;
/// What a video, a camera or a screen shows now: `Context.show_video`, for the elements whose image
/// is `Image.video`.
pub const VideoFrame = stdx.VideoFrame;
/// The largest frame of each one that is copied: `Ui.Options.videos`. None by default.
pub const VideoRoom = stdx.VideoRoom;
pub const VideoIndex = stdx.VideoIndex;
pub const videos_max = stdx.videos_max;
/// What the numbers of the colors of an app are, for `Ui.Options.colors`.
pub const Colors = stdx.Colors;
/// Which view of AppKit `Context.show_native_view` puts in a window of a Mac.
pub const NativeViewIndex = stdx.NativeViewIndex;
pub const native_views_max = stdx.native_views_max;
/// Reads the file of a photo without a window, for an app that does it in a thread of its own.
pub const photo = scene.photo;
/// Icons by name and size, from the theme of the desktop.
pub const IconFinder = runtime.IconFinder;
pub const IconPath = runtime.IconPath;

// The keyboard and the pointer.

/// What an element does with the keyboard, and what it hears of the pointer.
pub const Keys = core.Keys;
/// Which actions an element answers: `Context.answers`.
pub const Answers = core.Answers;
/// Makes the shortcuts of `Ui.Options.shortcuts` from an enum of the app.
pub const shortcuts = core.shortcuts;
/// Reads the ones that a person wrote, for `Context.set_shortcuts`.
pub const read_shortcuts = core.read_shortcuts;
pub const ReadShortcuts = core.ReadShortcuts;
pub const WrongShortcut = core.WrongShortcut;
pub const Shortcut = core.Shortcut;
/// A key with what is held at the same time: `Shortcut.stroke`.
pub const Stroke = stdx.Stroke;
/// The key of a `Stroke`.
pub const Symbol = stdx.Symbol;
/// One value of an enum of shortcuts, without its type.
pub const Action = core.Action;
/// Which of ctrl, shift, alt and super are held: `Context.modifiers`.
pub const Modifiers = stdx.Modifiers;
pub const Typed = core.Typed;
pub const Pointed = core.Pointed;
pub const Dragged = core.Dragged;
pub const Pressed = core.Pressed;
pub const Pinched = core.Pinched;
pub const Swiped = core.Swiped;
pub const Pushed = core.Pushed;
pub const Struck = core.Struck;
pub const Wheeled = core.Wheeled;
pub const Moved = core.Moved;
pub const Presses = core.Presses;
pub const Hovered = core.Hovered;
pub const PointerShape = core.PointerShape;

// Controls.

pub const Button = elements.Button;
pub const CheckBox = elements.CheckBox;
pub const Switch = elements.Switch;
pub const RadioGroup = elements.RadioGroup;
pub const Slider = elements.Slider;
pub const Select = elements.Select;
/// The open list of a `Select`, which needs room for one in `Ui.Options.entities`.
pub const SelectList = elements.SelectList;
pub const TextField = elements.TextField;
/// What is selected in the texts that are only read.
pub const TextSelection = elements.TextSelection;
pub const TextArea = elements.TextArea;
pub const MenuButton = elements.MenuButton;
pub const ContextMenu = elements.ContextMenu;
/// An open menu. `MenuButton` and `ContextMenu` need room for one, and for one more for each menu
/// inside another.
pub const Menu = elements.Menu;
pub const MenuContent = elements.MenuContent;
pub const MenuEntry = elements.MenuEntry;
pub const Tooltip = elements.Tooltip;
/// What a `Tooltip` shows, which needs room for one.
pub const TooltipText = elements.TooltipText;
/// Over the window, which does nothing else until it is closed.
pub const Dialog = elements.Dialog;
pub const TitleBar = elements.TitleBar;
/// These two only show something, so they are not entities.
pub const ProgressBar = elements.ProgressBar;
pub const Line = elements.Line;
/// The colors and sizes that the controls share.
pub const Theme = elements.Theme;
/// The key of the element that takes the focus in each control, for `Context.ask_focus_of`.
pub const controls_key = elements.controls_key;
/// What the keys of the controls do. Their usual keys are always there, after the shortcuts of the
/// app, which may give them others with these.
pub const ControlAction = elements.ControlAction;
pub const MenuAction = elements.MenuAction;
pub const TextAction = elements.TextAction;
pub const AreaAction = elements.AreaAction;

// The desktop.

/// What the person prefers: `Context.color_scheme`.
pub const ColorScheme = core.ColorScheme;
pub const TitleButtons = core.TitleButtons;
pub const Heat = core.Heat;
pub const NoticeAccess = core.NoticeAccess;
/// The passwords that the desktop keeps: `Context.find_secret`.
pub const Secret = core.Secret;
pub const SecretAnswer = core.SecretAnswer;
/// Seeing the screen or a window of another program: `Context.show_screen`.
pub const ScreenAsked = core.ScreenAsked;
pub const ScreenNews = core.ScreenNews;
pub const ScreenHearer = runtime.ScreenHearer;
/// The screens of the computer: `Context.display`.
pub const Display = core.Display;
pub const ShortName = core.ShortName;
pub const DisplayIndex = stdx.DisplayIndex;
pub const displays_max = core.displays_max;
/// The dialogs of files: `Context.choose_files`.
pub const FilesAsked = core.FilesAsked;
pub const FilesAnswer = core.FilesAnswer;
/// The files that came with a call: `Context.told_paths`.
pub const Paths = core.Paths;
pub const Link = core.Link;
pub const Links = core.Links;
/// What the desktop shows for a while: `Context.show_notice`.
pub const Notice = core.Notice;
pub const NoticeNews = core.NoticeNews;
/// The icon of an app that goes on without a window: `Context.show_tray`.
pub const Tray = core.Tray;
pub const TrayNews = core.TrayNews;
/// Its room: `Ui.Options.sources.desktop.tray`.
pub const TrayOptions = core.TrayOptions;
/// What is heard while any app has the focus: `Context.ask_global_shortcuts`.
pub const GlobalShortcut = core.GlobalShortcut;
pub const GlobalShortcutNews = core.GlobalShortcutNews;
/// What became of `Context.ask_paste`.
pub const PasteAnswer = core.PasteAnswer;
/// What is taken to another program: `Context.start_drag`.
pub const Dragging = core.Dragging;
pub const DropKind = core.DropKind;

// Other programs and threads.

/// Lines from sockets and threads: `Ui.channels`.
pub const Channels = runtime.Channels;
/// Which channel: `.of(0)` is the first one of `Ui.Options.sources.channels`.
pub const ChannelIndex = runtime.ChannelIndex;
/// What arrived from a channel: `Ui.listen`.
pub const ChannelNews = runtime.ChannelNews;
/// Where a thread of the app writes: `Ui.open_channel_pair`.
pub const ChannelEnd = runtime.ChannelEnd;
/// How what arrives is cut in pieces: `Channels.open`.
pub const Framing = runtime.Framing;

// For who does not see the window.

/// What an element is: `Builder.say`.
pub const Access = core.Access;
pub const Role = core.Role;
pub const AccessStates = core.AccessStates;
/// A window as a screen reader finds it: `Ui.reading`.
pub const Reading = core.Reading;

// How much a window may hold.

pub const FrameLimits = core.FrameLimits;
/// Of the texts that are kept ready: `FontOptions.limits`.
pub const TextLimits = runtime.TextLimits;
pub const FontLimits = runtime.FontLimits;
/// Of the letters that are kept drawn: `App.Limits.glyphs`.
pub const GlyphLimits = runtime.GlyphLimits;
/// `DrawingLimits.raster`.
pub const RasterLimits = scene.strips.Limits;
/// Why a change does not fit: `Ui.Options.on_refusal`.
pub const FrameRefusal = core.FrameRefusal;
/// Which limit, and how much it needed.
pub const FrameFull = core.FrameFull;
pub const FramePool = core.FramePool;

// For who writes the app.

/// What says which line of the code made something: `Ui.Options.inspector`.
pub const InspectorOptions = runtime.Inspector.Options;
/// How far back it goes.
pub const HistoryOptions = core.History.Options;
/// Loads the code of the app again with its window open: `Ui.Options.reload` in the app, and
/// `export_code` in the root of the library that has its views.
pub const ReloadOptions = runtime.Reload.Options;
pub const export_code = runtime.export_code;

/// To run an app without a window, with a script of what a person does.
pub const testing = struct {
    pub const HeadlessApp = runtime.HeadlessApp;
    /// Uses an app as a person does: it clicks what has a name, writes, waits and looks.
    pub const Person = runtime.Person;
    /// What a screen reader finds in a window, as text: a line for each thing. `Person.write_tree`
    /// does it for the window of a test, and this one for `ui.reading(window)`.
    pub const write_tree = runtime.write_tree;
    pub const TreeOptions = runtime.TreeOptions;
    /// A step of the script.
    pub const Moment = runtime.Moment;
    /// What happens in it, besides the time that passes.
    pub const Event = runtime.Event;
    pub const Input = runtime.Input;
    pub const Point = runtime.Point;
    pub const MouseButton = runtime.Button;
    pub const Key = runtime.Key;
    pub const KeyPress = runtime.KeyPress;
    pub const KeyText = runtime.KeyText;
    pub const Reset = runtime.Reset;
    pub const Pinch = runtime.Pinch;
    pub const Slide = runtime.Slide;
    pub const Push = runtime.Push;
    /// The size of a window and its scale.
    pub const Geometry = runtime.Geometry;
    pub const DesktopNews = runtime.DesktopNews;
    pub const Asked = runtime.Asked;
    /// A key by its name, as in a shortcut: "ctrl+s".
    pub const stroke = core.stroke;
    pub const Stroke = stdx.Stroke;
    pub const Symbol = stdx.Symbol;
    /// A shape of what is shown: `HeadlessApp.shown`.
    pub const Primitive = scene.Primitive;
    pub const PrimitiveKind = scene.Kind;
    /// An element in a `Reading`.
    pub const Thing = core.Thing;
    pub const ThingChildren = core.ReadingChildren;
    pub const Things = core.ReadingThings;
    pub const Written = core.Written;
    /// All that an app heard, to do it again: `App.Options.recording`.
    pub const Recording = runtime.Recording;
    /// One that was read from a file.
    pub const Loaded = runtime.Loaded;
};

/// What only an app for Linux can use. An app for other systems too asks `builtin.os.tag` first.
pub const linux = struct {
    /// A part of the desktop instead of a window, such as a bar: `App.Options.linux`.
    pub const Layer = runtime.Layer;
};

/// For a window without a `Ui`, which draws shapes and answers the input by itself.
pub const low = struct {
    /// What the loop calls. An app with a `Ui` gives it `Ui.view`.
    pub const View = runtime.View;
    pub const Frame = runtime.Frame;
    pub const Wish = runtime.Wish;
    pub const Reaction = runtime.Reaction;
    pub const Outcome = runtime.Outcome;
    pub const Opener = runtime.Opener;
    /// What `View.painted` hears of a window.
    pub const PaintedWindow = runtime.PaintedWindow;
    /// What `Opener.open` needs to know of a window.
    pub const WindowOptions = runtime.WindowOptions;
    /// What `View.floats` says of each one.
    pub const Float = runtime.Float;
    pub const FloatBox = runtime.FloatBox;
    pub const Timers = runtime.LoopTimers;
    pub const InputEvent = runtime.InputEvent;
    pub const InputState = runtime.InputState;
    /// The shapes of a window.
    pub const Scene = scene.Scene;
    pub const Rectangle = scene.Rectangle;
    pub const Clip = scene.Clip;
    /// The letters that are kept drawn.
    pub const Glyphs = runtime.Glyphs;
    pub const Shadow = scene.Shadow;
    pub const InnerShadow = scene.InnerShadow;
    pub const PatternedBox = scene.PatternedBox;
    /// What `Scene.add_video_in` draws. An app shows a video with `Context.show_video`.
    pub const Video = scene.Video;
    /// What `View.native_views` answers for each one.
    pub const NativeViewShown = stdx.NativeViewShown;
    pub const NativePlace = stdx.NativePlace;
    pub const Wave = scene.Wave;
    /// The channels, the clock and the desktop.
    pub const Sources = runtime.Sources;
    pub const Message = runtime.Message;
    pub const Clipboard = runtime.Clipboard;
    pub const ClipboardAnswer = runtime.ClipboardAnswer;
    pub const ClipboardKind = runtime.ClipboardKind;
    /// Which of the two clipboards.
    pub const Selection = runtime.Selection;
    pub const DropNews = runtime.DropNews;
    pub const DropKinds = core.DropKinds;
    pub const Composed = runtime.Composed;
    pub const Writing = runtime.Writing;
};

pub const version: std.SemanticVersion = std.SemanticVersion.parse(options.version) catch
    @compileError("build.zig.zon has a bad version");

test "gpuzi: the version is the one of the package" {
    try std.testing.expectEqual(0, version.major);
}
