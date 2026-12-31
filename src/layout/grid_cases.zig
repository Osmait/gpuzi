//! Grids whose rectangles come from a browser, as those of `browser_cases.zig`, which says how the
//! numbers were obtained. These are of Firefox 162.0.1, and Chromium gives the same ones.
//!
//! While this was written, 4,000 random trees of up to ten boxes, most of them with grids, were
//! laid out in both browsers. The browsers differed from each other in 130 of them, and this engine
//! always agreed with one of the two.
//!
//! The numbers of the last two, from "a row is as high as what is in it with its margins" on, are
//! of WebKit, in macOS 27.2.1.

const std = @import("std");
const Engine = @import("engine.zig").Engine;
const Rect = @import("style.zig").Rect;
const Sample = @import("sample.zig").Sample;
const Size = @import("style.zig").Size;
const Style = @import("style.zig").Style;
const Template = @import("grid.zig").Template;
const none = @import("tree.zig").none;

const Node = struct { parent: u32, style: Style, grid: ?Template = null, rect: Rect };
const Case = struct { name: []const u8, available: Size, nodes: []const Node };

/// Firefox keeps positions in sixtieths of a pixel.
const tolerance = 0.05;
const nodes_max = 8;

test "grid: it agrees with a browser" {
    var failed: u32 = 0;
    for (cases) |case| {
        var sample: Sample(nodes_max) = .{};
        for (case.nodes) |node| {
            const index = sample.add(node.parent, node.style);
            if (node.grid) |template| sample.set_grid(index, template);
        }
        var engine: Engine = try .init(std.testing.allocator, nodes_max);
        defer engine.deinit(std.testing.allocator);
        engine.compute(sample.tree(), 0, case.available);
        for (case.nodes, engine.rects[0..case.nodes.len], 0..) |node, found, index| {
            const is_close = @abs(node.rect.x - found.x) <= tolerance and
                @abs(node.rect.y - found.y) <= tolerance and
                @abs(node.rect.width - found.width) <= tolerance and
                @abs(node.rect.height - found.height) <= tolerance;
            if (is_close) continue;
            failed += 1;
            std.debug.print("{s}, box {d}: expected {any}, found {any}\n", .{
                case.name, index, node.rect, found,
            });
        }
    }
    try std.testing.expectEqual(0, failed);
}

