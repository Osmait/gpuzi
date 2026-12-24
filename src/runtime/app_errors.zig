//! Why an app does not start, or ends by itself, in words of gpuzi. They are the same on every
//! system, and what the system or the driver called it goes to the log (ADR 0121).

const std = @import("std");
const stdx = @import("stdx");

/// Why `App.init` did not open the window.
pub const InitError = error{
    /// There is no desktop to show a window in, or it lacks what every window needs.
    NoDesktop,
    /// The desktop closed the window before it was shown, or did not answer.
    WindowRefused,
    /// The desktop does not let a program be a part of it, as `linux.layer` asks.
    LayerShellMissing,
    /// The screen that `linux.layer` names is not there.
    OutputMissing,
    /// The desktop ended.
    ConnectionLost,
    OutOfMemory,
};

/// Why `App.run` returned before its window was closed.
pub const RunError = error{
    /// Nothing can draw the window: there is no driver, or it refused something.
    NoGraphics,
    /// The GPU was lost, and opening it again did not help.
    DeviceLost,
    /// The desktop ended.
    ConnectionLost,
    /// The system gives no clock to wake the app up with.
    ClockUnavailable,
    OutOfMemory,
};

pub fn of_init(failure: anyerror) InitError {
    const named: InitError = switch (failure) {
        error.OutOfMemory => error.OutOfMemory,
        error.LayerShellMissing => error.LayerShellMissing,
        error.OutputMissing => error.OutputMissing,
        error.ConnectionLost => error.ConnectionLost,
        error.WindowRefused,
        error.SurfaceClosed,
        error.CompositorDoesNotAnswer,
        => error.WindowRefused,
        // What is left says that something of the desktop is missing.
        else => error.NoDesktop,
    };
    if (failure != named) stdx.log.warn("the window did not open: {t}", .{failure});
    return named;
}

pub fn of_run(failure: anyerror) RunError {
    const named: RunError = switch (failure) {
        error.OutOfMemory, error.OutOfHostMemory => error.OutOfMemory,
        error.ConnectionLost => error.ConnectionLost,
        error.ClockUnavailable => error.ClockUnavailable,
        error.DeviceLost, error.SurfaceLostKHR => error.DeviceLost,
        // What is left comes from the driver.
        else => error.NoGraphics,
    };
    if (failure != named) stdx.log.warn("the app cannot go on: {t}", .{failure});
    return named;
}

test "app errors: what each system says has one name for the app" {
    const starts = [_]struct { anyerror, InitError }{
        .{ error.ConnectFailed, error.NoDesktop },
        .{ error.CompositorMissing, error.NoDesktop },
        .{ error.XdgShellMissing, error.NoDesktop },
        .{ error.DesktopMissing, error.NoDesktop },
        .{ error.RunLoopUnavailable, error.NoDesktop },
        .{ error.SurfaceClosed, error.WindowRefused },
        .{ error.CompositorDoesNotAnswer, error.WindowRefused },
    };
    for (starts) |case| try std.testing.expectEqual(case[1], of_init(case[0]));
    const ends = [_]struct { anyerror, RunError }{
        .{ error.VulkanMissing, error.NoGraphics },
        .{ error.NoSuitableDevice, error.NoGraphics },
        .{ error.OutOfDeviceMemory, error.NoGraphics },
        .{ error.MetalMissing, error.NoGraphics },
        .{ error.ShaderRefused, error.NoGraphics },
        .{ error.SurfaceLostKHR, error.DeviceLost },
        .{ error.OutOfHostMemory, error.OutOfMemory },
    };
    for (ends) |case| try std.testing.expectEqual(case[1], of_run(case[0]));
}

test "app errors: a name that an app knows stays as it is" {
    inline for (@typeInfo(InitError).error_set.error_names.?) |name| {
        try std.testing.expectEqual(@field(anyerror, name), of_init(@field(anyerror, name)));
    }
    inline for (@typeInfo(RunError).error_set.error_names.?) |name| {
        try std.testing.expectEqual(@field(anyerror, name), of_run(@field(anyerror, name)));
    }
}
