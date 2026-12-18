const std = @import("std");
const Field = @import("cases.zig").Field;

const State = struct {
    texts: [3][]const u8 = @splat(""),

    fn clone(state: State, allocator: std.mem.Allocator) !State {
        var copy: State = .{};
        errdefer copy.deinit(allocator);
        for (state.texts, &copy.texts) |source, *target| {
            target.* = try allocator.dupe(u8, source);
        }
        return copy;
    }

    fn deinit(state: State, allocator: std.mem.Allocator) void {
        for (state.texts) |bytes| allocator.free(bytes);
    }
};

pub const Form = struct {
    allocator: std.mem.Allocator,
    state: State = .{},
    saved: ?State = null,

    pub fn init(allocator: std.mem.Allocator, _: u32) !Form {
        return .{ .allocator = allocator };
    }

    pub fn deinit(form: *Form, allocator: std.mem.Allocator) void {
        form.state.deinit(allocator);
        if (form.saved) |saved| saved.deinit(allocator);
    }

    pub fn edit(form: *Form, field: Field, bytes: []const u8) !void {
        const copy = try form.allocator.dupe(u8, bytes);
        const target = &form.state.texts[@backingInt(field)];
        form.allocator.free(target.*);
        target.* = copy;
    }

    pub fn text(form: *const Form, field: Field) []const u8 {
        return form.state.texts[@backingInt(field)];
    }

    pub fn problem(form: *const Form) ?Field {
        if (form.text(.name).len == 0) return .name;
        if (std.mem.indexOfScalar(u8, form.text(.email), '@') == null) return .email;
        return null;
    }

    pub fn save(form: *Form) !void {
        const copy = try form.state.clone(form.allocator);
        if (form.saved) |saved| saved.deinit(form.allocator);
        form.saved = copy;
    }

    pub fn restore(form: *Form) !void {
        const copy = try (form.saved orelse return).clone(form.allocator);
        form.state.deinit(form.allocator);
        form.state = copy;
    }
};
