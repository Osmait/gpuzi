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
pub const Builder = core.Builder;
pub const Button = runtime.Button;
pub const Channels = runtime.Channels;
pub const Clipboard = runtime.Clipboard;
pub const ClipboardAnswer = runtime.ClipboardAnswer;
pub const Composed = runtime.Composed;
pub const Color = scene.Color;
pub const Context = core.Context;
pub const Element = core.Element;
pub const Entity = core.Entity;
pub const FontFamily = runtime.FontFamily;
pub const FontOptions = runtime.FontOptions;
pub const Frame = runtime.Frame;
pub const Handler = core.Handler;
pub const HeadlessApp = runtime.HeadlessApp;
pub const Input = runtime.Input;
pub const InputEvent = runtime.InputEvent;
pub const InputState = runtime.InputState;
pub const Key = runtime.Key;
pub const KeyPress = runtime.KeyPress;
pub const KeyText = runtime.KeyText;
pub const Keys = core.Keys;
pub const Layer = runtime.Layer;
pub const Limits = runtime.Limits;
pub const Loaded = runtime.Loaded;
pub const Message = runtime.Message;
pub const Moment = runtime.Moment;
pub const Options = runtime.Options;
pub const Outcome = runtime.Outcome;
pub const Point = runtime.Point;
pub const Primitive = scene.Primitive;
pub const Reaction = runtime.Reaction;
pub const Recording = runtime.Recording;
pub const Rect = scene.Rect;
pub const Rectangle = scene.Rectangle;
pub const Reset = runtime.Reset;
pub const Scene = scene.Scene;
pub const Scroll = core.Scroll;
pub const Selection = runtime.Selection;
pub const Shadow = scene.Shadow;
pub const Shortcut = core.Shortcut;
pub const Size = runtime.Size;
pub const Sources = runtime.Sources;
pub const Style = layout.Style;
pub const Text = core.Text;
pub const TextField = elements.TextField;
pub const Timer = core.Timer;
pub const Timers = core.Timers;
pub const Times = runtime.Times;
pub const Typed = core.Typed;
pub const Ui = runtime.Ui;
pub const View = runtime.View;
pub const Wish = runtime.Wish;
pub const Writing = runtime.Writing;
pub const shortcuts = core.shortcuts;
pub const stroke = core.stroke;
pub const text_shortcuts = elements.text_shortcuts;

pub const version: std.SemanticVersion = std.SemanticVersion.parse(options.version) catch
    @compileError("build.zig.zon has a bad version");

test "gpuzi: the version is the one of the package" {
    try std.testing.expectEqual(0, version.major);
}
