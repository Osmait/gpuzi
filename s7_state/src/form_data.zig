//! The way out of the rule: the texts are data of the app, of any length, saved by the app itself.

const std = @import("std");
const framework = @import("framework.zig");
const Field = @import("cases.zig").Field;

const State = struct { texts: framework.Handle };

const Texts = struct {
    fields: [3][]const u8 = @splat(""),

    fn snapshot(texts: *const Texts, allocator: std.mem.Allocator) !Texts {
        var copy: Texts = .{};
        errdefer copy.deinit(allocator);
        for (texts.fields, &copy.fields) |source, *target| {
            target.* = try allocator.dupe(u8, source);
        }
        return copy;
    }

    fn deinit(texts: *Texts, allocator: std.mem.Allocator) void {
        for (texts.fields) |bytes| allocator.free(bytes);
    }
};

pub const Form = struct {
    allocator: std.mem.Allocator,
    data: framework.Pool(Texts),
    view: framework.View(State),
    saved: ?Texts = null,

    pub fn init(allocator: std.mem.Allocator, _: u32) !Form {
        var data: framework.Pool(Texts) = try .init(allocator, 1);
        const texts = try data.create(.{});
        return .{ .allocator = allocator, .data = data, .view = .{ .state = .{ .texts = texts } } };
    }

    pub fn deinit(form: *Form, allocator: std.mem.Allocator) void {
        form.current().deinit(allocator);
        if (form.saved) |*saved| saved.deinit(allocator);
        form.data.deinit(allocator);
    }

    fn current(form: *const Form) *Texts {
        return form.data.get(form.view.state.texts).?;
    }

    pub fn edit(form: *Form, field: Field, bytes: []const u8) !void {
        const copy = try form.allocator.dupe(u8, bytes);
        const target = &form.current().fields[@backingInt(field)];
        form.allocator.free(target.*);
        target.* = copy;
    }

    pub fn text(form: *const Form, field: Field) []const u8 {
        return form.current().fields[@backingInt(field)];
    }

    pub fn problem(form: *const Form) ?Field {
        if (form.text(.name).len == 0) return .name;
        if (std.mem.indexOfScalar(u8, form.text(.email), '@') == null) return .email;
        return null;
    }

    pub fn save(form: *Form) !void {
        const copy = try form.current().snapshot(form.allocator);
        if (form.saved) |*saved| saved.deinit(form.allocator);
        form.saved = copy;
    }

    pub fn restore(form: *Form) !void {
        if (form.saved == null) return;
        const copy = try form.saved.?.snapshot(form.allocator);
        form.current().deinit(form.allocator);
        form.current().* = copy;
    }
};
