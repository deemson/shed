const Diagnostic = @import("../yaml.zig").Diagnostic;
const yaml = @import("yaml.zig");

pub const Item = yaml.Item;
pub const ItemKind = yaml.ItemKind;

const Index = @import("../index.zig").Index;

pub const Manifest = struct {
    name: []const u8,
    location: []const u8,
    path: ?[]const u8 = null,
    shed: ?[]const u8 = null,
    manifests: []const Manifest = &.{},
    items: []const ItemKind = &.{},
};

pub const Error = union(enum) {
    not_found,
    io: anyerror,
    yaml: []const Diagnostic,
    cycle: struct { start_index: Index },
};

pub const Event = union(enum) {
    resolution_started: struct { index: Index },
    resolution_finished: struct { index: Index, err: ?Error },
    done,
};
