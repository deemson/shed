const std = @import("std");

const manifest_index = @import("../manifest/index.zig");
const Index = manifest_index.Index;
const IndexSet = manifest_index.IndexSet;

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
    nodes: std.ArrayList(Node),
};

pub const Leaf = struct {
    index: Index,
    src: []const u8,
    dst: []const u8,
};

pub const Error = union(enum) {
    expansion: struct { index: Index, field: PathField, variable: []const u8 },
    non_root_path_shed_both_absolute: struct { index: Index },
    absolute_path_without_shed: struct { index: Index },
    overlapping_leaves: struct { indexes: IndexSet },
    destination_outside_root: struct { index: Index, root: []const u8, dst: []const u8 },
};

pub const PathField = enum { path, shed };
