const ManifestIndex = @import("../manifest.zig").Index;
const Index = @import("index.zig").Index;

pub const Node = union(enum) {
    ensure_directory: struct { dst: []const u8, nodes: []const Node },
    replace_file: struct { index: ManifestIndex, src: []const u8, dst: []const u8 },
    replace_directory: struct { index: ManifestIndex, src: []const u8, dst: []const u8, entries: []const Entry },
};

pub const Entry = union(enum) {
    directory: struct { dst: []const u8, entries: []const Entry },
    file: struct { src: []const u8, dst: []const u8 },
    unknown: struct { src: []const u8, dst: []const u8 },

    pub fn containsUnknown(self: Entry) bool {
        return switch (self) {
            .directory => |directory| for (directory.entries) |entry| {
                if (entry.containsUnknown()) break true;
            } else false,
            .file => false,
            .unknown => true,
        };
    }
};

pub const Error = union(enum) {
    metadata_io: struct { path: []const u8, err: anyerror },
    read_dir_io: struct { path: []const u8, err: anyerror },
    unsupported_file_type: struct { path: []const u8 },
};

pub const Event = union(enum) {
    node_scanning_started: struct { index: ManifestIndex },
    node_scanning_finished: struct { index: ManifestIndex, err: ?Error },
    entry_scanning_started: struct { index: Index },
    entry_scanning_finished: struct { index: Index, err: ?Error },
    done,
};
