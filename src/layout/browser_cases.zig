//! Trees whose rectangles come from a browser, which shares no code with ours.
//!
//! How the numbers were obtained: each tree was written as nested `<div style="display: flex;
//! box-sizing: border-box">` with the same styles, and `content` as a rigid box of that size inside
//! the leaf. Firefox 161.0.1 laid them out without a window, and `getBoundingClientRect` gave each
//! box, from which the corner of its parent was subtracted. The program that did it is not kept
//! here. The trees are ours, chosen so that each one shows one rule.
//!
//! While the engine was written, 30,000 random trees of up to ten boxes were compared in the same
//! way. Seven differed, in combinations that nobody writes on purpose.
//!
//! The numbers of the last four, from "what is not stretched in a column leaves room for its
//! margins" on, are of WebKit, in macOS 27.2.1, and not of Firefox.

const std = @import("std");
const Engine = @import("engine.zig").Engine;
const Rect = @import("style.zig").Rect;
const Sample = @import("sample.zig").Sample;
const Size = @import("style.zig").Size;
const Style = @import("style.zig").Style;
const none = @import("tree.zig").none;

const Node = struct { parent: u32, style: Style, rect: Rect };
const Case = struct { name: []const u8, available: Size, nodes: []const Node };

/// Firefox keeps positions in sixtieths of a pixel.
const tolerance = 0.05;
const nodes_max = 16;

test "layout: the same rectangles as a browser" {
    try std.testing.expect(cases.len >= 40);
    var failed: u32 = 0;
    for (cases) |case| {
        var sample: Sample(nodes_max) = .{};
        for (case.nodes) |node| _ = sample.add(node.parent, node.style);
        var engine: Engine = try .init(std.testing.allocator, nodes_max);
        defer engine.deinit(std.testing.allocator);
        engine.compute(sample.tree(), 0, case.available);
        for (case.nodes, 0..) |node, index| {
            const found = engine.rects[index];
            if (is_close(node.rect, found)) continue;
            failed += 1;
            std.debug.print("{s}, box {d}: expected {any}, found {any}\n", .{
                case.name, index, node.rect, found,
            });
        }
    }
    try std.testing.expectEqual(0, failed);
}

fn is_close(expected: Rect, found: Rect) bool {
    return @abs(expected.x - found.x) <= tolerance and
        @abs(expected.y - found.y) <= tolerance and
        @abs(expected.width - found.width) <= tolerance and
        @abs(expected.height - found.height) <= tolerance;
}

