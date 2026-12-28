//! The keys that write on a Mac, used in a field and in an area. They are given as shortcuts of the
//! app, which go first, so this is the same in every system. The last test looks at which table
//! this one has.

const std = @import("std");
const builtin = @import("builtin");
const core = @import("core");
const elements = @import("elements");
const platform = @import("platform");
const AreaCase = @import("area_test.zig").Case;
const Case = @import("field_test.zig").Case;
const key = @import("field_test.zig").key;
const expect_equal = std.testing.expectEqual;
const expect_text = std.testing.expectEqualStrings;

const all: []const core.Shortcut = elements.mac_keys.text_shortcuts ++
    elements.mac_keys.area_shortcuts;

fn field_with(comptime written: []const u8) !Case {
    var case: Case = try .init(64);
    errdefer case.deinit();
    case.ui.store.shortcuts = all;
    try case.type_text(written);
    return case;
}

test "text keys: on a Mac option goes by words, and command to the edges of the line" {
    var case = try field_with("one two three");
    defer case.deinit();
    try case.run(&.{key("alt+shift+left")});
    try expect_text("three", case.selected());
    try case.run(&.{ key("alt+left"), key("alt+shift+left") });
    try expect_text("one ", case.selected());
    try case.run(&.{ key("super+left"), key("alt+shift+right") });
    try expect_text("one", case.selected());
    try case.run(&.{ key("alt+right"), key("super+shift+right") });
    try expect_text(" three", case.selected());
    try case.run(&.{ key("super+right"), key("super+shift+left") });
    try expect_text("one two three", case.selected());
    // A field has one line, so these go to its edges too.
    try case.run(&.{ key("super+up"), key("super+shift+down") });
    try expect_text("one two three", case.selected());
    // Those of Emacs, which every text of a Mac has.
    try case.run(&.{ key("ctrl+a"), key("ctrl+f"), key("ctrl+shift+e") });
    try expect_text("ne two three", case.selected());
}

test "text keys: on a Mac option deletes a word, and command up to the start of the line" {
    var case = try field_with("one two three four");
    defer case.deinit();
    try case.run(&.{key("alt+backspace")});
    try expect_text("one two three ", case.text());
    try case.run(&.{ key("alt+left"), key("super+backspace") });
    try expect_text("three ", case.text());
    // With nothing before it, nobody hears anything.
    const before = case.ui.store.read(case.page).?.state.changed;
    try case.run(&.{key("super+backspace")});
    try expect_equal(before, case.ui.store.read(case.page).?.state.changed);
    // One undo brings back all that went away at once.
    try case.run(&.{key("super+z")});
    try expect_text("one two three ", case.text());
    try case.run(&.{key("super+shift+z")});
    try case.run(&.{ key("super+left"), key("alt+delete") });
    try expect_text(" ", case.text());
    try case.run(&.{ key("super+z"), key("super+left"), key("alt+right"), key("ctrl+k") });
    try expect_text("three", case.text());
}

test "text keys: on a Mac an area has lines, and command goes to the edges of all of it" {
    var case: AreaCase = try .init();
    defer case.deinit();
    case.ui.store.shortcuts = all;
    try case.type_text("ab cd\nef gh");
    try case.run(&.{key("super+shift+left")});
    try expect_text("ef gh", case.editor().selected());
    try case.run(&.{ key("super+up"), key("super+shift+right") });
    try expect_text("ab cd", case.editor().selected());
    try case.run(&.{key("super+shift+down")});
    try expect_text("ab cd\nef gh", case.editor().selected());
    try case.run(&.{ key("super+down"), key("super+shift+up") });
    try expect_text("ab cd\nef gh", case.editor().selected());
    // Only its line goes away.
    try case.run(&.{ key("super+down"), key("super+backspace") });
    try expect_text("ab cd\n", case.ui.store.read(case.area).?.text());
    try case.run(&.{ key("super+up"), key("ctrl+n"), key("ctrl+p"), key("ctrl+k") });
    try expect_text("\n", case.ui.store.read(case.area).?.text());
    try expect_equal(0, case.ui.store.read(case.page).?.state.submitted);
    try case.run(&.{key("super+enter")});
    try expect_equal(1, case.ui.store.read(case.page).?.state.submitted);
}

