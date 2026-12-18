const std = @import("std");

const State = struct {
    status: enum { idle, waiting, done } = .idle,
    code: u32 = 0,
    request: ?*Pending = null,
};

const Pending = struct { view: ?*State };

pub const App = struct {
    allocator: std.mem.Allocator,

    pub const View = *State;
    pub const Request = *Pending;

    pub fn init(allocator: std.mem.Allocator) !App {
        return .{ .allocator = allocator };
    }

    pub fn deinit(_: *App, _: std.mem.Allocator) void {}

    pub fn open(app: *App) !View {
        const view = try app.allocator.create(State);
        view.* = .{};
        return view;
    }

    pub fn close(app: *App, view: View) void {
        if (view.request) |request| request.view = null;
        app.allocator.destroy(view);
    }

    pub fn ask(app: *App, view: View) !Request {
        const request = try app.allocator.create(Pending);
        if (view.request) |previous| previous.view = null;
        request.* = .{ .view = view };
        view.status = .waiting;
        view.request = request;
        return request;
    }

    /// False when the view that asked no longer exists.
    pub fn answer(app: *App, request: Request, code: u32) bool {
        defer app.allocator.destroy(request);
        const view = request.view orelse return false;
        view.* = .{ .status = .done, .code = code };
        return true;
    }

    pub fn code_of(_: *const App, view: View) u32 {
        return view.code;
    }
};
