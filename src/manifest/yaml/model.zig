pub const Manifest = struct {
    path: ?[]const u8 = null,
    shed: ?[]const u8 = null,
    include: []const []const u8 = &.{},
    items: []const ItemKind = &.{},
};

pub const ItemKind = union(enum) { path: []const u8, item: Item };

pub const Item = struct {
    path: []const u8,
    shed: ?[]const u8 = null,
    items: ?[]const ItemKind = null,
};
