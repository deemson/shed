const std = @import("std");
const build_info = @import("build_info");
const yaml_c = @import("yaml_c");

pub fn main() void {
    std.debug.print("shed {s}\n", .{build_info.version});
}

test "libyaml is linked" {
    try std.testing.expectEqualStrings("0.2.7", std.mem.span(yaml_c.yaml_get_version_string()));
}

test {
    _ = @import("execution.zig");
    _ = @import("execution/execute.zig");
    _ = @import("manifest.zig");
    _ = @import("manifest/resolve.zig");
    _ = @import("manifest/yaml.zig");
    _ = @import("path.zig");
    _ = @import("scanning.zig");
    _ = @import("scanning/scan.zig");
    _ = @import("traversal.zig");
    _ = @import("traversal/plan.zig");
    _ = @import("traversal/Planner.zig");
    _ = @import("yaml.zig");
    _ = @import("yaml/parse.zig");
}
