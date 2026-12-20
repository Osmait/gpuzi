//! The texts, the numbers and the colors of the app that every framework draws in gui-bench.
//!
//! Translated from `apps/shared/dashboard.rs` of https://github.com/zortax/gui-bench at 09e4a1f,
//! under the license Apache 2.0. The numbers have to be the same ones, or the comparison is worth
//! nothing.

const std = @import("std");
const gpuzi = @import("gpuzi");
const Color = gpuzi.Color;

pub fn hex(comptime value: u24) Color {
    return .{ .red = value >> 16, .green = (value >> 8) & 0xff, .blue = value & 0xff };
}

pub const white = hex(0xffffff);
pub const page_fill = hex(0xf3f4f6);
pub const ink = hex(0x111827);
pub const muted = hex(0x6b7280);
pub const rule = hex(0xe5e7eb);
pub const row_rule = hex(0xf3f4f6);
pub const row_hover = hex(0xeef2ff);
pub const primary = hex(0x4f46e5);
pub const header_fill = hex(0xf9fafb);
pub const control_border = hex(0xd1d5db);
pub const track = hex(0xe5e7eb);
pub const nav_text = hex(0xd1d5db);
pub const nav_muted = hex(0x9ca3af);
pub const nav_active = hex(0x1f2937);
pub const nav_hover = hex(0x374151);
pub const nav_icon = hex(0x4b5563);
pub const nav_icon_active = hex(0x818cf8);
pub const logo = hex(0x6366f1);
pub const badge = hex(0xef4444);
pub const user = hex(0xf59e0b);
pub const spark = hex(0xc7d2fe);
pub const bar = hex(0x6366f1);
pub const bar_previous = hex(0xc7d2fe);
pub const grid = hex(0xeef0f3);
pub const good: Pill = .{ .fill = hex(0xdcfce7), .ink = hex(0x166534) };
pub const bad: Pill = .{ .fill = hex(0xfee2e2), .ink = hex(0x991b1b) };

pub const Pill = struct { fill: Color, ink: Color };

pub const nav_items = [_][]const u8{
    "Overview", "Orders",   "Customers", "Products", "Analytics",
    "Reports",  "Messages", "Settings",  "Help",
};
pub const messages_item = 6;
pub const segments = [_][]const u8{ "Day", "Week", "Month" };
pub const menu_items = [_][]const u8{ "Export CSV", "Export PDF", "Print" };

pub const spark_bars = 12;
pub const chart_bars = 24;

pub const Kpi = struct {
    label: []const u8,
    value: []const u8,
    delta: []const u8,
    is_up: bool,
    spark: [spark_bars]f32,
};

pub const kpis = [4]Kpi{
    .{
        .label = "Total revenue",
        .value = "$84,254",
        .delta = "+12.4%",
        .is_up = true,
        .spark = .{ 14, 18, 16, 22, 20, 26, 24, 30, 28, 34, 38, 44 },
    },
    .{
        .label = "Active users",
        .value = "2,431",
        .delta = "+4.1%",
        .is_up = true,
        .spark = .{ 20, 22, 18, 24, 26, 22, 28, 30, 26, 32, 30, 34 },
    },
    .{
        .label = "Conversion",
        .value = "3.28%",
        .delta = "-0.6%",
        .is_up = false,
        .spark = .{ 36, 34, 38, 30, 32, 28, 30, 24, 26, 22, 20, 18 },
    },
    .{
        .label = "Avg. order",
        .value = "$94.12",
        .delta = "+1.9%",
        .is_up = true,
        .spark = .{ 24, 26, 22, 28, 24, 30, 28, 26, 32, 30, 34, 32 },
    },
};

/// Tick zero is how it starts. All the others give another number of the same shape.
pub fn kpi_value(buffer: []u8, card: u32, tick: u64) []const u8 {
    if (tick == 0) return kpis[card].value;
    const step = (tick * 37 + card * 11) % 97;
    var digits: [32]u8 = undefined;
    return switch (card) {
        0 => print(buffer, "${s}", .{thousands(&digits, 84_000 + step * 13)}),
        1 => print(buffer, "{s}", .{thousands(&digits, 2_400 + step)}),
        2 => print(buffer, "3.{d:0>2}%", .{step}),
        else => print(buffer, "${d}.{d:0>2}", .{ 90 + step % 9, step }),
    };
}

pub fn print(buffer: []u8, comptime format: []const u8, arguments: anytype) []const u8 {
    return std.fmt.bufPrint(buffer, format, arguments) catch unreachable;
}

/// With a comma between every three digits.
fn thousands(buffer: []u8, value: u64) []const u8 {
    if (value < 1_000) return print(buffer, "{d}", .{value});
    if (value < 1_000_000) return print(buffer, "{d},{d:0>3}", .{ value / 1_000, value % 1_000 });
    unreachable;
}

/// Between 40 and 216.
pub fn bar_height(series: u32, index: u32) f32 {
    const wave = [_]u32{ 0, 22, 48, 70, 88, 96, 90, 74, 52, 30, 12, 4 };
    const base = wave[(index + series * 3) % wave.len];
    const jitter = (index * 37 + series * 53) % 41;
    return @floatFromInt(40 + base + jitter + 20 * series);
}

pub fn previous_height(series: u32, index: u32) f32 {
    return @round(bar_height(series, (index + 5) % chart_bars) * 0.8);
}

