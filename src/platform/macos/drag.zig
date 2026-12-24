//! What is dragged over the windows of the app, and out of them, on a Mac (ADR 0057). The system
//! has all of what is dragged from the start, so nothing is waited for.
//!
//! The limits and the news are the ones of Linux: what arrives goes through the same list of links.

const std = @import("std");
const builtin = @import("builtin");
const stdx = @import("stdx");
const Clipboard = @import("../clipboard.zig").Clipboard;
const ClipboardMemory = @import("../clipboard.zig").ClipboardMemory;
const DropNews = @import("../drop.zig").DropNews;
const EventQueue = @import("../event.zig").EventQueue;
const Id = objc.Id;
const Point = @import("../input.zig").Point;
const bytes_of_text = @import("clipboard.zig").bytes_of_text;
const now_ns = @import("../clock.zig").now_ns;
const objc = stdx.objc;
const pack = @import("../drop.zig").pack;
const paths_of_list = @import("../drop.zig").paths_of_list;
const WindowIndex = stdx.WindowIndex;
const send = objc.send;
const assert = stdx.assert;

extern const NSPasteboardTypeString: Id;
extern const NSPasteboardTypeFileURL: Id;
extern const NSPasteboardURLReadingFileURLsOnlyKey: Id;

const operation_none: usize = 0;
const operation_copy: usize = 1;
/// Of the picture of a file that goes with the pointer.
const icon_side = 32;

/// Where a drag starts: the view that was pressed, and the event of that press.
pub const Start = struct {
    view: Id,
    event: Id,
    /// Of the pointer now, in the view.
    at: objc.Point,
};