test "text keys: on a Mac command goes by the rows that are seen, and control by lines" {
    var case: AreaCase = try .init();
    defer case.deinit();
    case.ui.store.shortcuts = all;
    // Rows of ten letters: "aaaa bbbb ", "cccc dddd ", "eeee".
    try case.type_text("aaaa bbbb cccc dddd eeee");
    try case.run(&.{ key("up"), key("super+shift+left") });
    try expect_text("cccc", case.editor().selected());
    try case.run(&.{ key("super+right"), key("super+shift+left") });
    try expect_text("cccc dddd", case.editor().selected());
    try case.run(&.{ key("ctrl+a"), key("ctrl+shift+e") });
    try expect_text("aaaa bbbb cccc dddd eeee", case.editor().selected());
    try case.run(&.{ key("up"), key("ctrl+e"), key("ctrl+shift+a") });
    try expect_text("aaaa bbbb cccc dddd eeee", case.editor().selected());
    // Only what is before it in its row goes away.
    try case.run(&.{ key("ctrl+e"), key("up"), key("super+backspace") });
    try expect_text("aaaa bbbb  dddd eeee", case.ui.store.read(case.area).?.text());
    try case.run(&.{key("super+z")});
    try expect_text("aaaa bbbb cccc dddd eeee", case.ui.store.read(case.area).?.text());
    // At its start nothing does, and what is selected goes away as it is.
    try case.run(&.{ key("super+up"), key("super+backspace") });
    try expect_text("aaaa bbbb cccc dddd eeee", case.ui.store.read(case.area).?.text());
    try case.run(&.{ key("shift+right"), key("super+backspace") });
    try expect_text("aaa bbbb cccc dddd eeee", case.ui.store.read(case.area).?.text());
    // And up to the end of the line, all of the rows.
    try case.run(&.{ key("super+right"), key("ctrl+k") });
    try expect_text("aaa bbbb", case.ui.store.read(case.area).?.text());
}

test "text keys: each system has its own table, without asking the app" {
    const is_mac = comptime builtin.os.tag.isDarwin();
    var case: Case = try .init(64);
    defer case.deinit();
    try case.type_text("one two");
    try case.run(&.{if (is_mac) key("alt+shift+left") else key("ctrl+shift+left")});
    try expect_text("two", case.selected());
    // The one of the other system goes to the edge of the line, or nowhere.
    try case.run(&.{ key("end"), if (is_mac) key("ctrl+shift+left") else key("alt+shift+left") });
    try expect_text(if (is_mac) "one two" else "", case.selected());
}

test "text keys: a line of the person leaves a key of the fields without anything to do" {
    const usual = elements.text_shortcuts;
    var room: [elements.text_shortcuts.len + 4]core.Shortcut = undefined;
    const undo = key("primary+z");
    const is_mac = comptime builtin.os.tag.isDarwin();
    const word: platform.Input = if (is_mac) key("alt+backspace") else key("ctrl+backspace");
    const taken = "ctrl+backspace -\nalt+backspace -\nprimary+z -\ntab -\n";
    for ([_]bool{ false, true }) |is_taken| {
        var case: Case = try .init(64);
        defer case.deinit();
        const text = if (is_taken) taken else "";
        const read = try core.read_shortcuts(elements.TextAction, text, usual, &room);
        try expect_equal(null, read.wrong);
        case.ui.store.shortcuts = read.list;
        try case.type_text("one two");
        try case.run(&.{word});
        try expect_text(if (is_taken) "one two" else "one ", case.text());
        try case.run(&.{undo});
        try expect_text("one two", case.text());
        try case.run(&.{undo});
        // One word at a time.
        try expect_text(if (is_taken) "one two" else "one ", case.text());
        // The others go on, and so does writing.
        try case.run(&.{key("shift+home")});
        try case.type_text("x");
        try expect_text("x", case.text());
    }
}
