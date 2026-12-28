const std = @import("std");
const Allocator = std.mem.Allocator;
const yaml = @import("../../yaml.zig");
const Manifest = @import("model.zig").Manifest;

pub fn load(arena: Allocator, gpa: Allocator, text: []const u8) Allocator.Error!yaml.Result(Manifest) {
    return yaml.fromSlice(Manifest, arena, gpa, text);
}
