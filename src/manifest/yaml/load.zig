const std = @import("std");
const Allocator = std.mem.Allocator;
const yaml = @import("../../yaml.zig");
const Manifest = @import("model.zig").Manifest;

pub fn load(
    allocator: Allocator,
    text: []const u8,
    diagnostics: *std.ArrayList(yaml.Diagnostic),
) !Manifest {
    return yaml.fromSliceLeaky(Manifest, allocator, text, diagnostics);
}
