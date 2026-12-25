const Resolver = @This();

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const Diagnostic = @import("../yaml.zig").Diagnostic;
const yaml = @import("yaml.zig");
const model = @import("model.zig");
const Error = model.Error;
const Event = model.Event;
const Index = model.Index;
const Manifest = model.Manifest;

allocator: Allocator,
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
            try self.send(.done);
            return e;
        },
    };
    try self.send(.done);
    return manifests;
}

fn resolveInputs(self: Resolver, inputs: []const Input) ResolveError![]const Manifest {
    const slots = try self.allocator.alloc(Allocator.Error!Manifest, inputs.len);

    var group: Io.Group = .init;
    for (inputs, slots, 0..) |input, *slot, position| {
        group.async(self.io, resolveInput, .{ self, position, input, slot });
    }
    try group.await(self.io);

    const manifests = try self.allocator.alloc(Manifest, inputs.len);
    for (manifests, slots) |*manifest, slot| manifest.* = try slot;
    return manifests;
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
    const index = try self.allocator.dupe(usize, &.{position});
    try self.send(.{ .resolution_started = .{ .index = index } });
    return self.resolveFile(index, input);
}

fn resolveFile(self: Resolver, index: Index, input: Input) ResolveError!Manifest {
    const text = Io.Dir.cwd().readFileAlloc(
        self.io,
        input.path,
        self.allocator,
        .unlimited,
    ) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.Canceled => return error.Canceled,
        error.FileNotFound => return self.fail(index, input, .not_found),
        else => return self.fail(index, input, .{ .io = err }),
    };

    var diagnostics: std.ArrayList(Diagnostic) = .empty;
    const manifest = yaml.load(self.allocator, text, &diagnostics) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.InvalidYaml => return self.fail(index, input, .{ .yaml = diagnostics.items }),
    };

    try self.send(.{ .resolution_finished = .{ .index = index, .err = null } });
    return .{
        .name = input.name,
        .location = input.path,
        .path = manifest.path,
        .shed = manifest.shed,
        .items = manifest.items,
    };
}

fn fail(self: Resolver, index: Index, input: Input, err: Error) Io.Cancelable!Manifest {
    try self.send(.{ .resolution_finished = .{ .index = index, .err = err } });
    return .{ .name = input.name, .location = input.path };
}

fn send(self: Resolver, event: Event) Io.Cancelable!void {
    self.events.putOne(self.io, event) catch |err| switch (err) {
        error.Canceled => |e| return e,
        error.Closed => {},
    };
}
