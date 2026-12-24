//! A file that is seen without opening it: the panel that the Finder shows with the space bar. The
//! system has one for all programs, and asks the window in front whether it wants it.

const std = @import("std");
const stdx = @import("stdx");
const objc = stdx.objc;
const send = objc.send;
const Id = objc.Id;

const framework = "/System/Library/Frameworks/Quartz.framework";

pub const MacPreview = struct {
    /// Null when nothing is shown.
    url: Id = null,

    pub fn deinit(preview: *MacPreview) void {
        preview.set(null);
    }

    pub fn set(preview: *MacPreview, url: Id) void {
        if (url != null) _ = objc.retain(url);
        objc.release(preview.url);
        preview.url = url;
    }

    /// The panel is of a framework that most apps never need, so it is only loaded here.
    pub fn show(preview: *MacPreview, url: Id) void {
        const bundle = send(Id, objc.class("NSBundle"), "bundleWithPath:", .{
            objc.string(framework),
        });
        if (!objc.is_yes(send(objc.Bool, bundle, "load", .{}))) return;
        const panels = objc.class("QLPreviewPanel");
        const nobody: Id = null;
        const was_shown = preview.url != null;
        preview.set(url);
        if (url == null) {
            const is_there = send(objc.Bool, panels, "sharedPreviewPanelExists", .{});
            if (!objc.is_yes(is_there)) return;
            return send(void, send(Id, panels, "sharedPreviewPanel", .{}), "orderOut:", .{nobody});
        }
        const panel = send(Id, panels, "sharedPreviewPanel", .{});
        send(void, panel, "makeKeyAndOrderFront:", .{nobody});
        if (was_shown) send(void, panel, "reloadData", .{});
    }
};
