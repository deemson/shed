const std = @import("std");
const Io = std.Io;
const clap = @import("clap");
const build_info = @import("build_info");
const Direction = @import("traversal.zig").Direction;

pub const Command = union(enum) {
    sync: Sync,
    manifest_schema,
};

pub const Sync = struct {
    direction: Direction,
    dry: bool,
    verbose: bool,
    manifests: []const []const u8,
};

const Params = []const clap.Param(clap.Help);

const top_params = clap.parseParamsComptime(
    \\-h, --help     Print help
    \\-V, --version  Print version
    \\<command>
    \\
);
const TopCommand = enum { put, get, manifest };
const top_parsers = .{ .command = clap.parsers.enumeration(TopCommand) };

const sync_params = clap.parseParamsComptime(
    \\-h, --help     Print help
    \\    --dry      Show what would change without touching any files
    \\-v, --verbose  Print every entry in the report, not just the summary
    \\<manifest>...
    \\
);
const sync_parsers = .{ .manifest = clap.parsers.string };

const manifest_params = clap.parseParamsComptime(
    \\-h, --help  Print help
    \\<command>
    \\
);
const ManifestCommand = enum { schema };
const manifest_parsers = .{ .command = clap.parsers.enumeration(ManifestCommand) };

pub fn parse(io: Io, arena: std.mem.Allocator, args: std.process.Args) !?Command {
    var iter = try args.iterateAllocator(arena);
    _ = iter.next();

    var diag: clap.Diagnostic = .{};
    const top = clap.parseEx(clap.Help, &top_params, top_parsers, &iter, .{
        .allocator = arena,
        .diagnostic = &diag,
        .terminating_positional = 0,
    }) catch |err| return usage(io, diag, err);

    if (top.args.help != 0) return help(io, &top_params);
    if (top.args.version != 0) return version(io);
    const command = top.positionals[0] orelse return missing(io, &top_params);

    return switch (command) {
        .put => parseSync(io, arena, &iter, .put),
        .get => parseSync(io, arena, &iter, .get),
        .manifest => parseManifest(io, arena, &iter),
    };
}

fn parseSync(io: Io, arena: std.mem.Allocator, iter: *std.process.Args.Iterator, direction: Direction) !?Command {
    var diag: clap.Diagnostic = .{};
    const result = clap.parseEx(clap.Help, &sync_params, sync_parsers, iter, .{
        .allocator = arena,
        .diagnostic = &diag,
    }) catch |err| return usage(io, diag, err);

    if (result.args.help != 0) return help(io, &sync_params);
    if (result.positionals[0].len == 0) return missing(io, &sync_params);

    return .{ .sync = .{
        .direction = direction,
        .dry = result.args.dry != 0,
        .verbose = result.args.verbose != 0,
        .manifests = result.positionals[0],
    } };
}

fn parseManifest(io: Io, arena: std.mem.Allocator, iter: *std.process.Args.Iterator) !?Command {
    var diag: clap.Diagnostic = .{};
    const result = clap.parseEx(clap.Help, &manifest_params, manifest_parsers, iter, .{
        .allocator = arena,
        .diagnostic = &diag,
    }) catch |err| return usage(io, diag, err);

    if (result.args.help != 0) return help(io, &manifest_params);
    const command = result.positionals[0] orelse return missing(io, &manifest_params);

    return switch (command) {
        .schema => .manifest_schema,
    };
}

fn help(io: Io, comptime params: Params) !?Command {
    try clap.helpToFile(io, .stdout(), clap.Help, params, .{});
    return null;
}

fn version(io: Io) !?Command {
    var buffer: [64]u8 = undefined;
    var writer = Io.File.stdout().writer(io, &buffer);
    try writer.interface.print("shed {s}\n", .{build_info.version});
    try writer.interface.flush();
    return null;
}

fn usage(io: Io, diag: clap.Diagnostic, err: anyerror) !?Command {
    try diag.reportToFile(io, .stderr(), err);
    return error.Usage;
}

fn missing(io: Io, comptime params: Params) !?Command {
    try clap.usageToFile(io, .stderr(), clap.Help, params);
    return error.Usage;
}
