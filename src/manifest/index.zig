const std = @import("std");
const base = @import("../base.zig");

pub const Index = struct {
    manifest: base.Index,
    item: base.Index,
};

pub const IndexSet = std.array_hash_map.Custom(Index, void, IndexContext, true);

const IndexContext = struct {
    pub fn hash(_: IndexContext, index: Index) u32 {
        var hasher: std.hash.Wyhash = .init(0);
        std.hash.autoHashStrat(&hasher, index, .Deep);
        return @truncate(hasher.final());
    }

    pub fn eql(_: IndexContext, a: Index, b: Index, _: usize) bool {
        return std.mem.eql(base.IndexSegment, a.manifest, b.manifest) and std.mem.eql(base.IndexSegment, a.item, b.item);
    }
};