const cases = [_]Case{
    .{
        .name = "columns of a known width",
        .available = .{ .width = 200, .height = 100 },
        .nodes = &.{
            .{
                .parent = none,
                .style = .{},
                .grid = .{ .columns = &.{ .{ .points = 50 }, .{ .points = 80 } } },
                .rect = .{ .x = 0, .y = 0, .width = 200, .height = 100 },
            },
            .{
                .parent = 0,
                .style = .{ .content = .{ .width = 20, .height = 10 } },
                .rect = .{ .x = 0, .y = 0, .width = 50, .height = 50 },
            },
            .{
                .parent = 0,
                .style = .{ .content = .{ .width = 20, .height = 10 } },
                .rect = .{ .x = 50, .y = 0, .width = 80, .height = 50 },
            },
            .{
                .parent = 0,
                .style = .{ .content = .{ .width = 20, .height = 10 } },
                .rect = .{ .x = 0, .y = 50, .width = 50, .height = 50 },
            },
        },
    },
    .{
        .name = "shares divide what the others leave",
        .available = .{ .width = 200, .height = 100 },
        .nodes = &.{
            .{
                .parent = none,
                .style = .{},
                .grid = .{ .columns = &.{ .{ .points = 50 }, .{ .share = 1 }, .{ .share = 2 } } },
                .rect = .{ .x = 0, .y = 0, .width = 200, .height = 100 },
            },
            .{
                .parent = 0,
                .style = .{ .content = .{ .width = 20, .height = 10 } },
                .rect = .{ .x = 0, .y = 0, .width = 50, .height = 100 },
            },
            .{
                .parent = 0,
                .style = .{ .content = .{ .width = 20, .height = 10 } },
                .rect = .{ .x = 50, .y = 0, .width = 50, .height = 100 },
            },
            .{
                .parent = 0,
                .style = .{ .content = .{ .width = 20, .height = 10 } },
                .rect = .{ .x = 100, .y = 0, .width = 100, .height = 100 },
            },
        },
    },
    .{
        .name = "shares that do not add up to one leave space",
        .available = .{ .width = 200, .height = 60 },
        .nodes = &.{
            .{
                .parent = none,
                .style = .{},
                .grid = .{ .columns = &.{ .{ .share = 0.25 }, .{ .share = 0.5 } } },
                .rect = .{ .x = 0, .y = 0, .width = 200, .height = 60 },
            },
            .{
                .parent = 0,
                .style = .{ .content = .{ .width = 20, .height = 10 } },
                .rect = .{ .x = 0, .y = 0, .width = 50, .height = 60 },
            },
            .{
                .parent = 0,
                .style = .{ .content = .{ .width = 20, .height = 10 } },
                .rect = .{ .x = 50, .y = 0, .width = 100, .height = 60 },
            },
        },
    },
    .{
        .name = "a share is not smaller than what is in it",
        .available = .{ .width = 200, .height = 60 },
        .nodes = &.{
            .{
                .parent = none,
                .style = .{},
                .grid = .{ .columns = &.{ .{ .share = 1 }, .{ .share = 1 } } },
                .rect = .{ .x = 0, .y = 0, .width = 200, .height = 60 },
            },
            .{
                .parent = 0,
                .style = .{ .content = .{ .width = 150, .height = 10 } },
                .rect = .{ .x = 0, .y = 0, .width = 150, .height = 60 },
            },
            .{
                .parent = 0,
                .style = .{ .content = .{ .width = 20, .height = 10 } },
                .rect = .{ .x = 150, .y = 0, .width = 50, .height = 60 },
            },
        },
    },
    .{
        .name = "a minimum of zero lets a share be smaller",
        .available = .{ .width = 200, .height = 60 },
        .nodes = &.{
            .{
                .parent = none,
                .style = .{},
                .grid = .{ .columns = &.{ .{ .share = 1 }, .{ .share = 1 } } },
                .rect = .{ .x = 0, .y = 0, .width = 200, .height = 60 },
            },
            .{
                .parent = 0,
                .style = .{
                    .content = .{ .width = 150, .height = 10 },
                    .min_width = .{ .points = 0 },
                },
                .rect = .{ .x = 0, .y = 0, .width = 100, .height = 60 },
            },
            .{
                .parent = 0,
                .style = .{ .content = .{ .width = 20, .height = 10 } },
                .rect = .{ .x = 100, .y = 0, .width = 100, .height = 60 },
            },
        },
    },
    .{
        .name = "a column is as wide as its widest item",
        .available = .{ .width = 200, .height = 100 },
        .nodes = &.{
            .{
                .parent = none,
                .style = .{},
                .grid = .{ .columns = &.{ .auto, .{ .share = 1 } } },
                .rect = .{ .x = 0, .y = 0, .width = 200, .height = 100 },
            },
            .{
                .parent = 0,
                .style = .{ .content = .{ .width = 30, .height = 10 } },
                .rect = .{ .x = 0, .y = 0, .width = 70, .height = 50 },
            },
            .{
                .parent = 0,
                .style = .{ .content = .{ .width = 20, .height = 10 } },
                .rect = .{ .x = 70, .y = 0, .width = 130, .height = 50 },
            },
            .{
                .parent = 0,
                .style = .{ .content = .{ .width = 70, .height = 10 } },
                .rect = .{ .x = 0, .y = 50, .width = 70, .height = 50 },
            },
            .{
                .parent = 0,
                .style = .{ .content = .{ .width = 20, .height = 10 } },
                .rect = .{ .x = 70, .y = 50, .width = 130, .height = 50 },
            },
        },
    },
    .{
        .name = "columns that do not fit keep their content",
        .available = .{ .width = 100, .height = 60 },
        .nodes = &.{
            .{
                .parent = none,
                .style = .{},
                .grid = .{ .columns = &.{ .auto, .auto } },
                .rect = .{ .x = 0, .y = 0, .width = 100, .height = 60 },
            },
            .{
                .parent = 0,
                .style = .{ .content = .{ .width = 80, .height = 10 } },
                .rect = .{ .x = 0, .y = 0, .width = 80, .height = 60 },
            },
            .{
                .parent = 0,
                .style = .{ .content = .{ .width = 60, .height = 10 } },
                .rect = .{ .x = 80, .y = 0, .width = 60, .height = 60 },
            },
        },
    },
    .{
        .name = "space between columns and rows",
        .available = .{ .width = 200, .height = 100 },
        .nodes = &.{
            .{
                .parent = none,
                .style = .{ .gap = 8 },
                .grid = .{ .columns = &.{ .{ .share = 1 }, .{ .share = 1 } } },
                .rect = .{ .x = 0, .y = 0, .width = 200, .height = 100 },
            },
            .{
                .parent = 0,
                .style = .{ .content = .{ .width = 20, .height = 10 } },
                .rect = .{ .x = 0, .y = 0, .width = 96, .height = 46 },
            },
            .{
                .parent = 0,
                .style = .{ .content = .{ .width = 20, .height = 10 } },
                .rect = .{ .x = 104, .y = 0, .width = 96, .height = 46 },
            },
            .{
                .parent = 0,
                .style = .{ .content = .{ .width = 20, .height = 10 } },
                .rect = .{ .x = 0, .y = 54, .width = 96, .height = 46 },
            },
        },
    },
    .{
        .name = "columns in the middle",
        .available = .{ .width = 200, .height = 60 },
        .nodes = &.{
            .{
                .parent = none,
                .style = .{ .justify_content = .center },
                .grid = .{ .columns = &.{ .{ .points = 40 }, .{ .points = 40 } } },
                .rect = .{ .x = 0, .y = 0, .width = 200, .height = 60 },
            },
            .{
                .parent = 0,
                .style = .{ .content = .{ .width = 20, .height = 10 } },
                .rect = .{ .x = 60, .y = 0, .width = 40, .height = 60 },
            },
            .{
                .parent = 0,
                .style = .{ .content = .{ .width = 20, .height = 10 } },
                .rect = .{ .x = 100, .y = 0, .width = 40, .height = 60 },
            },
        },
    },
    .{
        .name = "space between the columns only",
        .available = .{ .width = 200, .height = 60 },
        .nodes = &.{
            .{
                .parent = none,
                .style = .{ .justify_content = .space_between },
                .grid = .{
                    .columns = &.{ .{ .points = 40 }, .{ .points = 40 }, .{ .points = 40 } },
                },
                .rect = .{ .x = 0, .y = 0, .width = 200, .height = 60 },
            },
            .{
                .parent = 0,
                .style = .{ .content = .{ .width = 20, .height = 10 } },
                .rect = .{ .x = 0, .y = 0, .width = 40, .height = 60 },
            },
            .{
                .parent = 0,
                .style = .{ .content = .{ .width = 20, .height = 10 } },
                .rect = .{ .x = 80, .y = 0, .width = 40, .height = 60 },
            },
            .{
                .parent = 0,
                .style = .{ .content = .{ .width = 20, .height = 10 } },
                .rect = .{ .x = 160, .y = 0, .width = 40, .height = 60 },
            },
        },
    },
    .{
        .name = "rows of a known height, and the others",
        .available = .{ .width = 100, .height = 200 },
        .nodes = &.{
            .{
                .parent = none,
                .style = .{},
                .grid = .{
                    .columns = &.{.auto},
                    .rows = &.{.{ .points = 40 }},
                    .other_rows = .{ .points = 25 },
                },
                .rect = .{ .x = 0, .y = 0, .width = 100, .height = 200 },
            },
            .{
                .parent = 0,
                .style = .{ .content = .{ .width = 20, .height = 10 } },
                .rect = .{ .x = 0, .y = 0, .width = 20, .height = 40 },
            },
            .{
                .parent = 0,
                .style = .{ .content = .{ .width = 20, .height = 10 } },
                .rect = .{ .x = 0, .y = 40, .width = 20, .height = 25 },
            },
            .{
                .parent = 0,
                .style = .{ .content = .{ .width = 20, .height = 10 } },
                .rect = .{ .x = 0, .y = 65, .width = 20, .height = 25 },
            },
        },
    },
    .{
        .name = "rows share the height",
        .available = .{ .width = 100, .height = 200 },
        .nodes = &.{
            .{
                .parent = none,
                .style = .{},
                .grid = .{
                    .columns = &.{.auto},
                    .rows = &.{ .{ .share = 1 }, .{ .share = 3 }, .{ .points = 20 } },
                },
                .rect = .{ .x = 0, .y = 0, .width = 100, .height = 200 },
            },
            .{
                .parent = 0,
                .style = .{ .content = .{ .width = 20, .height = 10 } },
                .rect = .{ .x = 0, .y = 0, .width = 20, .height = 45 },
            },
            .{
                .parent = 0,
                .style = .{ .content = .{ .width = 20, .height = 10 } },
                .rect = .{ .x = 0, .y = 45, .width = 20, .height = 135 },
            },
            .{
                .parent = 0,
                .style = .{ .content = .{ .width = 20, .height = 10 } },
                .rect = .{ .x = 0, .y = 180, .width = 20, .height = 20 },
            },
        },
    },
    .{
        .name = "rows stretch to the height",
        .available = .{ .width = 100, .height = 120 },
        .nodes = &.{
            .{
                .parent = none,
                .style = .{},
                .grid = .{ .columns = &.{.{ .share = 1 }} },
                .rect = .{ .x = 0, .y = 0, .width = 100, .height = 120 },
            },
            .{
                .parent = 0,
                .style = .{ .content = .{ .width = 20, .height = 10 } },
                .rect = .{ .x = 0, .y = 0, .width = 100, .height = 50 },
            },
            .{
                .parent = 0,
                .style = .{ .content = .{ .width = 20, .height = 30 } },
                .rect = .{ .x = 0, .y = 50, .width = 100, .height = 70 },
            },
        },
    },
    .{
        .name = "rows at the end",
        .available = .{ .width = 100, .height = 120 },
        .nodes = &.{
            .{
                .parent = none,
                .style = .{ .align_content = .end },
                .grid = .{ .columns = &.{.{ .share = 1 }} },
                .rect = .{ .x = 0, .y = 0, .width = 100, .height = 120 },
            },
            .{
                .parent = 0,
                .style = .{ .content = .{ .width = 20, .height = 10 } },
                .rect = .{ .x = 0, .y = 80, .width = 100, .height = 10 },
            },
            .{
                .parent = 0,
                .style = .{ .content = .{ .width = 20, .height = 30 } },
                .rect = .{ .x = 0, .y = 90, .width = 100, .height = 30 },
            },
        },
    },
    .{
        .name = "items where they say",
        .available = .{ .width = 200, .height = 120 },
        .nodes = &.{
            .{
                .parent = none,
                .style = .{ .align_content = .start },
                .grid = .{
                    .columns = &.{ .{ .points = 50 }, .{ .points = 50 }, .{ .points = 50 } },
                },
                .rect = .{ .x = 0, .y = 0, .width = 200, .height = 120 },
            },
            .{
                .parent = 0,
                .style = .{
                    .content = .{ .width = 20, .height = 10 },
                    .column = .{ .at = 2 },
                    .row = .{ .at = 1 },
                },
                .rect = .{ .x = 100, .y = 10, .width = 50, .height = 10 },
            },
            .{
                .parent = 0,
                .style = .{ .content = .{ .width = 20, .height = 10 }, .column = .{ .at = 0 } },
                .rect = .{ .x = 0, .y = 0, .width = 50, .height = 10 },
            },
            .{
                .parent = 0,
                .style = .{ .content = .{ .width = 20, .height = 10 } },
                .rect = .{ .x = 50, .y = 0, .width = 50, .height = 10 },
            },
            .{
                .parent = 0,
                .style = .{ .content = .{ .width = 20, .height = 10 } },
                .rect = .{ .x = 100, .y = 0, .width = 50, .height = 10 },
            },
        },
    },
    .{
        .name = "items that take several columns",
        .available = .{ .width = 200, .height = 120 },
        .nodes = &.{
            .{
                .parent = none,
                .style = .{ .align_content = .start, .gap = 3 },
                .grid = .{
                    .columns = &.{ .{ .points = 50 }, .{ .points = 50 }, .{ .points = 50 } },
                },
                .rect = .{ .x = 0, .y = 0, .width = 200, .height = 120 },
            },
            .{
                .parent = 0,
                .style = .{ .content = .{ .width = 20, .height = 10 }, .column = .{ .span = 2 } },
                .rect = .{ .x = 0, .y = 0, .width = 103, .height = 10 },
            },
            .{
                .parent = 0,
                .style = .{ .content = .{ .width = 20, .height = 10 }, .column = .{ .span = 2 } },
                .rect = .{ .x = 0, .y = 13, .width = 103, .height = 10 },
            },
            .{
                .parent = 0,
                .style = .{ .content = .{ .width = 20, .height = 10 } },
                .rect = .{ .x = 106, .y = 13, .width = 50, .height = 10 },
            },
        },
    },
    .{
        .name = "an item that takes two rows",
        .available = .{ .width = 200, .height = 120 },
        .nodes = &.{
            .{
                .parent = none,
                .style = .{ .align_content = .start },
                .grid = .{ .columns = &.{ .{ .points = 50 }, .{ .points = 50 } } },
                .rect = .{ .x = 0, .y = 0, .width = 200, .height = 120 },
            },
            .{
                .parent = 0,
                .style = .{ .content = .{ .width = 20, .height = 60 }, .row = .{ .span = 2 } },
                .rect = .{ .x = 0, .y = 0, .width = 50, .height = 60 },
            },
            .{
                .parent = 0,
                .style = .{ .content = .{ .width = 20, .height = 10 } },
                .rect = .{ .x = 50, .y = 0, .width = 50, .height = 30 },
            },
            .{
                .parent = 0,
                .style = .{ .content = .{ .width = 20, .height = 10 } },
                .rect = .{ .x = 50, .y = 30, .width = 50, .height = 30 },
            },
            .{
                .parent = 0,
                .style = .{ .content = .{ .width = 20, .height = 10 } },
                .rect = .{ .x = 0, .y = 60, .width = 50, .height = 10 },
            },
        },
    },
    .{
        .name = "the ones after go around what is taken",
        .available = .{ .width = 200, .height = 120 },
        .nodes = &.{
            .{
                .parent = none,
                .style = .{ .align_content = .start },
                .grid = .{
                    .columns = &.{ .{ .points = 50 }, .{ .points = 50 }, .{ .points = 50 } },
                },
                .rect = .{ .x = 0, .y = 0, .width = 200, .height = 120 },
            },
            .{
                .parent = 0,
                .style = .{
                    .content = .{ .width = 20, .height = 10 },
                    .column = .{ .at = 1 },
                    .row = .{ .at = 0 },
                },
                .rect = .{ .x = 50, .y = 0, .width = 50, .height = 10 },
            },
            .{
                .parent = 0,
                .style = .{ .content = .{ .width = 20, .height = 10 } },
                .rect = .{ .x = 0, .y = 0, .width = 50, .height = 10 },
            },
            .{
                .parent = 0,
                .style = .{ .content = .{ .width = 20, .height = 10 } },
                .rect = .{ .x = 100, .y = 0, .width = 50, .height = 10 },
            },
            .{
                .parent = 0,
                .style = .{ .content = .{ .width = 20, .height = 10 } },
                .rect = .{ .x = 0, .y = 10, .width = 50, .height = 10 },
            },
        },
    },
    .{
        .name = "only a row is said",
        .available = .{ .width = 200, .height = 120 },
        .nodes = &.{
            .{
                .parent = none,
                .style = .{ .align_content = .start },
                .grid = .{
                    .columns = &.{ .{ .points = 50 }, .{ .points = 50 }, .{ .points = 50 } },
                },
                .rect = .{ .x = 0, .y = 0, .width = 200, .height = 120 },
            },
            .{
                .parent = 0,
                .style = .{ .content = .{ .width = 20, .height = 10 } },
                .rect = .{ .x = 100, .y = 0, .width = 50, .height = 10 },
            },
            .{
                .parent = 0,
                .style = .{ .content = .{ .width = 20, .height = 10 }, .row = .{ .at = 0 } },
                .rect = .{ .x = 0, .y = 0, .width = 50, .height = 10 },
            },
            .{
                .parent = 0,
                .style = .{ .content = .{ .width = 20, .height = 10 }, .row = .{ .at = 0 } },
                .rect = .{ .x = 50, .y = 0, .width = 50, .height = 10 },
            },
            .{
                .parent = 0,
                .style = .{ .content = .{ .width = 20, .height = 10 } },
                .rect = .{ .x = 0, .y = 10, .width = 50, .height = 10 },
            },
        },
    },
    .{
        .name = "a column outside of the template",
        .available = .{ .width = 200, .height = 60 },
        .nodes = &.{
            .{
                .parent = none,
                .style = .{},
                .grid = .{ .columns = &.{.{ .points = 50 }} },
                .rect = .{ .x = 0, .y = 0, .width = 200, .height = 60 },
            },
            .{
                .parent = 0,
                .style = .{ .content = .{ .width = 20, .height = 10 } },
                .rect = .{ .x = 0, .y = 0, .width = 50, .height = 60 },
            },
            .{
                .parent = 0,
                .style = .{ .content = .{ .width = 30, .height = 10 }, .column = .{ .at = 2 } },
                .rect = .{ .x = 50, .y = 0, .width = 30, .height = 60 },
            },
        },
    },
    .{
        .name = "a long item divides what it lacks",
        .available = .{ .width = 300, .height = 60 },
        .nodes = &.{
            .{
                .parent = none,
                .style = .{ .align_content = .start },
                .grid = .{ .columns = &.{ .auto, .auto, .auto } },
                .rect = .{ .x = 0, .y = 0, .width = 300, .height = 60 },
            },
            .{
                .parent = 0,
                .style = .{ .content = .{ .width = 120, .height = 10 }, .column = .{ .span = 2 } },
                .rect = .{ .x = 0, .y = 0, .width = 120, .height = 10 },
            },
            .{
                .parent = 0,
                .style = .{ .content = .{ .width = 20, .height = 10 } },
                .rect = .{ .x = 120, .y = 0, .width = 20, .height = 10 },
            },
            .{
                .parent = 0,
                .style = .{ .content = .{ .width = 20, .height = 10 }, .column = .{ .at = 0 } },
                .rect = .{ .x = 0, .y = 10, .width = 45, .height = 10 },
            },
            .{
                .parent = 0,
                .style = .{ .content = .{ .width = 50, .height = 10 } },
                .rect = .{ .x = 45, .y = 10, .width = 75, .height = 10 },
            },
        },
    },
    .{
        .name = "a long item over a share widens only the share",
        .available = .{ .width = 120, .height = 60 },
        .nodes = &.{
            .{
                .parent = none,
                .style = .{ .align_content = .start },
                .grid = .{ .columns = &.{ .auto, .{ .share = 1 } } },
                .rect = .{ .x = 0, .y = 0, .width = 120, .height = 60 },
            },
            .{
                .parent = 0,
                .style = .{
                    .content = .{ .width = 150, .height = 10 },
                    .column = .{ .span = 2 },
                    .min_width = .{ .points = 90 },
                },
                .rect = .{ .x = 0, .y = 0, .width = 120, .height = 10 },
            },
            .{
                .parent = 0,
                .style = .{ .content = .{ .width = 30, .height = 10 } },
                .rect = .{ .x = 0, .y = 10, .width = 30, .height = 10 },
            },
        },
    },
    .{
        .name = "alignment inside the cell",
        .available = .{ .width = 200, .height = 120 },
        .nodes = &.{
            .{
                .parent = none,
                .style = .{ .align_items = .center, .justify_items = .end },
                .grid = .{
                    .columns = &.{ .{ .points = 100 }, .{ .points = 100 } },
                    .rows = &.{ .{ .points = 50 }, .{ .points = 50 } },
                },
                .rect = .{ .x = 0, .y = 0, .width = 200, .height = 120 },
            },
            .{
                .parent = 0,
                .style = .{ .content = .{ .width = 20, .height = 10 }, .align_self = .end },
                .rect = .{ .x = 80, .y = 40, .width = 20, .height = 10 },
            },
            .{
                .parent = 0,
                .style = .{ .content = .{ .width = 20, .height = 10 }, .align_self = .stretch },
                .rect = .{ .x = 180, .y = 0, .width = 20, .height = 50 },
            },
            .{
                .parent = 0,
                .style = .{ .content = .{ .width = 20, .height = 10 } },
                .rect = .{ .x = 80, .y = 70, .width = 20, .height = 10 },
            },
            .{
                .parent = 0,
                .style = .{ .content = .{ .width = 20, .height = 10 } },
                .rect = .{ .x = 180, .y = 70, .width = 20, .height = 10 },
            },
        },
    },
    .{
        .name = "automatic margins inside the cell",
        .available = .{ .width = 200, .height = 60 },
        .nodes = &.{
            .{
                .parent = none,
                .style = .{},
                .grid = .{ .columns = &.{ .{ .points = 100 }, .{ .points = 100 } } },
                .rect = .{ .x = 0, .y = 0, .width = 200, .height = 60 },
            },
            .{
                .parent = 0,
                .style = .{
                    .content = .{ .width = 20, .height = 10 },
                    .margin_auto = .{ .left = true, .top = true, .right = true, .bottom = true },
                },
                .rect = .{ .x = 40, .y = 25, .width = 20, .height = 10 },
            },
            .{
                .parent = 0,
                .style = .{
                    .content = .{ .width = 20, .height = 10 },
                    .margin_auto = .{ .left = true, .top = false, .right = false, .bottom = false },
                },
                .rect = .{ .x = 180, .y = 0, .width = 20, .height = 60 },
            },
        },
    },
    .{
        .name = "margins and padding",
        .available = .{ .width = 200, .height = 100 },
        .nodes = &.{
            .{
                .parent = none,
                .style = .{ .padding = .{ .left = 7, .top = 8, .right = 9, .bottom = 10 } },
                .grid = .{ .columns = &.{ .auto, .{ .share = 1 } } },
                .rect = .{ .x = 0, .y = 0, .width = 200, .height = 100 },
            },
            .{
                .parent = 0,
                .style = .{
                    .content = .{ .width = 20, .height = 10 },
                    .margin = .{ .left = 3, .top = 4, .right = 5, .bottom = 6 },
                },
                .rect = .{ .x = 10, .y = 12, .width = 20, .height = 72 },
            },
            .{
                .parent = 0,
                .style = .{ .content = .{ .width = 20, .height = 10 } },
                .rect = .{ .x = 35, .y = 8, .width = 156, .height = 82 },
            },
        },
    },
    .{
        .name = "percentages are of the cell",
        .available = .{ .width = 200, .height = 100 },
        .nodes = &.{
            .{
                .parent = none,
                .style = .{},
                .grid = .{
                    .columns = &.{ .{ .points = 80 }, .{ .share = 1 } },
                    .rows = &.{.{ .points = 60 }},
                },
                .rect = .{ .x = 0, .y = 0, .width = 200, .height = 100 },
            },
            .{
                .parent = 0,
                .style = .{ .width = .{ .percent = 50 }, .height = .{ .percent = 50 } },
                .rect = .{ .x = 0, .y = 0, .width = 40, .height = 30 },
            },
            .{
                .parent = 0,
                .style = .{ .content = .{ .width = 20, .height = 10 } },
                .rect = .{ .x = 80, .y = 0, .width = 120, .height = 60 },
            },
        },
    },
    .{
        .name = "a grid as wide as its content",
        .available = .{ .width = 300, .height = 100 },
        .nodes = &.{
            .{
                .parent = none,
                .style = .{ .direction = .row, .align_items = .start },
                .rect = .{ .x = 0, .y = 0, .width = 300, .height = 100 },
            },
            .{
                .parent = 0,
                .style = .{ .gap = 4 },
                .grid = .{ .columns = &.{ .{ .share = 1 }, .{ .share = 2 } } },
                .rect = .{ .x = 0, .y = 0, .width = 94, .height = 10 },
            },
            .{
                .parent = 1,
                .style = .{ .content = .{ .width = 30, .height = 10 } },
                .rect = .{ .x = 0, .y = 0, .width = 30, .height = 10 },
            },
            .{
                .parent = 1,
                .style = .{ .content = .{ .width = 40, .height = 10 } },
                .rect = .{ .x = 34, .y = 0, .width = 60, .height = 10 },
            },
            .{
                .parent = 0,
                .style = .{ .content = .{ .width = 20, .height = 10 } },
                .rect = .{ .x = 94, .y = 0, .width = 20, .height = 10 },
            },
        },
    },
    .{
        .name = "a grid as narrow as its content",
        .available = .{ .width = 60, .height = 100 },
        .nodes = &.{
            .{
                .parent = none,
                .style = .{ .align_items = .start },
                .rect = .{ .x = 0, .y = 0, .width = 60, .height = 100 },
            },
            .{
                .parent = 0,
                .style = .{},
                .grid = .{ .columns = &.{ .auto, .{ .share = 1 } } },
                .rect = .{ .x = 0, .y = 0, .width = 85, .height = 10 },
            },
            .{
                .parent = 1,
                .style = .{
                    .content = .{ .width = 50, .height = 10 },
                    .min_width = .{ .points = 15 },
                },
                .rect = .{ .x = 0, .y = 0, .width = 15, .height = 10 },
            },
            .{
                .parent = 1,
                .style = .{ .content = .{ .width = 70, .height = 10 } },
                .rect = .{ .x = 15, .y = 0, .width = 70, .height = 10 },
            },
        },
    },
    .{
        .name = "a grid inside a grid",
        .available = .{ .width = 200, .height = 100 },
        .nodes = &.{
            .{
                .parent = none,
                .style = .{},
                .grid = .{ .columns = &.{ .{ .share = 1 }, .{ .share = 1 } } },
                .rect = .{ .x = 0, .y = 0, .width = 200, .height = 100 },
            },
            .{
                .parent = 0,
                .style = .{ .gap = 2 },
                .grid = .{ .columns = &.{ .auto, .{ .share = 1 } } },
                .rect = .{ .x = 0, .y = 0, .width = 100, .height = 100 },
            },
            .{
                .parent = 0,
                .style = .{ .content = .{ .width = 20, .height = 10 } },
                .rect = .{ .x = 100, .y = 0, .width = 100, .height = 100 },
            },
            .{
                .parent = 1,
                .style = .{ .content = .{ .width = 12, .height = 10 } },
                .rect = .{ .x = 0, .y = 0, .width = 12, .height = 100 },
            },
            .{
                .parent = 1,
                .style = .{ .content = .{ .width = 20, .height = 30 } },
                .rect = .{ .x = 14, .y = 0, .width = 86, .height = 100 },
            },
        },
    },
    .{
        .name = "a grid with nothing in the flow",
        .available = .{ .width = 100, .height = 100 },
        .nodes = &.{
            .{
                .parent = none,
                .style = .{},
                .grid = .{ .columns = &.{.{ .points = 20 }} },
                .rect = .{ .x = 0, .y = 0, .width = 100, .height = 100 },
            },
            .{
                .parent = 0,
                .style = .{ .align_self = .start },
                .grid = .{ .rows = &.{ .{ .points = 10 }, .{ .points = 15 } } },
                .rect = .{ .x = 0, .y = 0, .width = 20, .height = 25 },
            },
            .{
                .parent = 1,
                .style = .{ .position = .absolute, .content = .{ .width = 5, .height = 5 } },
                .rect = .{ .x = 0, .y = 0, .width = 5, .height = 5 },
            },
        },
    },
    .{
        .name = "shares of a height that nobody gave",
        .available = .{ .width = 100, .height = 200 },
        .nodes = &.{
            .{
                .parent = none,
                .style = .{},
                .rect = .{ .x = 0, .y = 0, .width = 100, .height = 200 },
            },
            .{
                .parent = 0,
                .style = .{},
                .grid = .{ .rows = &.{ .{ .share = 1 }, .{ .share = 2 } } },
                .rect = .{ .x = 0, .y = 0, .width = 100, .height = 60 },
            },
            .{
                .parent = 1,
                .style = .{ .content = .{ .width = 10, .height = 20 } },
                .rect = .{ .x = 0, .y = 0, .width = 10, .height = 20 },
            },
            .{
                .parent = 1,
                .style = .{ .content = .{ .width = 10, .height = 12 } },
                .rect = .{ .x = 0, .y = 20, .width = 10, .height = 40 },
            },
        },
    },
    .{
        .name = "rows of a box with a minimum height",
        .available = .{ .width = 100, .height = 200 },
        .nodes = &.{
            .{
                .parent = none,
                .style = .{},
                .rect = .{ .x = 0, .y = 0, .width = 100, .height = 200 },
            },
            .{
                .parent = 0,
                .style = .{ .min_height = .{ .points = 90 } },
                .grid = .{ .rows = &.{ .auto, .{ .share = 1 } } },
                .rect = .{ .x = 0, .y = 0, .width = 100, .height = 90 },
            },
            .{
                .parent = 1,
                .style = .{ .content = .{ .width = 10, .height = 20 } },
                .rect = .{ .x = 0, .y = 0, .width = 10, .height = 20 },
            },
            .{
                .parent = 1,
                .style = .{ .content = .{ .width = 10, .height = 12 } },
                .rect = .{ .x = 0, .y = 20, .width = 10, .height = 70 },
            },
        },
    },
    .{
        .name = "rows that a maximum height cuts",
        .available = .{ .width = 100, .height = 200 },
        .nodes = &.{
            .{
                .parent = none,
                .style = .{},
                .rect = .{ .x = 0, .y = 0, .width = 100, .height = 200 },
            },
            .{
                .parent = 0,
                .style = .{ .max_height = .{ .points = 25 } },
                .grid = .{},
                .rect = .{ .x = 0, .y = 0, .width = 100, .height = 25 },
            },
            .{
                .parent = 1,
                .style = .{
                    .content = .{ .width = 10, .height = 40 },
                    .min_height = .{ .points = 5 },
                },
                .rect = .{ .x = 0, .y = 0, .width = 10, .height = 25 },
            },
        },
    },
    .{
        .name = "an absolute box counts from the padding",
        .available = .{ .width = 100, .height = 100 },
        .nodes = &.{
            .{
                .parent = none,
                .style = .{
                    .padding = .{ .left = 7, .top = 8, .right = 9, .bottom = 10 },
                    .justify_items = .end,
                    .align_items = .center,
                },
                .grid = .{ .columns = &.{.{ .share = 1 }} },
                .rect = .{ .x = 0, .y = 0, .width = 100, .height = 100 },
            },
            .{
                .parent = 0,
                .style = .{ .content = .{ .width = 20, .height = 10 } },
                .rect = .{ .x = 71, .y = 44, .width = 20, .height = 10 },
            },
            .{
                .parent = 0,
                .style = .{ .content = .{ .width = 20, .height = 10 }, .position = .absolute },
                .rect = .{ .x = 80, .y = 45, .width = 20, .height = 10 },
            },
        },
    },
    .{
        .name = "a row is as high as what is in it with its margins",
        .available = .{ .width = 100, .height = 100 },
        .nodes = &.{
            .{
                .parent = none,
                .style = .{
                    .align_content = .start,
                    .justify_items = .start,
                    .align_items = .start,
                },
                .grid = .{ .columns = &.{.{ .points = 50 }} },
                .rect = .{ .x = 0, .y = 0, .width = 100, .height = 100 },
            },
            .{
                .parent = 0,
                .style = .{
                    .content = .{ .width = 20, .height = 10 },
                    .margin = .{ .top = 4, .bottom = 6 },
                },
                .rect = .{ .x = 0, .y = 4, .width = 20, .height = 10 },
            },
            .{
                .parent = 0,
                .style = .{ .content = .{ .width = 20, .height = 10 } },
                .rect = .{ .x = 0, .y = 20, .width = 20, .height = 10 },
            },
        },
    },
    .{
        .name = "an absolute box without insets keeps its margins",
        .available = .{ .width = 100, .height = 100 },
        .nodes = &.{
            .{
                .parent = none,
                .style = .{
                    .padding = .{ .left = 10, .top = 10, .right = 10, .bottom = 10 },
                    .justify_items = .start,
                    .align_items = .start,
                },
                .grid = .{},
                .rect = .{ .x = 0, .y = 0, .width = 100, .height = 100 },
            },
            .{
                .parent = 0,
                .style = .{
                    .shrink = 0,
                    .content = .{ .width = 20, .height = 10 },
                    .position = .absolute,
                    .margin = .{ .left = 3, .top = 4, .right = 20, .bottom = 30 },
                },
                .rect = .{ .x = 3, .y = 4, .width = 20, .height = 10 },
            },
        },
    },
};
