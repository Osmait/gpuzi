const std = @import("std");
const framework = @import("framework.zig");

const State = struct { status: enum { idle, waiting, done } = .idle, code: u32 = 0 };

pub const App = struct {
    views: framework.Pool(State),

    pub const View = framework.Handle;
    pub const Request = struct { view: View };

    pub fn init(allocator: std.mem.Allocator) !App {
        return .{ .views = try .init(allocator, 4) };
    }

    pub fn deinit(app: *App, allocator: std.mem.Allocator) void {
        app.views.deinit(allocator);
    }

    pub fn open(app: *App) !View {
        return app.views.create(.{});
    }

    pub fn close(app: *App, view: View) void {
        app.views.destroy(view);
    }

    pub fn ask(app: *App, view: View) !Request {
        app.views.get(view).?.status = .waiting;
        return .{ .view = view };
    }

    /// False when the view that asked no longer exists.
    pub fn answer(app: *App, request: Request, code: u32) bool {
        const state = app.views.get(request.view) orelse return false;
        state.* = .{ .status = .done, .code = code };
        return true;
    }

    pub fn code_of(app: *const App, view: View) u32 {
        return app.views.get(view).?.code;
    }
};
