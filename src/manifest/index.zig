const std = @import("std");
const index = @import("../index.zig");

pub const Index = struct {
    manifest: index.Index,
    item: index.Index,
};

pub const IndexSet = std.array_hash_map.Custom(Index, void, IndexContext, true);

const IndexContext = struct {
    pub fn hash(_: IndexContext, key: Index) u32 {
        var hasher: std.hash.Wyhash = .init(0);
        std.hash.autoHashStrat(&hasher, key, .Deep);
        return @truncate(hasher.final());
    }

    pub fn eql(_: IndexContext, a: Index, b: Index, _: usize) bool {
        return std.mem.eql(usize, a.manifest, b.manifest) and std.mem.eql(usize, a.item, b.item);
    }
};
