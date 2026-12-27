const std = @import("std");
const Allocator = std.mem.Allocator;
const yaml = @import("../../yaml.zig");
const Manifest = @import("model.zig").Manifest;

pub fn load(allocator: Allocator, scratch: Allocator, text: []const u8) Allocator.Error!yaml.Result(Manifest) {
    return yaml.fromSliceLeaky(Manifest, allocator, allocator, scratch, text);
}
