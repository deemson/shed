const ManifestIndex = @import("../manifest.zig").Index;
const IndexSet = @import("../manifest.zig").IndexSet;

pub const Direction = enum {
    put,
    get,

    pub fn src(self: Direction, path: []const u8, shed: []const u8) []const u8 {
        return switch (self) {
            .put => path,
            .get => shed,
        };
    }

    pub fn dst(self: Direction, path: []const u8, shed: []const u8) []const u8 {
        return switch (self) {
            .put => shed,
            .get => path,
        };
    }
};

pub const Plan = struct {
    roots: []const Node,
    errors: []const Error,
};

pub const Node = union(enum) {
    directory: Directory,
    leaf: Leaf,
};

pub const Directory = struct {
    dst: []const u8,
    nodes: []const Node,
};

pub const Leaf = struct {
    index: ManifestIndex,
    src: []const u8,
    dst: []const u8,
};

pub const Error = union(enum) {
    expansion: struct { index: ManifestIndex, field: PathField, variable: []const u8 },
    non_root_path_shed_both_absolute: struct { index: ManifestIndex },
    absolute_path_without_shed: struct { index: ManifestIndex },
    overlapping_leaves: struct { indexes: IndexSet },
    destination_outside_root: struct { index: ManifestIndex, root: []const u8, dst: []const u8 },
};

pub const PathField = enum { path, shed };
