//! The public interface: what an application sees. It grows with each phase of PLAN.md.

const std = @import("std");
const core = @import("core");
const elements = @import("elements");
const layout = @import("layout");
const options = @import("options");
const runtime = @import("runtime");
const scene = @import("scene");

pub const Action = core.Action;
pub const App = runtime.App;
pub const Arrival = runtime.Arrival;
/// What an element is, for who does not see it: `Builder.say`.
pub const Access = core.Access;
pub const Builder = core.Builder;
pub const Button = elements.Button;
pub const Channels = runtime.Channels;
pub const CheckBox = elements.CheckBox;
pub const Clipboard = runtime.Clipboard;
pub const ClipboardAnswer = runtime.ClipboardAnswer;
/// What is written with the pen of `Builder.open_drawing`: `Pen.paint` takes a `DrawingLook`.
pub const DrawingFill = scene.drawing.Fill;
pub const DrawingLine = scene.drawing.Line;
pub const DrawingLook = scene.drawing.Look;
/// How many shapes an app keeps ready to paint, and how large: `Ui.Options.drawings`.
pub const DrawingLimits = runtime.Drawings.Limits;
pub const DropNews = runtime.DropNews;
/// What the person prefers: `Context.color_scheme`.
pub const ColorScheme = core.ColorScheme;
pub const Composed = runtime.Composed;
pub const Color = scene.Color;
pub const Context = core.Context;
pub const ControlAction = elements.ControlAction;
pub const Dragged = core.Dragged;
pub const Dragging = core.Dragging;
pub const DropKind = core.DropKind;
pub const DropKinds = core.DropKinds;
pub const Element = core.Element;
pub const Entity = core.Entity;
/// The dialogs of files of the desktop: `Context.choose_files`.
pub const FilesAsked = core.FilesAsked;
pub const FilesAnswer = core.FilesAnswer;
pub const Paths = core.Paths;
pub const Pen = core.Pen;
/// What the desktop shows for a while: `Context.show_notice`.
pub const Notice = core.Notice;
pub const NoticeNews = core.NoticeNews;
pub const FontFamily = runtime.FontFamily;
pub const FontOptions = runtime.FontOptions;
pub const Frame = runtime.Frame;
pub const Handler = core.Handler;
pub const HeadlessApp = runtime.HeadlessApp;
/// Icons by name and size, from the theme of the desktop.
pub const IconFinder = runtime.IconFinder;
pub const IconPath = runtime.IconPath;
/// An image kept by `Ui.load_image`, for `Element.image`.
pub const Image = core.Image;
pub const LoadedImage = core.LoadedImage;
/// One of the types in `Ui.Options.entities`.
pub const Kind = core.Kind;
/// How many images an app keeps, and how large: `Ui.Options.images`.
pub const ImageLimits = runtime.Images.Limits;
/// Reads the file of a photo without a window, for an app that does it in a thread of its own.
pub const photo = scene.photo;
pub const Input = runtime.Input;
/// What says which line of the code made something: `Ui.Options.inspector`.
pub const InspectorOptions = runtime.Inspector.Options;
/// Loads the code of the app again with its window open: `Ui.Options.reload` in the app, and
/// `export_code` in the root of the library that has its views.
pub const ReloadOptions = runtime.Reload.Options;
pub const export_code = runtime.export_code;
pub const InputEvent = runtime.InputEvent;
pub const InputState = runtime.InputState;
pub const Key = runtime.Key;
pub const KeyPress = runtime.KeyPress;
pub const KeyText = runtime.KeyText;
pub const Keys = core.Keys;
pub const Layer = runtime.Layer;
pub const Line = elements.Line;
pub const Limits = runtime.Limits;
pub const Loaded = runtime.Loaded;
pub const Message = runtime.Message;
pub const Moment = runtime.Moment;
pub const MouseButton = runtime.Button;
pub const Options = runtime.Options;
pub const Outcome = runtime.Outcome;
pub const Point = runtime.Point;
pub const PointerShape = core.PointerShape;
pub const Hovered = core.Hovered;
pub const Pressed = core.Pressed;
pub const Presses = core.Presses;
pub const Primitive = scene.Primitive;
pub const ProgressBar = elements.ProgressBar;
pub const RadioGroup = elements.RadioGroup;
pub const Opener = runtime.Opener;
pub const Reaction = runtime.Reaction;
pub const Recording = runtime.Recording;
pub const Rect = scene.Rect;
pub const Rectangle = scene.Rectangle;
pub const Reset = runtime.Reset;
pub const Scene = scene.Scene;
/// A window as a screen reader finds it: `Ui.read`.
pub const Reading = core.Reading;
pub const Role = core.Role;
pub const Scroll = core.Scroll;
/// Of a list with rows of any height, for `Builder.open_measured_rows`.
pub const MeasuredRows = core.MeasuredRows;
pub const Stays = core.Stays;
pub const Selection = runtime.Selection;
pub const Shadow = scene.Shadow;
pub const Gradient = scene.Gradient;
pub const Corners = scene.Corners;
pub const Sides = scene.Sides;
pub const Paint = core.Paint;
pub const Shortcut = core.Shortcut;
pub const Size = runtime.Size;
pub const ContextMenu = elements.ContextMenu;
pub const Menu = elements.Menu;
pub const MenuAction = elements.MenuAction;
pub const MenuButton = elements.MenuButton;
pub const MenuContent = elements.MenuContent;
pub const MenuEntry = elements.MenuEntry;
pub const Select = elements.Select;
pub const SelectList = elements.SelectList;
pub const Slider = elements.Slider;
pub const Sources = runtime.Sources;
pub const Style = layout.Style;
pub const Switch = elements.Switch;
/// The columns and rows of `Builder.open_grid`.
pub const Template = layout.Template;
pub const Track = layout.Track;
pub const Text = core.Text;
pub const TextArea = elements.TextArea;
pub const TextField = elements.TextField;
pub const Theme = elements.Theme;
pub const Timer = core.Timer;
pub const Timers = core.Timers;
pub const Times = runtime.Times;
pub const Typed = core.Typed;
pub const Ui = runtime.Ui;
pub const View = runtime.View;
pub const Wish = runtime.Wish;
pub const Writing = runtime.Writing;
pub const TitleBar = elements.TitleBar;
pub const TitleBarBy = core.TitleBarBy;
pub const WindowCommand = core.WindowCommand;
pub const WindowEdge = core.WindowEdge;
pub const WindowState = core.WindowState;
pub const Tooltip = elements.Tooltip;
pub const TooltipText = elements.TooltipText;
pub const control_shortcuts = elements.control_shortcuts;
pub const menu_shortcuts = elements.menu_shortcuts;
pub const controls_key = elements.controls_key;
pub const shortcuts = core.shortcuts;
pub const stroke = core.stroke;
pub const area_shortcuts = elements.area_shortcuts;
pub const text_shortcuts = elements.text_shortcuts;

pub const version: std.SemanticVersion = std.SemanticVersion.parse(options.version) catch
    @compileError("build.zig.zon has a bad version");

test "gpuzi: the version is the one of the package" {
    try std.testing.expectEqual(0, version.major);
}
