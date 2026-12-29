const Executor = @This();

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const ManifestIndex = @import("../manifest.zig").Index;
const IndexSet = @import("../manifest.zig").IndexSet;
const IndexSegment = @import("../base.zig").IndexSegment;
const scanning = @import("../scanning.zig");
const model = @import("model.zig");
const Event = model.Event;

arena: Allocator,
gpa: Allocator,
io: Io,
events: *Io.Queue(Event),
dry: bool,

pub const ExecuteError = Allocator.Error || Io.Cancelable;

pub fn execute(self: Executor, nodes: []const scanning.Node) ExecuteError!void {
    self.executeNodes(nodes) catch |err| switch (err) {
        error.Canceled => |e| return e,
        error.OutOfMemory => |e| {
            try self.putEvent(.done);
            return e;
        },
    };
    try self.putEvent(.done);
}

fn executeNodes(self: Executor, nodes: []const scanning.Node) ExecuteError!void {
    const slots = try self.gpa.alloc(Allocator.Error!void, nodes.len);
    defer self.gpa.free(slots);

    var group: Io.Group = .init;
    for (nodes, slots) |node, *slot| {
        group.async(self.io, executeNodeInto, .{ self, node, slot });
    }
    try group.await(self.io);

    for (slots) |slot| try slot;
}

fn executeNodeInto(self: Executor, node: scanning.Node, slot: *Allocator.Error!void) Io.Cancelable!void {
    if (self.executeNode(node)) {
        slot.* = {};
    } else |err| switch (err) {
        error.Canceled => |e| return e,
        error.OutOfMemory => |e| slot.* = e,
    }
}

fn executeNode(self: Executor, node: scanning.Node) ExecuteError!void {
    switch (node) {
        .ensure_directory => |ensure| try self.ensureDirectory(node, ensure.dst, ensure.nodes),
        .replace_directory => |replace| try self.replaceDirectory(replace.index, replace.src, replace.dst, replace.entries),
        .replace_file => |replace| try self.replaceFile(replace.index, replace.src, replace.dst),
    }
}

fn ensureDirectory(self: Executor, node: scanning.Node, dst: []const u8, nodes: []const scanning.Node) ExecuteError!void {
    try self.putEvent(.{ .ensure_started = .{ .dst = dst } });
    self.checkDestinationDirectory(dst) catch |err| switch (err) {
        error.Canceled => |e| return e,
        else => return self.failEnsure(node, dst, err),
    };
    self.ensureDestinationDirectory(dst) catch |err| switch (err) {
        error.Canceled => |e| return e,
        else => return self.failEnsure(node, dst, err),
    };
    try self.executeNodes(nodes);
    try self.putEvent(.{ .ensure_finished = .{ .dst = dst, .err = null } });
}

fn failEnsure(self: Executor, node: scanning.Node, dst: []const u8, err: anyerror) ExecuteError!void {
    var affected: IndexSet = .empty;
    try self.collectIndexes(&affected, node);
    try self.putEvent(.{ .ensure_finished = .{ .dst = dst, .err = .{ .ensure_directory_io = .{ .err = err, .affected = affected } } } });
}

fn collectIndexes(self: Executor, indexes: *IndexSet, node: scanning.Node) Allocator.Error!void {
    switch (node) {
        .ensure_directory => |ensure| for (ensure.nodes) |child| try self.collectIndexes(indexes, child),
        .replace_file => |replace| try indexes.put(self.arena, replace.index, {}),
        .replace_directory => |replace| try indexes.put(self.arena, replace.index, {}),
    }
}

fn replaceDirectory(self: Executor, index: ManifestIndex, src: []const u8, dst: []const u8, entries: []const scanning.Entry) ExecuteError!void {
    for (entries) |entry| if (entry.containsUnknown()) return;

    try self.putEvent(.{ .replace_started = .{ .kind = .directory, .index = index, .src = src, .dst = dst } });
    self.checkSourceDirectory(src) catch |err| switch (err) {
        error.Canceled => |e| return e,
        else => return self.failReplace(index, src, dst, err),
    };
    self.checkDestinationDirectory(dst) catch |err| switch (err) {
        error.Canceled => |e| return e,
        else => return self.failReplace(index, src, dst, err),
    };
    self.replaceDestinationDirectory(dst) catch |err| switch (err) {
        error.Canceled => |e| return e,
        else => return self.failReplace(index, src, dst, err),
    };
    try self.executeEntries(.{ .manifest = index.manifest, .item = index.item, .entry = &.{} }, src, entries);
    try self.putEvent(.{ .replace_finished = .{ .index = index, .src = src, .dst = dst, .err = null } });
}

fn replaceFile(self: Executor, index: ManifestIndex, src: []const u8, dst: []const u8) ExecuteError!void {
    try self.putEvent(.{ .replace_started = .{ .kind = .file, .index = index, .src = src, .dst = dst } });
    self.checkSourceFile(src) catch |err| switch (err) {
        error.Canceled => |e| return e,
        else => return self.failReplace(index, src, dst, err),
    };
    self.checkDestinationFile(dst) catch |err| switch (err) {
        error.Canceled => |e| return e,
        else => return self.failReplace(index, src, dst, err),
    };
    if (index.item.len == 1) self.ensureDestinationDirectory(std.fs.path.dirname(dst).?) catch |err| switch (err) {
        error.Canceled => |e| return e,
        else => return self.failReplace(index, src, dst, err),
    };
    self.ensureFile(src, dst) catch |err| switch (err) {
        error.Canceled => |e| return e,
        else => return self.failReplace(index, src, dst, err),
    };
    try self.putEvent(.{ .replace_finished = .{ .index = index, .src = src, .dst = dst, .err = null } });
}