/// In the order of the checkboxes.
pub const Status = enum(u2) {
    paid,
    pending,
    shipped,
    refunded,

    pub const all = std.enums.values(Status);

    pub fn label(status: Status) []const u8 {
        return switch (status) {
            .paid => "Paid",
            .pending => "Pending",
            .shipped => "Shipped",
            .refunded => "Refunded",
        };
    }

    pub fn pill(status: Status) Pill {
        return switch (status) {
            .paid => good,
            .refunded => bad,
            .shipped => .{ .fill = hex(0xdbeafe), .ink = hex(0x1e40af) },
            .pending => .{ .fill = hex(0xfef3c7), .ink = hex(0x92400e) },
        };
    }
};

const avatar_colors = [8]Color{
    hex(0xf87171), hex(0xfb923c), hex(0xfbbf24), hex(0x34d399),
    hex(0x22d3ee), hex(0x60a5fa), hex(0xa78bfa), hex(0xf472b6),
};
const first_names = [16][]const u8{
    "Olivia", "Liam",  "Emma",  "Noah",  "Ava", "Elias", "Mia",   "Lucas",
    "Sofia",  "Mateo", "Clara", "Jonas", "Lea", "Felix", "Hanna", "Theo",
};
const last_names = [13][]const u8{
    "Schmidt", "Garcia", "Nguyen", "Okafor", "Rossi", "Kowalski", "Silva",
    "Tanaka",  "Dubois", "Moreau", "Larsen", "Novak", "Petrov",
};

pub const Person = struct {
    first: []const u8,
    last: []const u8,
    avatar: Color,

    pub fn name(person: Person, buffer: []u8) []const u8 {
        return print(buffer, "{s} {s}", .{ person.first, person.last });
    }

    pub fn initials(person: Person, buffer: []u8) []const u8 {
        return print(buffer, "{c}{c}", .{ person.first[0], person.last[0] });
    }
};

pub const Order = struct {
    number: u32,
    customer: Person,
    status: Status,
    /// Out of a hundred.
    progress: u32,
    cents: u64,

    pub fn of(index: u32) Order {
        return .{
            .number = 10_200 + index,
            .customer = .{
                .first = first_names[index * 7 % first_names.len],
                .last = last_names[(index * 5 + index / 3) % last_names.len],
                .avatar = avatar_colors[index * 5 % avatar_colors.len],
            },
            .status = switch (index % 4) {
                0 => .paid,
                1 => .refunded,
                2 => .shipped,
                else => .pending,
            },
            .progress = (index * 37) % 101,
            .cents = cents_of(index),
        };
    }

    pub fn amount(order: Order, buffer: []u8) []const u8 {
        var digits: [32]u8 = undefined;
        const whole = thousands(&digits, order.cents / 100);
        return print(buffer, "${s}.{d:0>2}", .{ whole, order.cents % 100 });
    }

    pub fn matches(order: Order, wanted: []const u8) bool {
        if (wanted.len == 0) return true;
        var buffer: [64]u8 = undefined;
        return std.ascii.findIgnoreCase(order.customer.name(&buffer), wanted) != null;
    }
};

fn cents_of(index: u32) u64 {
    return @as(u64, index) * 7_919 % 500_000 + 1_000;
}

/// The largest amount first. Equal ones keep their order.
pub fn sort(orders: []u32) void {
    std.sort.block(u32, orders, {}, is_larger);
}

fn is_larger(_: void, left: u32, right: u32) bool {
    return cents_of(left) > cents_of(right);
}

const sentences = [12][]const u8{
    "The export for last quarter is ready and I attached the summary to the ticket.",
    "Could you take another look at the numbers for the northern region before the call?",
    "We shipped the fix this morning.",
    "Refunds are up a little this week, mostly from one campaign that ran with the wrong price.",
    "Thanks, that works for me.",
    "I moved the review to Thursday so that everyone from the warehouse team can join us.",
    "The new dashboard loads much faster on the old laptops, which the support team noticed at " ++
        "once.",
    "Please confirm the address.",
    "Two orders are still waiting for the customs papers and should go out early next week.",
    "Let me know if anything is missing.",
    "Conversion went down after the redesign of the checkout, so we are testing the old layout " ++
        "again.",
    "Great work on the launch!",
};

pub const Message = struct {
    author: Person,
    hour: u32,
    minute: u32,
    index: u32,

    pub const body_size_max = 3 * 100;

    pub fn of(index: u32) Message {
        return .{
            .author = .{
                .first = first_names[(index * 3 + 1) % first_names.len],
                .last = last_names[(index * 7 + 2) % last_names.len],
                .avatar = avatar_colors[index * 3 % avatar_colors.len],
            },
            .hour = 8 + index / 6 % 10,
            .minute = index * 7 % 60,
            .index = index,
        };
    }

    /// From one to three sentences.
    pub fn body(message: Message, buffer: *[body_size_max]u8) []const u8 {
        var size: usize = 0;
        for (0..message.index % 3 + 1) |step| {
            const sentence = sentences[(message.index * 5 + step * 7) % sentences.len];
            const gap = if (step == 0) "" else " ";
            size += print(buffer[size..], "{s}{s}", .{ gap, sentence }).len;
        }
        return buffer[0..size];
    }
};

test "dashboard data: the numbers are the ones that the others draw" {
    var buffer: [64]u8 = undefined;
    const expect_text = std.testing.expectEqualStrings;
    try expect_text("$10.00", Order.of(0).amount(&buffer));
    try expect_text("$304.70", Order.of(130).amount(&buffer));
    try expect_text("$4,998.97", Order.of(63).amount(&buffer));
    try std.testing.expectEqual(.refunded, Order.of(1).status);
    try expect_text("Olivia Schmidt", Order.of(0).customer.name(&buffer));
    try expect_text("$84,481", kpi_value(&buffer, 0, 1));
    var body: [Message.body_size_max]u8 = undefined;
    try std.testing.expectEqual(2, std.mem.count(u8, Message.of(2).body(&body), ". "));
}