pub const MacDrag = struct {
    queue: *EventQueue,
    memory: *ClipboardMemory,
    /// Over a window of the app.
    coming: ?Coming = null,
    /// What the app said last, and of which window. It says it again only when it changes.
    said: struct { window: WindowIndex, kind: ?stdx.DropKind } = .{ .window = .main, .kind = null },
    /// Who tells the system that others get a copy. Made with the first drag.
    source: Id = null,
    /// A test looks at what the system would get instead.
    begin: *const fn (Start, Id, Id) void = &begin_session,

    const Coming = struct {
        window: WindowIndex,
        /// The one of the window or of a popup. Only to know who speaks.
        view: Id,
        at: Point,
        kinds: stdx.DropKinds,
        /// What the app takes where it is now.
        accepted: ?stdx.DropKind = null,
        /// The other program lets its thing be copied.
        may_copy: bool,
    };

    pub fn deinit(drag: *MacDrag) void {
        objc.release(drag.source);
        drag.* = undefined;
    }

    /// What a view says that it takes.
    pub fn register(view: Id) void {
        const kinds = [_]Id{ NSPasteboardTypeFileURL, NSPasteboardTypeString };
        send(void, view, "registerForDraggedTypes:", .{array_of(&kinds)});
    }

    // From another program.

    /// `info` is the `NSDraggingInfo` of the system.
    pub fn enter(drag: *MacDrag, window: WindowIndex, view: Id, at: Point, info: Id) void {
        const pasteboard = send(Id, info, "draggingPasteboard", .{});
        const operations = send(usize, info, "draggingSourceOperationMask", .{});
        drag.coming = .{
            .window = window,
            .view = view,
            .at = at,
            .kinds = .{
                .files = has(pasteboard, NSPasteboardTypeFileURL),
                .text = has(pasteboard, NSPasteboardTypeString),
            },
            // When it left and came back in one turn, the app hears nothing of it.
            .accepted = if (drag.said.window == window) drag.said.kind else null,
            .may_copy = operations & operation_copy != 0,
        };
        drag.tell_over();
    }

    /// The system says it again and again while nothing moves, and then it is no news.
    pub fn move(drag: *MacDrag, at: Point) void {
        const coming = &(drag.coming orelse return);
        if (std.meta.eql(coming.at, at)) return;
        coming.at = at;
        drag.tell_over();
    }

    fn tell_over(drag: *MacDrag) void {
        const coming = drag.coming.?;
        drag.push(coming.window, .{ .over = .{ .at = coming.at, .kinds = coming.kinds } });
    }

    /// One that it left before it came to another one says nothing any more.
    pub fn leave(drag: *MacDrag, view: Id) void {
        const coming = drag.coming orelse return;
        if (coming.view != view) return;
        drag.coming = null;
        drag.push(coming.window, .left);
    }

    /// What the app takes where it is now.
    pub fn accept(drag: *MacDrag, window: WindowIndex, kind: ?stdx.DropKind) void {
        drag.said = .{ .window = window, .kind = kind };
        const coming = &(drag.coming orelse return);
        if (coming.window == window) coming.accepted = kind;
    }

    /// What the system wants to hear: whether it would be copied here. The other program shows it.
    pub fn operation(drag: *const MacDrag) usize {
        const coming = drag.coming orelse return operation_none;
        const kind = coming.accepted orelse return operation_none;
        const is_taken = coming.may_copy and coming.kinds.has(kind);
        return if (is_taken) operation_copy else operation_none;
    }

    /// It was let go. False when nothing comes of it.
    pub fn take(drag: *MacDrag, info: Id) bool {
        const coming = drag.coming orelse return false;
        const is_taken = drag.operation() == operation_copy;
        drag.coming = null;
        const pool: objc.Pool = .start();
        defer pool.end();
        // The last one still has the memory.
        const bytes = if (is_taken and !drag.queue.has_dropped())
            drag.read(coming.accepted.?, send(Id, info, "draggingPasteboard", .{}))
        else
            null;
        drag.push(coming.window, if (bytes) |some|
            .{ .dropped = .{ .at = coming.at, .kind = coming.accepted.?, .bytes = some } }
        else
            .left);
        return bytes != null;
    }

    /// Null for nothing, and for more than fits: a part of it would look right.
    fn read(drag: *MacDrag, kind: stdx.DropKind, pasteboard: Id) ?[]const u8 {
        const room = drag.memory.dropped[0..drag.memory.limits.drop_bytes_max];
        switch (kind) {
            .text => {
                const text = send(Id, pasteboard, "stringForType:", .{NSPasteboardTypeString});
                const bytes = bytes_of_text(text) orelse return null;
                if (bytes.len > room.len) return null;
                @memcpy(room[0..bytes.len], bytes);
                return room[0..bytes.len];
            },
            .files => {
                const urls = files_of(pasteboard);
                var size: usize = 0;
                for (0..send(usize, urls, "count", .{})) |index| {
                    const url = send(Id, urls, "objectAtIndex:", .{index});
                    // Some programs name a file by its number, which only this Mac understands.
                    const named = send(Id, url, "filePathURL", .{}) orelse continue;
                    const path = objc.bytes_of(send(Id, named, "path", .{}));
                    if (path.len == 0) continue;
                    const links = pack(.{ .files = &.{path} }, room[size..]) catch return null;
                    size += links.len;
                }
                const paths = paths_of_list(room[0..size]);
                return if (paths.len == 0) null else paths;
            },
        }
    }

    fn push(drag: *MacDrag, window: WindowIndex, news: DropNews) void {
        drag.queue.push_in(now_ns(), window, .{ .drop = news });
    }

    // To another program.

    pub fn start(drag: *MacDrag, from: Start, what: stdx.Dragging) Clipboard.WriteError!void {
        const pool: objc.Pool = .start();
        defer pool.end();
        const bytes = try pack(what, drag.memory.dragged);
        const items = send(Id, objc.class("NSMutableArray"), "array", .{});
        switch (what) {
            .text => add_item(items, try text_of(bytes), null, from.at),
            .files => {
                var links = std.mem.tokenizeSequence(u8, bytes, "\r\n");
                while (links.next()) |link| {
                    const url = send(Id, objc.class("NSURL"), "URLWithString:", .{
                        try text_of(link),
                    }) orelse return error.NotText;
                    add_item(items, url, icon_of(url), from.at);
                }
            },
        }
        if (send(usize, items, "count", .{}) == 0) return error.NotAvailable;
        if (drag.source == null) {
            drag.source = send(Id, send(Id, source_class(), "alloc", .{}), "init", .{});
        }
        drag.begin(from, items, drag.source);
    }
};