fn failReplace(self: Executor, index: ManifestIndex, src: []const u8, dst: []const u8, err: anyerror) Io.Cancelable!void {
    try self.putEvent(.{ .replace_finished = .{ .index = index, .src = src, .dst = dst, .err = .{ .replace_io = .{ .err = err } } } });
}

fn executeEntries(self: Executor, parent_index: scanning.Index, parent_src: []const u8, entries: []const scanning.Entry) ExecuteError!void {
    const slots = try self.gpa.alloc(Allocator.Error!void, entries.len);
    defer self.gpa.free(slots);

    var group: Io.Group = .init;
    for (entries, slots, 0..) |entry, *slot, position| {
        group.async(self.io, executeEntryInto, .{ self, parent_index, position, parent_src, entry, slot });
    }
    try group.await(self.io);

    for (slots) |slot| try slot;
}

fn executeEntryInto(
    self: Executor,
    parent_index: scanning.Index,
    position: usize,
    parent_src: []const u8,
    entry: scanning.Entry,
    slot: *Allocator.Error!void,
) Io.Cancelable!void {
    if (self.startEntry(parent_index, position, parent_src, entry)) {
        slot.* = {};
    } else |err| switch (err) {
        error.Canceled => |e| return e,
        error.OutOfMemory => |e| slot.* = e,
    }
}

fn startEntry(self: Executor, parent_index: scanning.Index, position: usize, parent_src: []const u8, entry: scanning.Entry) ExecuteError!void {
    const index: scanning.Index = .{
        .manifest = parent_index.manifest,
        .item = parent_index.item,
        .entry = try std.mem.concat(self.arena, IndexSegment, &.{ parent_index.entry, &.{position} }),
    };
    switch (entry) {
        .directory => |directory| {
            const src = try std.fs.path.join(self.arena, &.{ parent_src, std.fs.path.basename(directory.dst) });
            try self.directoryEntry(index, src, directory.dst, directory.entries);
        },
        .file => |file| try self.fileEntry(index, file.src, file.dst),
        .unknown => unreachable,
    }
}

fn directoryEntry(self: Executor, index: scanning.Index, src: []const u8, dst: []const u8, entries: []const scanning.Entry) ExecuteError!void {
    try self.putEvent(.{ .entry_started = .{ .kind = .directory, .index = index, .src = src, .dst = dst } });
    self.ensureDestinationDirectory(dst) catch |err| switch (err) {
        error.Canceled => |e| return e,
        else => return self.failEntry(index, src, dst, err),
    };
    try self.executeEntries(index, src, entries);
    try self.putEvent(.{ .entry_finished = .{ .index = index, .src = src, .dst = dst, .err = null } });
}

fn fileEntry(self: Executor, index: scanning.Index, src: []const u8, dst: []const u8) ExecuteError!void {
    try self.putEvent(.{ .entry_started = .{ .kind = .file, .index = index, .src = src, .dst = dst } });
    self.ensureFile(src, dst) catch |err| switch (err) {
        error.Canceled => |e| return e,
        else => return self.failEntry(index, src, dst, err),
    };
    try self.putEvent(.{ .entry_finished = .{ .index = index, .src = src, .dst = dst, .err = null } });
}

fn failEntry(self: Executor, index: scanning.Index, src: []const u8, dst: []const u8, err: anyerror) Io.Cancelable!void {
    try self.putEvent(.{ .entry_finished = .{ .index = index, .src = src, .dst = dst, .err = .{ .replace_io = .{ .err = err } } } });
}

fn checkSourceDirectory(self: Executor, src: []const u8) Io.Dir.StatFileError!void {
    const stat = try Io.Dir.cwd().statFile(self.io, src, .{ .follow_symlinks = false });
    if (stat.kind != .directory) return error.NotDir;
}

fn checkSourceFile(self: Executor, src: []const u8) (Io.Dir.StatFileError || error{NotFile})!void {
    const stat = try Io.Dir.cwd().statFile(self.io, src, .{ .follow_symlinks = false });
    if (stat.kind != .file) return error.NotFile;
}

fn checkDestinationFile(self: Executor, dst: []const u8) (Io.Dir.StatFileError || error{NotFile})!void {
    const stat = Io.Dir.cwd().statFile(self.io, dst, .{ .follow_symlinks = false }) catch |err| switch (err) {
        error.FileNotFound => return,
        else => |e| return e,
    };
    if (stat.kind != .file) return error.NotFile;
}

fn ensureFile(self: Executor, src: []const u8, dst: []const u8) Io.Dir.CopyFileError!void {
    if (!self.dry) try Io.Dir.cwd().copyFile(src, Io.Dir.cwd(), dst, self.io, .{});
}

fn replaceDestinationDirectory(self: Executor, dst: []const u8) (Io.Dir.DeleteTreeError || Io.Dir.CreateDirPathError)!void {
    if (!self.dry) try Io.Dir.cwd().deleteTree(self.io, dst);
    try self.ensureDestinationDirectory(dst);
}

fn checkDestinationDirectory(self: Executor, dst: []const u8) Io.Dir.StatFileError!void {
    const stat = Io.Dir.cwd().statFile(self.io, dst, .{ .follow_symlinks = false }) catch |err| switch (err) {
        error.FileNotFound => return,
        else => |e| return e,
    };
    if (stat.kind != .directory) return error.NotDir;
}

fn ensureDestinationDirectory(self: Executor, dst: []const u8) Io.Dir.CreateDirPathError!void {
    if (!self.dry) try Io.Dir.cwd().createDirPath(self.io, dst);
}

fn putEvent(self: Executor, event: Event) Io.Cancelable!void {
    self.events.putOne(self.io, event) catch |err| switch (err) {
        error.Canceled => |e| return e,
        error.Closed => {},
    };
}
