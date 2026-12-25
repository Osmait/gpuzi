//! What `Ui` does for the views, which only know the core: the clipboard, the images, the videos
//! and where things are. Each one is a function of a table that the store has.

const core = @import("core");
const stdx = @import("stdx");
const Ui = @import("ui.zig").Ui;

pub fn size_of(context: *anyopaque, id: core.ElementId) ?[2]f32 {
    const ui: *Ui = @ptrCast(@alignCast(context));
    const bounds = ui.frame_showing(id.view).bounds(id) orelse return null;
    return .{ bounds.width, bounds.height };
}

/// As it was painted, which is what somebody pressed.
pub fn scroll_of(context: *anyopaque, id: core.ElementId) ?[2]f64 {
    const ui: *Ui = @ptrCast(@alignCast(context));
    const entry = ui.frame_showing(id.view).tree.scrolls.find(id) orelse return null;
    return entry.distance();
}

pub fn row_place(context: *anyopaque, id: core.ElementId) ?core.RowPlace {
    const ui: *Ui = @ptrCast(@alignCast(context));
    return ui.frame_showing(id.view).tell_place(id);
}

pub fn focus(context: *anyopaque) ?core.ElementId {
    const ui: *Ui = @ptrCast(@alignCast(context));
    return ui.here().focus.current;
}

pub fn copy(context: *anyopaque, bytes: []const u8) bool {
    const ui: *Ui = @ptrCast(@alignCast(context));
    // It may be a password, so the message says nothing of it.
    ui.clipboard.?.write(.clipboard, bytes) catch |failure| {
        stdx.log.warn("nothing was copied: {t}", .{failure});
        return false;
    };
    return true;
}

pub fn ask(context: *anyopaque, kind: core.PasteKind) void {
    const ui: *Ui = @ptrCast(@alignCast(context));
    ui.pasted_in = ui.at;
    // If another answer is on its way, it is the one that will be pasted.
    _ = switch (kind) {
        .text => ui.clipboard.?.read(.clipboard),
        .picture => ui.clipboard.?.read_picture(),
        .search => ui.clipboard.?.read(.search),
    };
}

pub fn keep_search(context: *anyopaque, bytes: []const u8) bool {
    const ui: *Ui = @ptrCast(@alignCast(context));
    ui.clipboard.?.write(.search, bytes) catch return false;
    return true;
}

pub fn start_drag(context: *anyopaque, what: stdx.Dragging) bool {
    const ui: *Ui = @ptrCast(@alignCast(context));
    ui.clipboard.?.drag(ui.at, what) catch |failure| {
        stdx.log.warn("nothing is dragged: {t}", .{failure});
        return false;
    };
    return true;
}

pub fn load_for_view(context: *anyopaque, bytes: []const u8) core.ImageError!core.LoadedImage {
    const ui: *Ui = @ptrCast(@alignCast(context));
    return ui.images.load_with_size(bytes);
}

pub fn load_pixels(context: *anyopaque, pixels: core.Pixels) core.PixelsError!core.Image {
    const ui: *Ui = @ptrCast(@alignCast(context));
    return ui.images.load_rgba(pixels.rgba, pixels.width, pixels.height);
}

pub fn show_native_view_for_view(
    context: *anyopaque,
    index: stdx.NativeViewIndex,
    object: ?*anyopaque,
) void {
    const ui: *Ui = @ptrCast(@alignCast(context));
    ui.show_native_view(index, object);
}

pub fn show_video_for_view(
    context: *anyopaque,
    index: stdx.VideoIndex,
    frame: ?stdx.VideoFrame,
) stdx.VideoFrame.Error!void {
    const ui: *Ui = @ptrCast(@alignCast(context));
    try ui.show_video(index, frame);
}

pub fn forget_image(context: *anyopaque, image: core.Image) void {
    const ui: *Ui = @ptrCast(@alignCast(context));
    _ = ui.images.forget(image);
}

pub fn copy_image(context: *anyopaque, image: core.Image) bool {
    const ui: *Ui = @ptrCast(@alignCast(context));
    const file = ui.images.encode(image) orelse return false;
    ui.clipboard.?.write_picture(file) catch |failure| {
        stdx.log.warn("no picture was copied: {t}", .{failure});
        return false;
    };
    return true;
}
