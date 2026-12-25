pub const PathSegment = union(enum) {
    field: []const u8,
    index: usize,
};

line: usize = 0,
column: usize = 0,
path: []const PathSegment = &.{},
message: []const u8 = "",