fn begin_session(from: Start, items: Id, source: Id) void {
    // It would take the pointer of the person.
    assert(!builtin.is_test);
    _ = send(Id, from.view, "beginDraggingSessionWithItems:event:source:", .{
        items, from.event, source,
    });
}

/// A text goes without a picture, as on Linux: the pointer shows it.
fn add_item(items: Id, what: Id, picture: Id, at: objc.Point) void {
    const made = send(Id, objc.class("NSDraggingItem"), "alloc", .{});
    const item = send(Id, made, "initWithPasteboardWriter:", .{what});
    defer objc.release(item);
    const frame: objc.Rect = .{
        .origin = .{ .x = at.x - icon_side / 2, .y = at.y - icon_side / 2 },
        .size = .{ .width = icon_side, .height = icon_side },
    };
    send(void, item, "setDraggingFrame:contents:", .{ frame, picture });
    send(void, items, "addObject:", .{item});
}

fn icon_of(url: Id) Id {
    const workspace = send(Id, objc.class("NSWorkspace"), "sharedWorkspace", .{});
    return send(Id, workspace, "iconForFile:", .{send(Id, url, "path", .{})});
}

fn source_class() objc.Class {
    const made = objc.define("GpuziDragSource", "NSObject", &.{
        .{
            .name = "draggingSession:sourceOperationMaskForDraggingContext:",
            .types = "Q@:@q",
            .function = @ptrCast(&allow_copy),
        },
        .{
            .name = "ignoreModifierKeysForDraggingSession:",
            .types = "B@:@",
            .function = @ptrCast(&ignore_keys),
        },
    });
    objc.conform(made, "NSDraggingSource");
    return made;
}

fn allow_copy(_: Id, _: objc.Selector, _: Id, _: isize) callconv(.c) usize {
    return operation_copy;
}

/// They choose between moving and copying, and here it is always a copy.
fn ignore_keys(_: Id, _: objc.Selector, _: Id) callconv(.c) objc.Bool {
    return objc.bool_of(true);
}

fn has(pasteboard: Id, kind: Id) bool {
    return send(Id, pasteboard, "availableTypeFromArray:", .{array_of(&.{kind})}) != null;
}

fn files_of(pasteboard: Id) Id {
    const yes = send(Id, objc.class("NSNumber"), "numberWithBool:", .{objc.bool_of(true)});
    const options = send(Id, objc.class("NSDictionary"), "dictionaryWithObject:forKey:", .{
        yes, NSPasteboardURLReadingFileURLsOnlyKey,
    });
    const url_class: Id = @ptrCast(objc.class("NSURL"));
    return send(Id, pasteboard, "readObjectsForClasses:options:", .{
        array_of(&.{url_class}), options,
    });
}

fn array_of(objects: []const Id) Id {
    return send(Id, objc.class("NSArray"), "arrayWithObjects:count:", .{
        objects.ptr, objects.len,
    });
}

fn text_of(bytes: []const u8) error{OutOfMemory}!Id {
    const encoding_utf8: usize = 4;
    const text = send(Id, objc.class("NSString"), "alloc", .{});
    const made = send(Id, text, "initWithBytes:length:encoding:", .{
        bytes.ptr, bytes.len, encoding_utf8,
    }) orelse return error.OutOfMemory;
    return send(Id, made, "autorelease", .{});
}

test {
    _ = @import("drag_test.zig");
}
