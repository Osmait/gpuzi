//! Ready-made pieces of an interface, built only with what any app has.

pub const Button = @import("controls.zig").Button;
pub const CheckBox = @import("controls.zig").CheckBox;
pub const ControlAction = @import("controls.zig").ControlAction;
pub const Editor = @import("editor.zig").Editor;
pub const Line = @import("line.zig").Line;
pub const ContextMenu = @import("menus.zig").ContextMenu;
pub const Menu = @import("menus.zig").Menu;
pub const MenuAction = @import("menus.zig").MenuAction;
pub const MenuButton = @import("menus.zig").MenuButton;
pub const MenuContent = @import("menus.zig").MenuContent;
pub const MenuEntry = @import("menus.zig").MenuEntry;
pub const Tooltip = @import("menus.zig").Tooltip;
pub const TooltipText = @import("menus.zig").TooltipText;
pub const menu_shortcuts = @import("menus.zig").shortcuts;
pub const ProgressBar = @import("controls.zig").ProgressBar;
pub const RadioGroup = @import("controls.zig").RadioGroup;
pub const Select = @import("controls.zig").Select;
pub const SelectList = @import("controls.zig").SelectList;
pub const Slider = @import("controls.zig").Slider;
pub const Switch = @import("controls.zig").Switch;
pub const AreaAction = @import("text_field.zig").AreaAction;
pub const TextAction = @import("text_field.zig").TextAction;
pub const TextArea = @import("text_field.zig").TextArea;
pub const TextField = @import("text_field.zig").TextField;
pub const TextSelection = @import("text_selection.zig").TextSelection;
pub const Theme = @import("controls.zig").Theme;
pub const TitleBar = @import("title_bar.zig").TitleBar;
pub const control_shortcuts = @import("controls.zig").shortcuts;
pub const controls_key = @import("controls.zig").key;
pub const area_shortcuts = @import("text_field.zig").area_shortcuts;
pub const text_shortcuts = @import("text_field.zig").shortcuts;

test {
    _ = @import("controls.zig");
    _ = @import("editor.zig");
    _ = @import("line.zig");
    _ = @import("menus.zig");
    _ = @import("text_field.zig");
    _ = @import("text_selection.zig");
    _ = @import("title_bar.zig");
}
