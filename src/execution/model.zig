const ManifestIndex = @import("../manifest.zig").Index;
const IndexSet = @import("../manifest.zig").IndexSet;
const ScanIndex = @import("../scanning.zig").Index;

pub const Kind = enum { directory, file };

pub const Error = union(enum) {
    ensure_directory_io: struct { err: anyerror, affected: IndexSet },
    replace_io: struct { err: anyerror },
};

pub const Event = union(enum) {
    ensure_started: struct { dst: []const u8 },
    ensure_finished: struct { dst: []const u8, err: ?Error },
    replace_started: struct { kind: Kind, index: ManifestIndex, src: []const u8, dst: []const u8 },
    replace_finished: struct { index: ManifestIndex, src: []const u8, dst: []const u8, err: ?Error },
    entry_started: struct { kind: Kind, index: ScanIndex, src: []const u8, dst: []const u8 },
    entry_finished: struct { index: ScanIndex, src: []const u8, dst: []const u8, err: ?Error },
    done,
};
