//! The views of AppKit that an app puts in its window (ADR 0131). Each one is inside of another
//! view that cuts it, because a list may show only a part of it.

const std = @import("std");
const stdx = @import("stdx");
const Id = objc.Id;
const objc = stdx.objc;
const send = objc.send;

pub const MacNativeViews = struct {
    /// What cuts each one. Made when it is needed for the first time, and then it stays.
    holders: [stdx.native_views_max]Id = @splat(null),
    has_any: bool = false,

    pub fn deinit(views: *MacNativeViews) void {
        for (&views.holders) |*holder| {
            // The view inside is of the app, which may show it in another window.
            empty(holder.*);
            send(void, holder.*, "removeFromSuperview", .{});
            objc.release(holder.*);
            holder.* = null;
        }
    }

    /// `parent` counts from its corner at the top, as the app does.
    pub fn place(views: *MacNativeViews, parent: Id, shown: *const stdx.NativeViewsShown) void {
        const is_empty = for (shown) |maybe| {
            if (maybe != null) break false;
        } else true;
        // In nearly every window of nearly every app.
        if (is_empty and !views.has_any) return;
        views.has_any = !is_empty;
        for (&views.holders, shown) |*holder, maybe| {
            const seen = if (maybe) |one| one.place.seen() else null;
            if (seen == null) {
                send(void, holder.*, "setHidden:", .{objc.bool_of(true)});
                // Not only hidden when the app has it no more.
                if (maybe == null) empty(holder.*);
                continue;
            }
            if (holder.* == null) holder.* = make_holder(parent);
            place_one(holder.*, maybe.?, seen.?);
        }
        return_focus(parent);
    }

    /// When the view that heard the keys went away, the system gives them to the window, where
    /// nobody hears them.
    fn return_focus(parent: Id) void {
        const window = send(Id, parent, "window", .{});
        if (window == null or send(Id, window, "firstResponder", .{}) != window) return;
        _ = send(objc.Bool, window, "makeFirstResponder:", .{parent});
    }

    fn make_holder(parent: Id) Id {
        const holder = objc.new("NSView");
        send(void, holder, "setClipsToBounds:", .{objc.bool_of(true)});
        send(void, parent, "addSubview:", .{holder});
        return holder;
    }

    fn place_one(holder: Id, shown: stdx.NativeViewShown, seen: [4]f32) void {
        const view: Id = @ptrCast(shown.object);
        if (send(Id, view, "superview", .{}) != holder) {
            empty(holder);
            // It leaves the one that it was in.
            send(void, holder, "addSubview:", .{view});
        }
        set_frame(holder, seen);
        const bounds = shown.place.bounds;
        // The holder counts from its corner below.
        const under = seen[1] + seen[3] - bounds[1] - bounds[3];
        set_frame(view, .{ bounds[0] - seen[0], under, bounds[2], bounds[3] });
        send(void, holder, "setHidden:", .{objc.bool_of(false)});
    }

    /// Without telling the ones that did not move, which would be laid out again in each frame.
    fn set_frame(view: Id, wanted: [4]f32) void {
        const frame: objc.Rect = .{
            .origin = .{ .x = wanted[0], .y = wanted[1] },
            .size = .{ .width = wanted[2], .height = wanted[3] },
        };
        if (std.meta.eql(send(objc.Rect, view, "frame", .{}), frame)) return;
        send(void, view, "setFrame:", .{frame});
    }

    fn empty(holder: Id) void {
        const inside = send(Id, holder, "subviews", .{});
        const last = send(Id, inside, "lastObject", .{});
        send(void, last, "removeFromSuperview", .{});
    }

    /// The ones that are seen, for who does not see the window. Null when there is none.
    pub fn heard(views: *const MacNativeViews, others: Id) Id {
        if (!views.has_any) return others;
        const all = send(Id, objc.class("NSMutableArray"), "array", .{});
        if (others != null) send(void, all, "addObjectsFromArray:", .{others});
        for (views.holders) |holder| {
            if (holder == null) continue;
            if (objc.is_yes(send(objc.Bool, holder, "isHidden", .{}))) continue;
            send(void, all, "addObject:", .{holder});
        }
        return all;
    }
};
