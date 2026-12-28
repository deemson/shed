const Resolver = @This();

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const yaml = @import("yaml.zig");
const model = @import("model.zig");
const Error = model.Error;
const Event = model.Event;
const Index = @import("../base.zig").Index;
const IndexSegment = @import("../base.zig").IndexSegment;
const Manifest = model.Manifest;

arena: Allocator,
gpa: Allocator,
io: Io,
events: *Io.Queue(Event),

pub const Input = struct {
    name: []const u8,
    path: []const u8,
};

pub const ResolveError = Allocator.Error || Io.Cancelable;

pub fn resolve(self: Resolver, inputs: []const Input) ResolveError![]const Manifest {
    const manifests = self.resolveInputs(inputs) catch |err| switch (err) {
        error.Canceled => |e| return e,
        error.OutOfMemory => |e| {
            try self.putEvent(.done);
            return e;
        },
    };
    try self.putEvent(.done);
    return manifests;
}

fn resolveInputs(self: Resolver, inputs: []const Input) ResolveError![]const Manifest {
    const slots = try self.gpa.alloc(Allocator.Error!Manifest, inputs.len);
    defer self.gpa.free(slots);

    var group: Io.Group = .init;
    for (inputs, slots, 0..) |input, *slot, position| {
        group.async(self.io, resolveInput, .{ self, position, input, slot });
    }
    try group.await(self.io);

    return self.collect(slots);
}

fn resolveInput(
    self: Resolver,
    position: usize,
    input: Input,
    slot: *Allocator.Error!Manifest,
) Io.Cancelable!void {
    if (self.startInput(position, input)) |manifest| {
        slot.* = manifest;
    } else |err| switch (err) {
        error.Canceled => |e| return e,
        error.OutOfMemory => |e| slot.* = e,
    }
}

fn startInput(self: Resolver, position: usize, input: Input) ResolveError!Manifest {
    const index = try self.arena.dupe(IndexSegment, &.{position});
    try self.putEvent(.{ .resolution_started = .{ .index = index } });
    return self.resolveFile(&.{}, index, input);
}

fn resolveIncludes(
    self: Resolver,
    stack: []const []const u8,
    index: Index,
    location: []const u8,
    names: []const []const u8,
) ResolveError![]const Manifest {
    const slots = try self.gpa.alloc(Allocator.Error!Manifest, names.len);
    defer self.gpa.free(slots);

    var group: Io.Group = .init;
    for (names, slots, 0..) |name, *slot, position| {
        group.async(self.io, resolveInclude, .{ self, stack, index, position, location, name, slot });
    }
    try group.await(self.io);

    return self.collect(slots);
}

fn resolveInclude(
    self: Resolver,
    stack: []const []const u8,
    parent_index: Index,
    position: usize,
    location: []const u8,
    name: []const u8,
    slot: *Allocator.Error!Manifest,
) Io.Cancelable!void {
    if (self.startInclude(stack, parent_index, position, location, name)) |manifest| {
        slot.* = manifest;
    } else |err| switch (err) {
        error.Canceled => |e| return e,
        error.OutOfMemory => |e| slot.* = e,
    }
}

fn startInclude(
    self: Resolver,
    stack: []const []const u8,
    parent_index: Index,
    position: usize,
    location: []const u8,
    name: []const u8,
) ResolveError!Manifest {
    const index = try std.mem.concat(self.arena, IndexSegment, &.{ parent_index, &.{position} });
    try self.putEvent(.{ .resolution_started = .{ .index = index } });

    const directory = std.fs.path.dirname(location) orelse "";
    const yaml_path = try self.candidatePath(directory, name, "yaml");
    const path = self.realPath(yaml_path) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.Canceled => return error.Canceled,
        error.FileNotFound => yml: {
            const yml_path = try self.candidatePath(directory, name, "yml");
            break :yml self.realPath(yml_path) catch |yml_err| switch (yml_err) {
                error.OutOfMemory => return error.OutOfMemory,
                error.Canceled => return error.Canceled,
                error.FileNotFound => return self.fail(index, .{ .name = name, .path = yml_path }, .not_found),
                else => return self.fail(index, .{ .name = name, .path = yml_path }, .{ .io = yml_err }),
            };
        },
        else => return self.fail(index, .{ .name = name, .path = yaml_path }, .{ .io = err }),
    };

    return self.resolveFile(stack, index, .{ .name = name, .path = path });
}

fn candidatePath(self: Resolver, directory: []const u8, name: []const u8, extension: []const u8) Allocator.Error![]const u8 {
    const file = try std.fmt.allocPrint(self.arena, "{s}.{s}", .{ name, extension });
    if (std.fs.path.isAbsolute(file)) return file;
    return std.fs.path.join(self.arena, &.{ directory, file });
}

fn realPath(self: Resolver, path: []const u8) Io.Dir.RealPathFileAllocError![]const u8 {
    return Io.Dir.cwd().realPathFileAlloc(self.io, path, self.arena);
}

fn resolveFile(self: Resolver, stack: []const []const u8, index: Index, input: Input) ResolveError!Manifest {
    for (stack, 0..) |path, position| {
        if (std.mem.eql(u8, path, input.path)) {
            return self.fail(index, input, .{ .cycle = .{ .start_index = index[0 .. position + 1] } });
        }
    }

    const text = Io.Dir.cwd().readFileAlloc(
        self.io,
        input.path,
        self.gpa,
        .unlimited,
    ) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.Canceled => return error.Canceled,
        error.FileNotFound => return self.fail(index, input, .not_found),
        else => return self.fail(index, input, .{ .io = err }),
    };
    defer self.gpa.free(text);

    const manifest = switch (try yaml.load(self.arena, self.gpa, text)) {
        .value => |value| value,
        .diagnostics => |diagnostics| return self.fail(index, input, .{ .yaml = diagnostics }),
    };

    const include_stack = try std.mem.concat(self.gpa, []const u8, &.{ stack, &.{input.path} });
    defer self.gpa.free(include_stack);
    const manifests = try self.resolveIncludes(include_stack, index, input.path, manifest.include);

    try self.putEvent(.{ .resolution_finished = .{ .index = index, .err = null } });
    return .{
        .name = input.name,
        .location = input.path,
        .path = manifest.path,
        .shed = manifest.shed,
        .manifests = manifests,
        .items = manifest.items,
    };
}

fn collect(self: Resolver, slots: []const Allocator.Error!Manifest) Allocator.Error![]const Manifest {
    const manifests = try self.arena.alloc(Manifest, slots.len);
    for (manifests, slots) |*manifest, slot| manifest.* = try slot;
    return manifests;
}

fn fail(self: Resolver, index: Index, input: Input, err: Error) Io.Cancelable!Manifest {
    try self.putEvent(.{ .resolution_finished = .{ .index = index, .err = err } });
    return .{ .name = input.name, .location = input.path };
}

fn putEvent(self: Resolver, event: Event) Io.Cancelable!void {
    self.events.putOne(self.io, event) catch |err| switch (err) {
        error.Canceled => |e| return e,
        error.Closed => {},
    };
}
