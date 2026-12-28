const base = @import("../base.zig");

pub const Index = struct {
    manifest: base.Index,
    item: base.Index,
    entry: base.Index,
};