const cases = [_]Case{
    .{
        .name = "a column stacks and stretches",
        .available = .{ .width = 100, .height = 100 },
        .nodes = &.{
            .{
                .parent = none,
                .style = .{},
                .rect = .{ .x = 0, .y = 0, .width = 100, .height = 100 },
            },
            .{
                .parent = 0,
                .style = .{ .content = .{ .width = 20, .height = 10 } },
                .rect = .{ .x = 0, .y = 0, .width = 100, .height = 10 },
            },
            .{
                .parent = 0,
                .style = .{ .content = .{ .width = 30, .height = 15 } },
                .rect = .{ .x = 0, .y = 10, .width = 100, .height = 15 },
            },
        },
    },
    .{
        .name = "a row stacks and stretches",
        .available = .{ .width = 100, .height = 50 },
        .nodes = &.{
            .{
                .parent = none,
                .style = .{ .direction = .row },
                .rect = .{ .x = 0, .y = 0, .width = 100, .height = 50 },
            },
            .{
                .parent = 0,
                .style = .{ .content = .{ .width = 20, .height = 10 } },
                .rect = .{ .x = 0, .y = 0, .width = 20, .height = 50 },
            },
            .{
                .parent = 0,
                .style = .{ .content = .{ .width = 30, .height = 15 } },
                .rect = .{ .x = 20, .y = 0, .width = 30, .height = 50 },
            },
        },
    },
    .{
        .name = "grow shares the free space",
        .available = .{ .width = 200, .height = 50 },
        .nodes = &.{
            .{
                .parent = none,
                .style = .{ .direction = .row },
                .rect = .{ .x = 0, .y = 0, .width = 200, .height = 50 },
            },
            .{
                .parent = 0,
                .style = .{ .grow = 1, .content = .{ .width = 20, .height = 10 } },
                .rect = .{ .x = 0, .y = 0, .width = 60, .height = 50 },
            },
            .{
                .parent = 0,
                .style = .{ .grow = 3, .content = .{ .width = 20, .height = 10 } },
                .rect = .{ .x = 60, .y = 0, .width = 140, .height = 50 },
            },
        },
    },
    .{
        .name = "grow below one leaves space",
        .available = .{ .width = 200, .height = 50 },
        .nodes = &.{
            .{
                .parent = none,
                .style = .{ .direction = .row },
                .rect = .{ .x = 0, .y = 0, .width = 200, .height = 50 },
            },
            .{
                .parent = 0,
                .style = .{ .grow = 0.25, .content = .{ .width = 20, .height = 10 } },
                .rect = .{ .x = 0, .y = 0, .width = 60, .height = 50 },
            },
            .{
                .parent = 0,
                .style = .{ .grow = 0.25, .content = .{ .width = 20, .height = 10 } },
                .rect = .{ .x = 60, .y = 0, .width = 60, .height = 50 },
            },
        },
    },
    .{
        .name = "grow stops at the maximum",
        .available = .{ .width = 200, .height = 50 },
        .nodes = &.{
            .{
                .parent = none,
                .style = .{ .direction = .row },
                .rect = .{ .x = 0, .y = 0, .width = 200, .height = 50 },
            },
            .{
                .parent = 0,
                .style = .{
                    .grow = 1,
                    .max_width = .{ .points = 30 },
                    .content = .{ .width = 10, .height = 10 },
                },
                .rect = .{ .x = 0, .y = 0, .width = 30, .height = 50 },
            },
            .{
                .parent = 0,
                .style = .{ .grow = 1, .content = .{ .width = 10, .height = 10 } },
                .rect = .{ .x = 30, .y = 0, .width = 60, .height = 50 },
            },
            .{
                .parent = 0,
                .style = .{ .grow = 2, .content = .{ .width = 10, .height = 10 } },
                .rect = .{ .x = 90, .y = 0, .width = 110, .height = 50 },
            },
        },
    },
    .{
        .name = "shrink follows factor and basis",
        .available = .{ .width = 100, .height = 50 },
        .nodes = &.{
            .{
                .parent = none,
                .style = .{ .direction = .row },
                .rect = .{ .x = 0, .y = 0, .width = 100, .height = 50 },
            },
            .{
                .parent = 0,
                .style = .{
                    .width = .{ .points = 100 },
                    .content = .{ .width = 0, .height = 10 },
                },
                .rect = .{ .x = 0, .y = 0, .width = 75, .height = 50 },
            },
            .{
                .parent = 0,
                .style = .{
                    .width = .{ .points = 50 },
                    .shrink = 2,
                    .content = .{ .width = 0, .height = 10 },
                },
                .rect = .{ .x = 75, .y = 0, .width = 25, .height = 50 },
            },
        },
    },
    .{
        .name = "shrink leaves the padding alone",
        .available = .{ .width = 60, .height = 50 },
        .nodes = &.{
            .{
                .parent = none,
                .style = .{ .direction = .row },
                .rect = .{ .x = 0, .y = 0, .width = 60, .height = 50 },
            },
            .{
                .parent = 0,
                .style = .{
                    .width = .{ .points = 50 },
                    .padding = .{ .left = 20, .right = 10 },
                    .content = .{ .width = 0, .height = 10 },
                },
                .rect = .{ .x = 0, .y = 0, .width = 38.567, .height = 50 },
            },
            .{
                .parent = 0,
                .style = .{
                    .width = .{ .points = 50 },
                    .content = .{ .width = 0, .height = 10 },
                },
                .rect = .{ .x = 38.567, .y = 0, .width = 21.433, .height = 50 },
            },
        },
    },
    .{
        .name = "shrink stops at the content",
        .available = .{ .width = 60, .height = 50 },
        .nodes = &.{
            .{
                .parent = none,
                .style = .{ .direction = .row },
                .rect = .{ .x = 0, .y = 0, .width = 60, .height = 50 },
            },
            .{
                .parent = 0,
                .style = .{
                    .width = .{ .points = 80 },
                    .content = .{ .width = 40, .height = 10 },
                },
                .rect = .{ .x = 0, .y = 0, .width = 40, .height = 50 },
            },
            .{
                .parent = 0,
                .style = .{
                    .width = .{ .points = 80 },
                    .content = .{ .width = 10, .height = 10 },
                },
                .rect = .{ .x = 40, .y = 0, .width = 20, .height = 50 },
            },
        },
    },
    .{
        .name = "a stated minimum of zero allows less than the content",
        .available = .{ .width = 60, .height = 50 },
        .nodes = &.{
            .{
                .parent = none,
                .style = .{ .direction = .row },
                .rect = .{ .x = 0, .y = 0, .width = 60, .height = 50 },
            },
            .{
                .parent = 0,
                .style = .{
                    .width = .{ .points = 80 },
                    .min_width = .{ .points = 0 },
                    .content = .{ .width = 40, .height = 10 },
                },
                .rect = .{ .x = 0, .y = 0, .width = 30, .height = 50 },
            },
            .{
                .parent = 0,
                .style = .{
                    .width = .{ .points = 80 },
                    .content = .{ .width = 10, .height = 10 },
                },
                .rect = .{ .x = 30, .y = 0, .width = 30, .height = 50 },
            },
        },
    },
    .{
        .name = "shrink zero overflows",
        .available = .{ .width = 60, .height = 50 },
        .nodes = &.{
            .{
                .parent = none,
                .style = .{ .direction = .row },
                .rect = .{ .x = 0, .y = 0, .width = 60, .height = 50 },
            },
            .{
                .parent = 0,
                .style = .{
                    .width = .{ .points = 50 },
                    .shrink = 0,
                    .content = .{ .width = 0, .height = 10 },
                },
                .rect = .{ .x = 0, .y = 0, .width = 50, .height = 50 },
            },
            .{
                .parent = 0,
                .style = .{
                    .width = .{ .points = 50 },
                    .shrink = 0,
                    .content = .{ .width = 0, .height = 10 },
                },
                .rect = .{ .x = 50, .y = 0, .width = 50, .height = 50 },
            },
        },
    },
    .{
        .name = "basis replaces the width",
        .available = .{ .width = 200, .height = 50 },
        .nodes = &.{
            .{
                .parent = none,
                .style = .{ .direction = .row },
                .rect = .{ .x = 0, .y = 0, .width = 200, .height = 50 },
            },
            .{
                .parent = 0,
                .style = .{
                    .basis = .{ .points = 70 },
                    .width = .{ .points = 20 },
                    .content = .{ .width = 10, .height = 10 },
                },
                .rect = .{ .x = 0, .y = 0, .width = 70, .height = 50 },
            },
            .{
                .parent = 0,
                .style = .{
                    .basis = .{ .percent = 25 },
                    .content = .{ .width = 10, .height = 10 },
                },
                .rect = .{ .x = 70, .y = 0, .width = 50, .height = 50 },
            },
        },
    },
    .{
        .name = "basis zero shares everything",
        .available = .{ .width = 200, .height = 50 },
        .nodes = &.{
            .{
                .parent = none,
                .style = .{ .direction = .row },
                .rect = .{ .x = 0, .y = 0, .width = 200, .height = 50 },
            },
            .{
                .parent = 0,
                .style = .{
                    .basis = .{ .points = 0 },
                    .grow = 1,
                    .content = .{ .width = 30, .height = 10 },
                },
                .rect = .{ .x = 0, .y = 0, .width = 100, .height = 50 },
            },
            .{
                .parent = 0,
                .style = .{
                    .basis = .{ .points = 0 },
                    .grow = 1,
                    .content = .{ .width = 10, .height = 10 },
                },
                .rect = .{ .x = 100, .y = 0, .width = 100, .height = 50 },
            },
        },
    },
    .{
        .name = "minimum beats maximum",
        .available = .{ .width = 200, .height = 100 },
        .nodes = &.{
            .{
                .parent = none,
                .style = .{},
                .rect = .{ .x = 0, .y = 0, .width = 200, .height = 100 },
            },
            .{
                .parent = 0,
                .style = .{
                    .width = .{ .points = 50 },
                    .min_width = .{ .points = 80 },
                    .max_width = .{ .points = 60 },
                    .height = .{ .points = 5 },
                    .min_height = .{ .points = 20 },
                    .content = .{ .width = 10, .height = 10 },
                },
                .rect = .{ .x = 0, .y = 0, .width = 80, .height = 20 },
            },
        },
    },
    .{
        .name = "percentages of the content box",
        .available = .{ .width = 200, .height = 100 },
        .nodes = &.{
            .{
                .parent = none,
                .style = .{
                    .padding = .{ .left = 10, .top = 10, .right = 10, .bottom = 10 },
                },
                .rect = .{ .x = 0, .y = 0, .width = 200, .height = 100 },
            },
            .{
                .parent = 0,
                .style = .{
                    .width = .{ .percent = 50 },
                    .height = .{ .percent = 25 },
                    .content = .{ .width = 5, .height = 5 },
                },
                .rect = .{ .x = 10, .y = 10, .width = 90, .height = 20 },
            },
        },
    },
    .{
        .name = "a percentage of an unknown height is automatic",
        .available = .{ .width = 200, .height = 100 },
        .nodes = &.{
            .{
                .parent = none,
                .style = .{ .direction = .row, .align_items = .start },
                .rect = .{ .x = 0, .y = 0, .width = 200, .height = 100 },
            },
            .{
                .parent = 0,
                .style = .{},
                .rect = .{ .x = 0, .y = 0, .width = 20, .height = 60 },
            },
            .{
                .parent = 1,
                .style = .{
                    .height = .{ .percent = 25 },
                    .content = .{ .width = 20, .height = 30 },
                },
                .rect = .{ .x = 0, .y = 0, .width = 20, .height = 30 },
            },
            .{
                .parent = 1,
                .style = .{ .content = .{ .width = 20, .height = 30 } },
                .rect = .{ .x = 0, .y = 30, .width = 20, .height = 30 },
            },
        },
    },
    .{
        .name = "a stretched height is definite",
        .available = .{ .width = 200, .height = 100 },
        .nodes = &.{
            .{
                .parent = none,
                .style = .{ .direction = .row },
                .rect = .{ .x = 0, .y = 0, .width = 200, .height = 100 },
            },
            .{
                .parent = 0,
                .style = .{},
                .rect = .{ .x = 0, .y = 0, .width = 20, .height = 100 },
            },
            .{
                .parent = 1,
                .style = .{
                    .height = .{ .percent = 50 },
                    .content = .{ .width = 20, .height = 30 },
                },
                .rect = .{ .x = 0, .y = 0, .width = 20, .height = 50 },
            },
        },
    },
    .{
        .name = "gap in a row",
        .available = .{ .width = 100, .height = 50 },
        .nodes = &.{
            .{
                .parent = none,
                .style = .{ .direction = .row, .gap = 10 },
                .rect = .{ .x = 0, .y = 0, .width = 100, .height = 50 },
            },
            .{
                .parent = 0,
                .style = .{ .content = .{ .width = 20, .height = 10 } },
                .rect = .{ .x = 0, .y = 0, .width = 20, .height = 50 },
            },
            .{
                .parent = 0,
                .style = .{ .content = .{ .width = 20, .height = 10 } },
                .rect = .{ .x = 30, .y = 0, .width = 20, .height = 50 },
            },
            .{
                .parent = 0,
                .style = .{ .grow = 1, .content = .{ .width = 0, .height = 10 } },
                .rect = .{ .x = 60, .y = 0, .width = 40, .height = 50 },
            },
        },
    },
    .{
        .name = "gap in a column",
        .available = .{ .width = 100, .height = 100 },
        .nodes = &.{
            .{
                .parent = none,
                .style = .{
                    .gap = 7,
                    .padding = .{ .left = 5, .top = 6, .right = 7, .bottom = 8 },
                },
                .rect = .{ .x = 0, .y = 0, .width = 100, .height = 100 },
            },
            .{
                .parent = 0,
                .style = .{ .content = .{ .width = 20, .height = 10 } },
                .rect = .{ .x = 5, .y = 6, .width = 88, .height = 10 },
            },
            .{
                .parent = 0,
                .style = .{ .content = .{ .width = 20, .height = 10 } },
                .rect = .{ .x = 5, .y = 23, .width = 88, .height = 10 },
            },
            .{
                .parent = 0,
                .style = .{ .grow = 1, .content = .{ .width = 0, .height = 10 } },
                .rect = .{ .x = 5, .y = 40, .width = 88, .height = 52 },
            },
        },
    },
    .{
        .name = "margins take space, also negative ones",
        .available = .{ .width = 100, .height = 50 },
        .nodes = &.{
            .{
                .parent = none,
                .style = .{ .direction = .row },
                .rect = .{ .x = 0, .y = 0, .width = 100, .height = 50 },
            },
            .{
                .parent = 0,
                .style = .{
                    .margin = .{ .left = 5, .top = 3, .right = 4, .bottom = 2 },
                    .content = .{ .width = 20, .height = 10 },
                },
                .rect = .{ .x = 5, .y = 3, .width = 20, .height = 45 },
            },
            .{
                .parent = 0,
                .style = .{
                    .margin = .{ .left = -6 },
                    .content = .{ .width = 20, .height = 10 },
                },
                .rect = .{ .x = 23, .y = 0, .width = 20, .height = 50 },
            },
        },
    },
    .{
        .name = "automatic margins push to the end",
        .available = .{ .width = 100, .height = 50 },
        .nodes = &.{
            .{
                .parent = none,
                .style = .{ .direction = .row },
                .rect = .{ .x = 0, .y = 0, .width = 100, .height = 50 },
            },
            .{
                .parent = 0,
                .style = .{ .content = .{ .width = 20, .height = 10 } },
                .rect = .{ .x = 0, .y = 0, .width = 20, .height = 50 },
            },
            .{
                .parent = 0,
                .style = .{
                    .margin_auto = .{ .left = true },
                    .content = .{ .width = 20, .height = 10 },
                },
                .rect = .{ .x = 80, .y = 0, .width = 20, .height = 50 },
            },
        },
    },
    .{
        .name = "automatic margins center",
        .available = .{ .width = 100, .height = 60 },
        .nodes = &.{
            .{
                .parent = none,
                .style = .{},
                .rect = .{ .x = 0, .y = 0, .width = 100, .height = 60 },
            },
            .{
                .parent = 0,
                .style = .{
                    .margin_auto = .{ .left = true, .top = true, .right = true, .bottom = true },
                    .content = .{ .width = 20, .height = 10 },
                },
                .rect = .{ .x = 40, .y = 25, .width = 20, .height = 10 },
            },
        },
    },
    .{
        .name = "automatic margins beat justify",
        .available = .{ .width = 100, .height = 50 },
        .nodes = &.{
            .{
                .parent = none,
                .style = .{ .direction = .row, .justify_content = .center },
                .rect = .{ .x = 0, .y = 0, .width = 100, .height = 50 },
            },
            .{
                .parent = 0,
                .style = .{
                    .margin_auto = .{ .right = true },
                    .content = .{ .width = 20, .height = 10 },
                },
                .rect = .{ .x = 0, .y = 0, .width = 20, .height = 50 },
            },
            .{
                .parent = 0,
                .style = .{ .content = .{ .width = 20, .height = 10 } },
                .rect = .{ .x = 80, .y = 0, .width = 20, .height = 50 },
            },
        },
    },
    .{
        .name = "justify end",
        .available = .{ .width = 150, .height = 30 },
        .nodes = &.{
            .{
                .parent = none,
                .style = .{ .direction = .row, .justify_content = .end },
                .rect = .{ .x = 0, .y = 0, .width = 150, .height = 30 },
            },
            .{
                .parent = 0,
                .style = .{ .content = .{ .width = 20, .height = 10 } },
                .rect = .{ .x = 60, .y = 0, .width = 20, .height = 30 },
            },
            .{
                .parent = 0,
                .style = .{ .content = .{ .width = 30, .height = 10 } },
                .rect = .{ .x = 80, .y = 0, .width = 30, .height = 30 },
            },
            .{
                .parent = 0,
                .style = .{ .content = .{ .width = 40, .height = 10 } },
                .rect = .{ .x = 110, .y = 0, .width = 40, .height = 30 },
            },
        },
    },
    .{
        .name = "justify center",
        .available = .{ .width = 150, .height = 30 },
        .nodes = &.{
            .{
                .parent = none,
                .style = .{ .direction = .row, .justify_content = .center },
                .rect = .{ .x = 0, .y = 0, .width = 150, .height = 30 },
            },
            .{
                .parent = 0,
                .style = .{ .content = .{ .width = 20, .height = 10 } },
                .rect = .{ .x = 30, .y = 0, .width = 20, .height = 30 },
            },
            .{
                .parent = 0,
                .style = .{ .content = .{ .width = 30, .height = 10 } },
                .rect = .{ .x = 50, .y = 0, .width = 30, .height = 30 },
            },
            .{
                .parent = 0,
                .style = .{ .content = .{ .width = 40, .height = 10 } },
                .rect = .{ .x = 80, .y = 0, .width = 40, .height = 30 },
            },
        },
    },
    .{
        .name = "justify space between",
        .available = .{ .width = 150, .height = 30 },
        .nodes = &.{
            .{
                .parent = none,
                .style = .{ .direction = .row, .justify_content = .space_between },
                .rect = .{ .x = 0, .y = 0, .width = 150, .height = 30 },
            },
            .{
                .parent = 0,
                .style = .{ .content = .{ .width = 20, .height = 10 } },
                .rect = .{ .x = 0, .y = 0, .width = 20, .height = 30 },
            },
            .{
                .parent = 0,
                .style = .{ .content = .{ .width = 30, .height = 10 } },
                .rect = .{ .x = 50, .y = 0, .width = 30, .height = 30 },
            },
            .{
                .parent = 0,
                .style = .{ .content = .{ .width = 40, .height = 10 } },
                .rect = .{ .x = 110, .y = 0, .width = 40, .height = 30 },
            },
        },
    },
    .{
        .name = "justify space around",
        .available = .{ .width = 150, .height = 30 },
        .nodes = &.{
            .{
                .parent = none,
                .style = .{ .direction = .row, .justify_content = .space_around },
                .rect = .{ .x = 0, .y = 0, .width = 150, .height = 30 },
            },
            .{
                .parent = 0,
                .style = .{ .content = .{ .width = 20, .height = 10 } },
                .rect = .{ .x = 10, .y = 0, .width = 20, .height = 30 },
            },
            .{
                .parent = 0,
                .style = .{ .content = .{ .width = 30, .height = 10 } },
                .rect = .{ .x = 50, .y = 0, .width = 30, .height = 30 },
            },
            .{
                .parent = 0,
                .style = .{ .content = .{ .width = 40, .height = 10 } },
                .rect = .{ .x = 100, .y = 0, .width = 40, .height = 30 },
            },
        },
    },
    .{
        .name = "justify space evenly",
        .available = .{ .width = 150, .height = 30 },
        .nodes = &.{
            .{
                .parent = none,
                .style = .{ .direction = .row, .justify_content = .space_evenly },
                .rect = .{ .x = 0, .y = 0, .width = 150, .height = 30 },
            },
            .{
                .parent = 0,
                .style = .{ .content = .{ .width = 20, .height = 10 } },
                .rect = .{ .x = 15, .y = 0, .width = 20, .height = 30 },
            },
            .{
                .parent = 0,
                .style = .{ .content = .{ .width = 30, .height = 10 } },
                .rect = .{ .x = 50, .y = 0, .width = 30, .height = 30 },
            },
            .{
                .parent = 0,
                .style = .{ .content = .{ .width = 40, .height = 10 } },
                .rect = .{ .x = 95, .y = 0, .width = 40, .height = 30 },
            },
        },
    },
    .{
        .name = "justify in a column",
        .available = .{ .width = 50, .height = 100 },
        .nodes = &.{
            .{
                .parent = none,
                .style = .{ .justify_content = .space_between },
                .rect = .{ .x = 0, .y = 0, .width = 50, .height = 100 },
            },
            .{
                .parent = 0,
                .style = .{ .content = .{ .width = 20, .height = 10 } },
                .rect = .{ .x = 0, .y = 0, .width = 50, .height = 10 },
            },
            .{
                .parent = 0,
                .style = .{ .content = .{ .width = 30, .height = 20 } },
                .rect = .{ .x = 0, .y = 80, .width = 50, .height = 20 },
            },
        },
    },
    .{
        .name = "spreading items that overflow starts",
        .available = .{ .width = 50, .height = 30 },
        .nodes = &.{
            .{
                .parent = none,
                .style = .{ .direction = .row, .justify_content = .space_evenly },
                .rect = .{ .x = 0, .y = 0, .width = 50, .height = 30 },
            },
            .{
                .parent = 0,
                .style = .{ .shrink = 0, .content = .{ .width = 40, .height = 10 } },
                .rect = .{ .x = 0, .y = 0, .width = 40, .height = 30 },
            },
            .{
                .parent = 0,
                .style = .{ .shrink = 0, .content = .{ .width = 40, .height = 10 } },
                .rect = .{ .x = 40, .y = 0, .width = 40, .height = 30 },
            },
        },
    },
    .{
        .name = "centering items that overflow keeps the center",
        .available = .{ .width = 50, .height = 30 },
        .nodes = &.{
            .{
                .parent = none,
                .style = .{ .direction = .row, .justify_content = .center },
                .rect = .{ .x = 0, .y = 0, .width = 50, .height = 30 },
            },
            .{
                .parent = 0,
                .style = .{ .shrink = 0, .content = .{ .width = 40, .height = 10 } },
                .rect = .{ .x = -15, .y = 0, .width = 40, .height = 30 },
            },
            .{
                .parent = 0,
                .style = .{ .shrink = 0, .content = .{ .width = 40, .height = 10 } },
                .rect = .{ .x = 25, .y = 0, .width = 40, .height = 30 },
            },
        },
    },
    .{
        .name = "align items and align self",
        .available = .{ .width = 150, .height = 50 },
        .nodes = &.{
            .{
                .parent = none,
                .style = .{ .direction = .row, .align_items = .center },
                .rect = .{ .x = 0, .y = 0, .width = 150, .height = 50 },
            },
            .{
                .parent = 0,
                .style = .{ .content = .{ .width = 20, .height = 10 } },
                .rect = .{ .x = 0, .y = 20, .width = 20, .height = 10 },
            },
            .{
                .parent = 0,
                .style = .{
                    .align_self = .start,
                    .content = .{ .width = 20, .height = 10 },
                },
                .rect = .{ .x = 20, .y = 0, .width = 20, .height = 10 },
            },
            .{
                .parent = 0,
                .style = .{
                    .align_self = .end,
                    .content = .{ .width = 20, .height = 10 },
                },
                .rect = .{ .x = 40, .y = 40, .width = 20, .height = 10 },
            },
            .{
                .parent = 0,
                .style = .{
                    .align_self = .stretch,
                    .content = .{ .width = 20, .height = 10 },
                },
                .rect = .{ .x = 60, .y = 0, .width = 20, .height = 50 },
            },
        },
    },
    .{
        .name = "align in a column fits the content",
        .available = .{ .width = 100, .height = 60 },
        .nodes = &.{
            .{
                .parent = none,
                .style = .{ .align_items = .end },
                .rect = .{ .x = 0, .y = 0, .width = 100, .height = 60 },
            },
            .{
                .parent = 0,
                .style = .{ .direction = .row },
                .rect = .{ .x = 60, .y = 0, .width = 40, .height = 10 },
            },
            .{
                .parent = 1,
                .style = .{ .content = .{ .width = 15, .height = 10 } },
                .rect = .{ .x = 0, .y = 0, .width = 15, .height = 10 },
            },
            .{
                .parent = 1,
                .style = .{ .content = .{ .width = 25, .height = 10 } },
                .rect = .{ .x = 15, .y = 0, .width = 25, .height = 10 },
            },
        },
    },
    .{
        .name = "stretching respects the maximum",
        .available = .{ .width = 100, .height = 60 },
        .nodes = &.{
            .{
                .parent = none,
                .style = .{ .direction = .row },
                .rect = .{ .x = 0, .y = 0, .width = 100, .height = 60 },
            },
            .{
                .parent = 0,
                .style = .{
                    .max_height = .{ .points = 30 },
                    .content = .{ .width = 20, .height = 10 },
                },
                .rect = .{ .x = 0, .y = 0, .width = 20, .height = 30 },
            },
            .{
                .parent = 0,
                .style = .{
                    .height = .{ .points = 10 },
                    .content = .{ .width = 20, .height = 10 },
                },
                .rect = .{ .x = 20, .y = 0, .width = 20, .height = 10 },
            },
        },
    },
    .{
        .name = "a row wraps",
        .available = .{ .width = 100, .height = 90 },
        .nodes = &.{
            .{
                .parent = none,
                .style = .{
                    .direction = .row,
                    .wrap = true,
                    .align_content = .start,
                },
                .rect = .{ .x = 0, .y = 0, .width = 100, .height = 90 },
            },
            .{
                .parent = 0,
                .style = .{ .content = .{ .width = 40, .height = 10 } },
                .rect = .{ .x = 0, .y = 0, .width = 40, .height = 20 },
            },
            .{
                .parent = 0,
                .style = .{ .content = .{ .width = 40, .height = 20 } },
                .rect = .{ .x = 40, .y = 0, .width = 40, .height = 20 },
            },
            .{
                .parent = 0,
                .style = .{ .content = .{ .width = 40, .height = 15 } },
                .rect = .{ .x = 0, .y = 20, .width = 40, .height = 15 },
            },
        },
    },
    .{
        .name = "gap decides where a row wraps",
        .available = .{ .width = 100, .height = 90 },
        .nodes = &.{
            .{
                .parent = none,
                .style = .{
                    .direction = .row,
                    .wrap = true,
                    .gap = 10,
                    .align_content = .start,
                },
                .rect = .{ .x = 0, .y = 0, .width = 100, .height = 90 },
            },
            .{
                .parent = 0,
                .style = .{ .content = .{ .width = 45, .height = 10 } },
                .rect = .{ .x = 0, .y = 0, .width = 45, .height = 20 },
            },
            .{
                .parent = 0,
                .style = .{ .content = .{ .width = 45, .height = 20 } },
                .rect = .{ .x = 55, .y = 0, .width = 45, .height = 20 },
            },
            .{
                .parent = 0,
                .style = .{ .content = .{ .width = 45, .height = 15 } },
                .rect = .{ .x = 0, .y = 30, .width = 45, .height = 15 },
            },
            .{
                .parent = 0,
                .style = .{ .content = .{ .width = 46, .height = 15 } },
                .rect = .{ .x = 0, .y = 55, .width = 46, .height = 15 },
            },
        },
    },
    .{
        .name = "each line grows by itself",
        .available = .{ .width = 100, .height = 60 },
        .nodes = &.{
            .{
                .parent = none,
                .style = .{ .direction = .row, .wrap = true },
                .rect = .{ .x = 0, .y = 0, .width = 100, .height = 60 },
            },
            .{
                .parent = 0,
                .style = .{ .grow = 1, .content = .{ .width = 60, .height = 10 } },
                .rect = .{ .x = 0, .y = 0, .width = 100, .height = 30 },
            },
            .{
                .parent = 0,
                .style = .{ .grow = 1, .content = .{ .width = 60, .height = 10 } },
                .rect = .{ .x = 0, .y = 30, .width = 70, .height = 30 },
            },
            .{
                .parent = 0,
                .style = .{ .grow = 1, .content = .{ .width = 20, .height = 10 } },
                .rect = .{ .x = 70, .y = 30, .width = 30, .height = 30 },
            },
        },
    },
    .{
        .name = "the height of a wrapped row follows its width",
        .available = .{ .width = 100, .height = 200 },
        .nodes = &.{
            .{
                .parent = none,
                .style = .{},
                .rect = .{ .x = 0, .y = 0, .width = 100, .height = 200 },
            },
            .{
                .parent = 0,
                .style = .{ .direction = .row, .wrap = true, .gap = 5 },
                .rect = .{ .x = 0, .y = 0, .width = 100, .height = 40 },
            },
            .{
                .parent = 1,
                .style = .{ .content = .{ .width = 40, .height = 10 } },
                .rect = .{ .x = 0, .y = 0, .width = 40, .height = 20 },
            },
            .{
                .parent = 1,
                .style = .{ .content = .{ .width = 40, .height = 20 } },
                .rect = .{ .x = 45, .y = 0, .width = 40, .height = 20 },
            },
            .{
                .parent = 1,
                .style = .{ .content = .{ .width = 40, .height = 15 } },
                .rect = .{ .x = 0, .y = 25, .width = 40, .height = 15 },
            },
            .{
                .parent = 0,
                .style = .{ .content = .{ .width = 10, .height = 10 } },
                .rect = .{ .x = 0, .y = 40, .width = 100, .height = 10 },
            },
        },
    },
    .{
        .name = "align content end",
        .available = .{ .width = 60, .height = 100 },
        .nodes = &.{
            .{
                .parent = none,
                .style = .{ .direction = .row, .wrap = true, .align_content = .end },
                .rect = .{ .x = 0, .y = 0, .width = 60, .height = 100 },
            },
            .{
                .parent = 0,
                .style = .{ .content = .{ .width = 40, .height = 10 } },
                .rect = .{ .x = 0, .y = 60, .width = 40, .height = 10 },
            },
            .{
                .parent = 0,
                .style = .{ .content = .{ .width = 40, .height = 20 } },
                .rect = .{ .x = 0, .y = 70, .width = 40, .height = 20 },
            },
            .{
                .parent = 0,
                .style = .{ .content = .{ .width = 40, .height = 10 } },
                .rect = .{ .x = 0, .y = 90, .width = 40, .height = 10 },
            },
        },
    },
    .{
        .name = "align content center",
        .available = .{ .width = 60, .height = 100 },
        .nodes = &.{
            .{
                .parent = none,
                .style = .{
                    .direction = .row,
                    .wrap = true,
                    .align_content = .center,
                },
                .rect = .{ .x = 0, .y = 0, .width = 60, .height = 100 },
            },
            .{
                .parent = 0,
                .style = .{ .content = .{ .width = 40, .height = 10 } },
                .rect = .{ .x = 0, .y = 30, .width = 40, .height = 10 },
            },
            .{
                .parent = 0,
                .style = .{ .content = .{ .width = 40, .height = 20 } },
                .rect = .{ .x = 0, .y = 40, .width = 40, .height = 20 },
            },
            .{
                .parent = 0,
                .style = .{ .content = .{ .width = 40, .height = 10 } },
                .rect = .{ .x = 0, .y = 60, .width = 40, .height = 10 },
            },
        },
    },
    .{
        .name = "align content space between",
        .available = .{ .width = 60, .height = 100 },
        .nodes = &.{
            .{
                .parent = none,
                .style = .{
                    .direction = .row,
                    .wrap = true,
                    .align_content = .space_between,
                },
                .rect = .{ .x = 0, .y = 0, .width = 60, .height = 100 },
            },
            .{
                .parent = 0,
                .style = .{ .content = .{ .width = 40, .height = 10 } },
                .rect = .{ .x = 0, .y = 0, .width = 40, .height = 10 },
            },
            .{
                .parent = 0,
                .style = .{ .content = .{ .width = 40, .height = 20 } },
                .rect = .{ .x = 0, .y = 40, .width = 40, .height = 20 },
            },
            .{
                .parent = 0,
                .style = .{ .content = .{ .width = 40, .height = 10 } },
                .rect = .{ .x = 0, .y = 90, .width = 40, .height = 10 },
            },
        },
    },
    .{
        .name = "align content space around",
        .available = .{ .width = 60, .height = 100 },
        .nodes = &.{
            .{
                .parent = none,
                .style = .{
                    .direction = .row,
                    .wrap = true,
                    .align_content = .space_around,
                },
                .rect = .{ .x = 0, .y = 0, .width = 60, .height = 100 },
            },
            .{
                .parent = 0,
                .style = .{ .content = .{ .width = 40, .height = 10 } },
                .rect = .{ .x = 0, .y = 10, .width = 40, .height = 10 },
            },
            .{
                .parent = 0,
                .style = .{ .content = .{ .width = 40, .height = 20 } },
                .rect = .{ .x = 0, .y = 40, .width = 40, .height = 20 },
            },
            .{
                .parent = 0,
                .style = .{ .content = .{ .width = 40, .height = 10 } },
                .rect = .{ .x = 0, .y = 80, .width = 40, .height = 10 },
            },
        },
    },
    .{
        .name = "align content space evenly",
        .available = .{ .width = 60, .height = 100 },
        .nodes = &.{
            .{
                .parent = none,
                .style = .{
                    .direction = .row,
                    .wrap = true,
                    .align_content = .space_evenly,
                },
                .rect = .{ .x = 0, .y = 0, .width = 60, .height = 100 },
            },
            .{
                .parent = 0,
                .style = .{ .content = .{ .width = 40, .height = 10 } },
                .rect = .{ .x = 0, .y = 15, .width = 40, .height = 10 },
            },
            .{
                .parent = 0,
                .style = .{ .content = .{ .width = 40, .height = 20 } },
                .rect = .{ .x = 0, .y = 40, .width = 40, .height = 20 },
            },
            .{
                .parent = 0,
                .style = .{ .content = .{ .width = 40, .height = 10 } },
                .rect = .{ .x = 0, .y = 75, .width = 40, .height = 10 },
            },
        },
    },
    .{
        .name = "align content stretch",
        .available = .{ .width = 60, .height = 100 },
        .nodes = &.{
            .{
                .parent = none,
                .style = .{
                    .direction = .row,
                    .wrap = true,
                    .align_content = .stretch,
                },
                .rect = .{ .x = 0, .y = 0, .width = 60, .height = 100 },
            },
            .{
                .parent = 0,
                .style = .{ .content = .{ .width = 40, .height = 10 } },
                .rect = .{ .x = 0, .y = 0, .width = 40, .height = 30 },
            },
            .{
                .parent = 0,
                .style = .{ .content = .{ .width = 40, .height = 20 } },
                .rect = .{ .x = 0, .y = 30, .width = 40, .height = 40 },
            },
            .{
                .parent = 0,
                .style = .{ .content = .{ .width = 40, .height = 10 } },
                .rect = .{ .x = 0, .y = 70, .width = 40, .height = 30 },
            },
        },
    },
    .{
        .name = "a column wraps and stretches its lines",
        .available = .{ .width = 100, .height = 60 },
        .nodes = &.{
            .{
                .parent = none,
                .style = .{ .wrap = true },
                .rect = .{ .x = 0, .y = 0, .width = 100, .height = 60 },
            },
            .{
                .parent = 0,
                .style = .{ .content = .{ .width = 20, .height = 30 } },
                .rect = .{ .x = 0, .y = 0, .width = 60, .height = 30 },
            },
            .{
                .parent = 0,
                .style = .{ .content = .{ .width = 30, .height = 25 } },
                .rect = .{ .x = 0, .y = 30, .width = 60, .height = 25 },
            },
            .{
                .parent = 0,
                .style = .{ .content = .{ .width = 10, .height = 20 } },
                .rect = .{ .x = 60, .y = 0, .width = 40, .height = 20 },
            },
        },
    },
    .{
        .name = "what a wrapped column stretches is arranged again",
        .available = .{ .width = 100, .height = 60 },
        .nodes = &.{
            .{
                .parent = none,
                .style = .{ .wrap = true },
                .rect = .{ .x = 0, .y = 0, .width = 100, .height = 60 },
            },
            .{
                .parent = 0,
                .style = .{ .content = .{ .width = 20, .height = 40 } },
                .rect = .{ .x = 0, .y = 0, .width = 46.5, .height = 40 },
            },
            .{
                .parent = 0,
                .style = .{ .direction = .row, .gap = 2 },
                .rect = .{ .x = 46.5, .y = 0, .width = 53.5, .height = 30 },
            },
            .{
                .parent = 2,
                .style = .{ .grow = 1, .content = .{ .width = 15, .height = 30 } },
                .rect = .{ .x = 0, .y = 0, .width = 41.5, .height = 30 },
            },
            .{
                .parent = 2,
                .style = .{ .content = .{ .width = 10, .height = 10 } },
                .rect = .{ .x = 43.5, .y = 0, .width = 10, .height = 30 },
            },
        },
    },
    .{
        .name = "absolute with insets",
        .available = .{ .width = 100, .height = 80 },
        .nodes = &.{
            .{
                .parent = none,
                .style = .{
                    .padding = .{ .left = 10, .top = 10, .right = 10, .bottom = 10 },
                },
                .rect = .{ .x = 0, .y = 0, .width = 100, .height = 80 },
            },
            .{
                .parent = 0,
                .style = .{
                    .position = .absolute,
                    .inset = .{
                        .left = .{ .points = 5 },
                        .top = .{ .points = 6 },
                        .right = .{ .points = 7 },
                        .bottom = .{ .points = 8 },
                    },
                    .content = .{ .width = 5, .height = 5 },
                },
                .rect = .{ .x = 5, .y = 6, .width = 88, .height = 66 },
            },
            .{
                .parent = 0,
                .style = .{ .content = .{ .width = 20, .height = 10 } },
                .rect = .{ .x = 10, .y = 10, .width = 80, .height = 10 },
            },
        },
    },
    .{
        .name = "absolute from the right and the bottom",
        .available = .{ .width = 100, .height = 80 },
        .nodes = &.{
            .{
                .parent = none,
                .style = .{},
                .rect = .{ .x = 0, .y = 0, .width = 100, .height = 80 },
            },
            .{
                .parent = 0,
                .style = .{
                    .position = .absolute,
                    .inset = .{ .right = .{ .points = 5 }, .bottom = .{ .percent = 10 } },
                    .margin = .{ .left = 1, .top = 2, .right = 3, .bottom = 4 },
                    .content = .{ .width = 15, .height = 12 },
                },
                .rect = .{ .x = 77, .y = 56, .width = 15, .height = 12 },
            },
        },
    },
    .{
        .name = "absolute without insets goes where it would alone",
        .available = .{ .width = 100, .height = 80 },
        .nodes = &.{
            .{
                .parent = none,
                .style = .{
                    .direction = .row,
                    .justify_content = .center,
                    .align_items = .end,
                    .padding = .{ .left = 10, .bottom = 4 },
                },
                .rect = .{ .x = 0, .y = 0, .width = 100, .height = 80 },
            },
            .{
                .parent = 0,
                .style = .{ .content = .{ .width = 20, .height = 10 } },
                .rect = .{ .x = 45, .y = 66, .width = 20, .height = 10 },
            },
            .{
                .parent = 0,
                .style = .{
                    .position = .absolute,
                    .content = .{ .width = 16, .height = 12 },
                },
                .rect = .{ .x = 47, .y = 64, .width = 16, .height = 12 },
            },
        },
    },
    .{
        .name = "absolute with percentages of the padding box",
        .available = .{ .width = 100, .height = 80 },
        .nodes = &.{
            .{
                .parent = none,
                .style = .{
                    .padding = .{ .left = 10, .top = 10, .right = 10, .bottom = 10 },
                },
                .rect = .{ .x = 0, .y = 0, .width = 100, .height = 80 },
            },
            .{
                .parent = 0,
                .style = .{
                    .position = .absolute,
                    .width = .{ .percent = 50 },
                    .height = .{ .percent = 25 },
                    .inset = .{ .left = .{ .percent = 10 }, .top = .{ .percent = 10 } },
                    .content = .{ .width = 5, .height = 5 },
                },
                .rect = .{ .x = 10, .y = 8, .width = 50, .height = 20 },
            },
        },
    },
    .{
        .name = "absolute centered by automatic margins",
        .available = .{ .width = 100, .height = 80 },
        .nodes = &.{
            .{
                .parent = none,
                .style = .{},
                .rect = .{ .x = 0, .y = 0, .width = 100, .height = 80 },
            },
            .{
                .parent = 0,
                .style = .{
                    .position = .absolute,
                    .width = .{ .points = 40 },
                    .height = .{ .points = 20 },
                    .inset = .{
                        .left = .{ .points = 0 },
                        .top = .{ .points = 0 },
                        .right = .{ .points = 0 },
                        .bottom = .{ .points = 0 },
                    },
                    .margin_auto = .{ .left = true, .top = true, .right = true, .bottom = true },
                    .content = .{ .width = 0, .height = 0 },
                },
                .rect = .{ .x = 30, .y = 30, .width = 40, .height = 20 },
            },
        },
    },
    .{
        .name = "a row as wide as its content",
        .available = .{ .width = 200, .height = 50 },
        .nodes = &.{
            .{
                .parent = none,
                .style = .{ .align_items = .start },
                .rect = .{ .x = 0, .y = 0, .width = 200, .height = 50 },
            },
            .{
                .parent = 0,
                .style = .{
                    .direction = .row,
                    .padding = .{ .left = 3, .top = 2, .right = 3, .bottom = 2 },
                    .gap = 4,
                },
                .rect = .{ .x = 0, .y = 0, .width = 66, .height = 14 },
            },
            .{
                .parent = 1,
                .style = .{ .content = .{ .width = 20, .height = 10 } },
                .rect = .{ .x = 3, .y = 2, .width = 20, .height = 10 },
            },
            .{
                .parent = 1,
                .style = .{
                    .margin = .{ .left = 1, .right = 1 },
                    .content = .{ .width = 30, .height = 10 },
                },
                .rect = .{ .x = 28, .y = 2, .width = 30, .height = 10 },
            },
            .{
                .parent = 1,
                .style = .{
                    .width = .{ .percent = 50 },
                    .content = .{ .width = 0, .height = 0 },
                },
                .rect = .{ .x = 63, .y = 2, .width = 0, .height = 10 },
            },
        },
    },
    .{
        .name = "a row that does not wrap keeps the width of its content",
        .available = .{ .width = 60, .height = 50 },
        .nodes = &.{
            .{
                .parent = none,
                .style = .{ .align_items = .start },
                .rect = .{ .x = 0, .y = 0, .width = 60, .height = 50 },
            },
            .{
                .parent = 0,
                .style = .{ .direction = .row, .gap = 4 },
                .rect = .{ .x = 0, .y = 0, .width = 74, .height = 10 },
            },
            .{
                .parent = 1,
                .style = .{ .content = .{ .width = 40, .height = 10 } },
                .rect = .{ .x = 0, .y = 0, .width = 40, .height = 10 },
            },
            .{
                .parent = 1,
                .style = .{ .content = .{ .width = 30, .height = 10 } },
                .rect = .{ .x = 44, .y = 0, .width = 30, .height = 10 },
            },
        },
    },
    .{
        .name = "a wrapped row fits the space it has",
        .available = .{ .width = 90, .height = 100 },
        .nodes = &.{
            .{
                .parent = none,
                .style = .{ .align_items = .start },
                .rect = .{ .x = 0, .y = 0, .width = 90, .height = 100 },
            },
            .{
                .parent = 0,
                .style = .{ .direction = .row, .wrap = true },
                .rect = .{ .x = 0, .y = 0, .width = 90, .height = 20 },
            },
            .{
                .parent = 1,
                .style = .{ .content = .{ .width = 40, .height = 10 } },
                .rect = .{ .x = 0, .y = 0, .width = 40, .height = 10 },
            },
            .{
                .parent = 1,
                .style = .{ .content = .{ .width = 40, .height = 10 } },
                .rect = .{ .x = 40, .y = 0, .width = 40, .height = 10 },
            },
            .{
                .parent = 1,
                .style = .{ .content = .{ .width = 40, .height = 10 } },
                .rect = .{ .x = 0, .y = 10, .width = 40, .height = 10 },
            },
        },
    },
    .{
        .name = "a minimum height lets a column grow",
        .available = .{ .width = 100, .height = 100 },
        .nodes = &.{
            .{
                .parent = none,
                .style = .{ .align_items = .start },
                .rect = .{ .x = 0, .y = 0, .width = 100, .height = 100 },
            },
            .{
                .parent = 0,
                .style = .{ .min_height = .{ .points = 60 } },
                .rect = .{ .x = 0, .y = 0, .width = 20, .height = 60 },
            },
            .{
                .parent = 1,
                .style = .{ .grow = 1, .content = .{ .width = 20, .height = 10 } },
                .rect = .{ .x = 0, .y = 0, .width = 20, .height = 50 },
            },
            .{
                .parent = 1,
                .style = .{ .content = .{ .width = 20, .height = 10 } },
                .rect = .{ .x = 0, .y = 50, .width = 20, .height = 10 },
            },
        },
    },
    .{
        .name = "a list next to a sidebar",
        .available = .{ .width = 300, .height = 100 },
        .nodes = &.{
            .{
                .parent = none,
                .style = .{ .direction = .row },
                .rect = .{ .x = 0, .y = 0, .width = 300, .height = 100 },
            },
            .{
                .parent = 0,
                .style = .{
                    .width = .{ .points = 80 },
                    .shrink = 0,
                    .content = .{ .width = 0, .height = 0 },
                },
                .rect = .{ .x = 0, .y = 0, .width = 80, .height = 100 },
            },
            .{
                .parent = 0,
                .style = .{
                    .grow = 1,
                    .basis = .{ .points = 0 },
                    .min_width = .{ .points = 0 },
                    .padding = .{ .left = 4, .top = 4, .right = 4, .bottom = 4 },
                    .gap = 2,
                },
                .rect = .{ .x = 80, .y = 0, .width = 220, .height = 100 },
            },
            .{
                .parent = 2,
                .style = .{
                    .direction = .row,
                    .height = .{ .points = 20 },
                    .align_items = .center,
                    .gap = 6,
                    .padding = .{ .left = 8, .right = 8 },
                },
                .rect = .{ .x = 4, .y = 4, .width = 212, .height = 20 },
            },
            .{
                .parent = 3,
                .style = .{ .content = .{ .width = 12, .height = 12 } },
                .rect = .{ .x = 8, .y = 4, .width = 12, .height = 12 },
            },
            .{
                .parent = 3,
                .style = .{ .grow = 1, .content = .{ .width = 60, .height = 14 } },
                .rect = .{ .x = 26, .y = 3, .width = 142, .height = 14 },
            },
            .{
                .parent = 3,
                .style = .{ .content = .{ .width = 30, .height = 10 } },
                .rect = .{ .x = 174, .y = 5, .width = 30, .height = 10 },
            },
            .{
                .parent = 2,
                .style = .{ .direction = .row, .height = .{ .points = 20 } },
                .rect = .{ .x = 4, .y = 26, .width = 212, .height = 20 },
            },
            .{
                .parent = 7,
                .style = .{ .content = .{ .width = 400, .height = 14 } },
                .rect = .{ .x = 0, .y = 0, .width = 400, .height = 20 },
            },
        },
    },
    .{
        .name = "a dialog in the middle",
        .available = .{ .width = 300, .height = 200 },
        .nodes = &.{
            .{
                .parent = none,
                .style = .{},
                .rect = .{ .x = 0, .y = 0, .width = 300, .height = 200 },
            },
            .{
                .parent = 0,
                .style = .{
                    .position = .absolute,
                    .inset = .{
                        .left = .{ .points = 0 },
                        .top = .{ .points = 0 },
                        .right = .{ .points = 0 },
                        .bottom = .{ .points = 0 },
                    },
                    .justify_content = .center,
                    .align_items = .center,
                },
                .rect = .{ .x = 0, .y = 0, .width = 300, .height = 200 },
            },
            .{
                .parent = 1,
                .style = .{
                    .width = .{ .percent = 50 },
                    .max_width = .{ .points = 120 },
                    .padding = .{ .left = 10, .top = 10, .right = 10, .bottom = 10 },
                    .gap = 5,
                },
                .rect = .{ .x = 90, .y = 73.5, .width = 120, .height = 53 },
            },
            .{
                .parent = 2,
                .style = .{ .content = .{ .width = 60, .height = 12 } },
                .rect = .{ .x = 10, .y = 10, .width = 100, .height = 12 },
            },
            .{
                .parent = 2,
                .style = .{ .direction = .row, .justify_content = .end, .gap = 5 },
                .rect = .{ .x = 10, .y = 27, .width = 100, .height = 16 },
            },
            .{
                .parent = 4,
                .style = .{ .content = .{ .width = 30, .height = 16 } },
                .rect = .{ .x = 25, .y = 0, .width = 30, .height = 16 },
            },
            .{
                .parent = 4,
                .style = .{ .content = .{ .width = 40, .height = 16 } },
                .rect = .{ .x = 60, .y = 0, .width = 40, .height = 16 },
            },
        },
    },
    .{
        .name = "a maximum also limits the automatic minimum",
        .available = .{ .width = 50, .height = 20 },
        .nodes = &.{
            .{
                .parent = none,
                .style = .{ .direction = .row },
                .rect = .{ .x = 0, .y = 0, .width = 50, .height = 20 },
            },
            .{
                .parent = 0,
                .style = .{
                    .max_width = .{ .points = 30 },
                    .content = .{ .width = 40, .height = 10 },
                },
                .rect = .{ .x = 0, .y = 0, .width = 30, .height = 20 },
            },
            .{
                .parent = 0,
                .style = .{ .width = .{ .points = 40 } },
                .rect = .{ .x = 30, .y = 0, .width = 20, .height = 20 },
            },
        },
    },
    .{
        .name = "insets that cross each other leave no room",
        .available = .{ .width = 100, .height = 100 },
        .nodes = &.{
            .{
                .parent = none,
                .style = .{},
                .rect = .{ .x = 0, .y = 0, .width = 100, .height = 100 },
            },
            .{
                .parent = 0,
                .style = .{
                    .position = .absolute,
                    .width = .{ .points = 20 },
                    .height = .{ .points = 20 },
                    .inset = .{
                        .left = .{ .points = 60 },
                        .top = .{ .points = 60 },
                        .right = .{ .points = 60 },
                        .bottom = .{ .points = 60 },
                    },
                    .margin_auto = .all,
                },
                .rect = .{ .x = 60, .y = 50, .width = 20, .height = 20 },
            },
        },
    },
    .{
        .name = "a centered absolute box that does not fit",
        .available = .{ .width = 100, .height = 100 },
        .nodes = &.{
            .{
                .parent = none,
                .style = .{},
                .rect = .{ .x = 0, .y = 0, .width = 100, .height = 100 },
            },
            .{
                .parent = 0,
                .style = .{
                    .position = .absolute,
                    .width = .{ .points = 140 },
                    .height = .{ .points = 140 },
                    .inset = .{
                        .left = .{ .points = 0 },
                        .top = .{ .points = 0 },
                        .right = .{ .points = 0 },
                        .bottom = .{ .points = 0 },
                    },
                    .margin_auto = .all,
                },
                .rect = .{ .x = 0, .y = -20, .width = 140, .height = 140 },
            },
        },
    },
    .{
        .name = "an absolute box without insets and space between",
        .available = .{ .width = 100, .height = 100 },
        .nodes = &.{
            .{
                .parent = none,
                .style = .{ .direction = .row, .justify_content = .space_between },
                .rect = .{ .x = 0, .y = 0, .width = 100, .height = 100 },
            },
            .{
                .parent = 0,
                .style = .{
                    .position = .absolute,
                    .width = .{ .points = 20 },
                    .height = .{ .points = 20 },
                },
                .rect = .{ .x = 0, .y = 0, .width = 20, .height = 20 },
            },
        },
    },
    .{
        .name = "an absolute box without insets and space around",
        .available = .{ .width = 100, .height = 100 },
        .nodes = &.{
            .{
                .parent = none,
                .style = .{ .direction = .row, .justify_content = .space_around },
                .rect = .{ .x = 0, .y = 0, .width = 100, .height = 100 },
            },
            .{
                .parent = 0,
                .style = .{
                    .position = .absolute,
                    .width = .{ .points = 20 },
                    .height = .{ .points = 20 },
                },
                .rect = .{ .x = 40, .y = 0, .width = 20, .height = 20 },
            },
        },
    },
    .{
        .name = "a basis in points is a height that percentages can use",
        .available = .{ .width = 100, .height = 100 },
        .nodes = &.{
            .{
                .parent = none,
                .style = .{ .direction = .row, .align_items = .start },
                .rect = .{ .x = 0, .y = 0, .width = 100, .height = 100 },
            },
            .{
                .parent = 0,
                .style = .{},
                .rect = .{ .x = 0, .y = 0, .width = 30, .height = 40 },
            },
            .{
                .parent = 1,
                .style = .{ .width = .{ .points = 30 }, .basis = .{ .points = 40 } },
                .rect = .{ .x = 0, .y = 0, .width = 30, .height = 40 },
            },
            .{
                .parent = 2,
                .style = .{ .width = .{ .points = 10 }, .height = .{ .percent = 50 } },
                .rect = .{ .x = 0, .y = 0, .width = 10, .height = 20 },
            },
        },
    },
    .{
        .name = "what is not stretched in a column leaves room for its margins",
        .available = .{ .width = 40, .height = 60 },
        .nodes = &.{
            .{
                .parent = none,
                .style = .{ .direction = .column, .align_items = .start },
                .rect = .{ .x = 0, .y = 0, .width = 40, .height = 60 },
            },
            .{
                .parent = 0,
                .style = .{
                    .direction = .row,
                    .wrap = true,
                    .margin = .{ .left = 8, .right = 8 },
                },
                .rect = .{ .x = 8, .y = 0, .width = 24, .height = 20 },
            },
            .{
                .parent = 1,
                .style = .{ .shrink = 0, .content = .{ .width = 14, .height = 10 } },
                .rect = .{ .x = 0, .y = 0, .width = 14, .height = 10 },
            },
            .{
                .parent = 1,
                .style = .{ .shrink = 0, .content = .{ .width = 14, .height = 10 } },
                .rect = .{ .x = 0, .y = 10, .width = 14, .height = 10 },
            },
        },
    },
    .{
        .name = "an aspect follows the height that the padding of its row leaves",
        .available = .{ .width = 200, .height = 100 },
        .nodes = &.{
            .{
                .parent = none,
                .style = .{
                    .direction = .row,
                    .height = .{ .points = 100 },
                    .padding = .{ .top = 10, .bottom = 20 },
                },
                .rect = .{ .x = 0, .y = 0, .width = 200, .height = 100 },
            },
            .{
                .parent = 0,
                .style = .{ .direction = .row, .aspect = 1 },
                .rect = .{ .x = 0, .y = 10, .width = 70, .height = 70 },
            },
        },
    },
    .{
        .name = "an aspect does not follow the height of a row that wraps",
        .available = .{ .width = 200, .height = 100 },
        .nodes = &.{
            .{
                .parent = none,
                .style = .{ .direction = .row, .wrap = true, .height = .{ .points = 100 } },
                .rect = .{ .x = 0, .y = 0, .width = 200, .height = 100 },
            },
            .{
                .parent = 0,
                .style = .{ .direction = .row, .align_items = .start, .aspect = 1 },
                .rect = .{ .x = 0, .y = 0, .width = 20, .height = 100 },
            },
            .{
                .parent = 1,
                .style = .{ .shrink = 0, .content = .{ .width = 20, .height = 10 } },
                .rect = .{ .x = 0, .y = 0, .width = 20, .height = 10 },
            },
        },
    },
    .{
        .name = "the letters of the first of two lines inside of the padding of their row",
        .available = .{ .width = 200, .height = 100 },
        .nodes = &.{
            .{
                .parent = none,
                .style = .{ .direction = .row, .align_items = .baseline },
                .rect = .{ .x = 0, .y = 0, .width = 200, .height = 100 },
            },
            .{
                .parent = 0,
                .style = .{
                    .direction = .row,
                    .wrap = true,
                    .width = .{ .points = 20 },
                    .height = .{ .points = 60 },
                    .padding = .{ .top = 5, .bottom = 15 },
                    .align_content = .space_around,
                    .align_items = .baseline,
                },
                .rect = .{ .x = 0, .y = 0, .width = 20, .height = 60 },
            },
            .{
                .parent = 1,
                .style = .{ .shrink = 0, .content = .{ .width = 20, .height = 10 } },
                .rect = .{ .x = 0, .y = 10, .width = 20, .height = 10 },
            },
            .{
                .parent = 1,
                .style = .{ .shrink = 0, .content = .{ .width = 20, .height = 10 } },
                .rect = .{ .x = 0, .y = 30, .width = 20, .height = 10 },
            },
            .{
                .parent = 0,
                .style = .{ .shrink = 0, .content = .{ .width = 10, .height = 10 } },
                .rect = .{ .x = 20, .y = 10, .width = 10, .height = 10 },
            },
        },
    },
};
