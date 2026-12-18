const std = @import("std");
const framework = @import("framework.zig");
const Field = @import("cases.zig").Field;

const State = struct { texts: [3]framework.Text = @splat(.{}) };

pub const Form = struct {
    texts: framework.Texts,
    view: framework.View(State) = .{ .state = .{} },

    pub fn init(allocator: std.mem.Allocator, text_bytes_max: u32) !Form {
        return .{ .texts = try .init(allocator, text_bytes_max) };
    }

    pub fn deinit(form: *Form, allocator: std.mem.Allocator) void {
        form.texts.deinit(allocator);
    }

    pub fn edit(form: *Form, field: Field, bytes: []const u8) !void {
        form.view.state.texts[@backingInt(field)] = try form.texts.write(&form.view, bytes);
    }

    pub fn text(form: *const Form, field: Field) []const u8 {
        return form.texts.read(form.view.state.texts[@backingInt(field)]);
    }

    pub fn problem(form: *const Form) ?Field {
        if (form.text(.name).len == 0) return .name;
        if (std.mem.indexOfScalar(u8, form.text(.email), '@') == null) return .email;
        return null;
    }

    pub fn save(form: *Form) !void {
        form.view.save();
    }

    pub fn restore(form: *Form) !void {
        form.view.restore();
    }
};
