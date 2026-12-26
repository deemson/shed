const std = @import("std");
const Allocator = std.mem.Allocator;
const Environ = std.process.Environ;

pub const ExpandError = Allocator.Error || error{UnsetVariable};

pub fn expand(
    allocator: Allocator,
    environ: *const Environ.Map,
    path: []const u8,
    unset: *[]const u8,
) ExpandError![]const u8 {
    var result: std.ArrayList(u8) = .empty;
    errdefer result.deinit(allocator);

    var start: usize = 0;
    while (std.mem.findScalarPos(u8, path, start, '$')) |dollar| {
        try result.appendSlice(allocator, path[start..dollar]);
        const rest = path[dollar + 1 ..];
        if (rest.len > 0 and rest[0] == '{') {
            const close = std.mem.findScalar(u8, rest, '}') orelse {
                try result.appendSlice(allocator, "${");
                start = dollar + 2;
                continue;
            };
            try result.appendSlice(allocator, try lookup(environ, rest[1..close], unset));
            start = dollar + 1 + close + 1;
        } else {
            var end: usize = 0;
            while (end < rest.len and isNameChar(rest[end])) end += 1;
            if (end == 0) {
                try result.append(allocator, '$');
            } else {
                try result.appendSlice(allocator, try lookup(environ, rest[0..end], unset));
            }
            start = dollar + 1 + end;
        }
    }
    try result.appendSlice(allocator, path[start..]);

    if (std.mem.startsWith(u8, path, "~") and (result.items.len == 1 or result.items[1] == '/')) {
        if (environ.get("HOME")) |home| {
            if (home.len != 0) try result.replaceRange(allocator, 0, 1, home);
        }
    }

    return result.toOwnedSlice(allocator);
}

fn lookup(environ: *const Environ.Map, name: []const u8, unset: *[]const u8) error{UnsetVariable}![]const u8 {
    return environ.get(name) orelse {
        unset.* = name;
        return error.UnsetVariable;
    };
}

fn isNameChar(c: u8) bool {
    return std.ascii.isAlphanumeric(c) or c == '_';
}

pub fn order(a: []const u8, b: []const u8) std.math.Order {
    var a_parts: Parts = .init(a);
    var b_parts: Parts = .init(b);
    while (true) {
        const a_part = a_parts.next() orelse return if (b_parts.next() == null) .eq else .lt;
        const b_part = b_parts.next() orelse return .gt;
        switch (std.mem.order(u8, a_part, b_part)) {
            .eq => {},
            else => |result| return result,
        }
    }
}

pub fn startsWith(path: []const u8, prefix: []const u8) bool {
    var path_parts: Parts = .init(path);
    var prefix_parts: Parts = .init(prefix);
    while (prefix_parts.next()) |prefix_part| {
        const path_part = path_parts.next() orelse return false;
        if (!std.mem.eql(u8, path_part, prefix_part)) return false;
    }
    return true;
}

const Parts = struct {
    root: ?[]const u8,
    iterator: std.fs.path.NativeComponentIterator,

    fn init(path: []const u8) Parts {
        const iterator = std.fs.path.componentIterator(path);
        return .{ .root = iterator.root(), .iterator = iterator };
    }

    fn next(self: *Parts) ?[]const u8 {
        if (self.root) |root| {
            self.root = null;
            return root;
        }
        const component = self.iterator.next() orelse return null;
        return component.name;
    }
};

fn testEnviron() !Environ.Map {
    var environ: Environ.Map = .init(std.testing.allocator);
    errdefer environ.deinit();
    try environ.put("HOME", "/home/user");
    try environ.put("VAR", "value");
    return environ;
}

fn expectExpanded(environ: *const Environ.Map, path: []const u8, expected: []const u8) !void {
    var unset: []const u8 = "";
    const actual = try expand(std.testing.allocator, environ, path, &unset);
    defer std.testing.allocator.free(actual);
    try std.testing.expectEqualStrings(expected, actual);
}

fn expectUnset(environ: *const Environ.Map, path: []const u8, expected: []const u8) !void {
    var unset: []const u8 = "";
    try std.testing.expectError(error.UnsetVariable, expand(std.testing.allocator, environ, path, &unset));
    try std.testing.expectEqualStrings(expected, unset);
}

test "preserves paths without expansions" {
    var environ = try testEnviron();
    defer environ.deinit();
    for ([_][]const u8{ "", "relative/path", "../dotfiles/./config", "/absolute/path" }) |path| {
        try expectExpanded(&environ, path, path);
    }
}

test "expands tilde" {
    var environ = try testEnviron();
    defer environ.deinit();
    try expectExpanded(&environ, "~", "/home/user");
    try expectExpanded(&environ, "~/config", "/home/user/config");
}

test "expands tilde and variables together" {
    var environ = try testEnviron();
    defer environ.deinit();
    try expectExpanded(&environ, "~/prefix-${VAR}", "/home/user/prefix-value");
}

test "preserves non-leading tildes" {
    var environ = try testEnviron();
    defer environ.deinit();
    try expectExpanded(&environ, "relative/~/config", "relative/~/config");
}

test "expands unbraced variables" {
    var environ = try testEnviron();
    defer environ.deinit();
    try expectExpanded(&environ, "$VAR", "value");
}

test "expands braced variables with adjacent text" {
    var environ = try testEnviron();
    defer environ.deinit();
    try expectExpanded(&environ, "prefix-${VAR}-suffix", "prefix-value-suffix");
}

test "expands multiple references" {
    var environ = try testEnviron();
    defer environ.deinit();
    try expectExpanded(&environ, "$VAR/${VAR}/config", "value/value/config");
}

test "reports unset variables" {
    var environ = try testEnviron();
    defer environ.deinit();
    try expectUnset(&environ, "${UNSET}/config", "UNSET");
}

test "preserves tilde without home" {
    var environ = try testEnviron();
    defer environ.deinit();
    _ = environ.swapRemove("HOME");
    try expectExpanded(&environ, "~/config", "~/config");
}

test "preserves tilde with empty home" {
    var environ = try testEnviron();
    defer environ.deinit();
    try environ.put("HOME", "");
    try expectExpanded(&environ, "~/config", "~/config");
}

test "preserves tilde with user name" {
    var environ = try testEnviron();
    defer environ.deinit();
    try expectExpanded(&environ, "~user/config", "~user/config");
}

test "preserves tilde from a variable" {
    var environ = try testEnviron();
    defer environ.deinit();
    try environ.put("TILDE", "~");
    try expectExpanded(&environ, "$TILDE/config", "~/config");
}

test "preserves dollars without names" {
    var environ = try testEnviron();
    defer environ.deinit();
    try expectExpanded(&environ, "$", "$");
    try expectExpanded(&environ, "a$/b", "a$/b");
    try expectExpanded(&environ, "$$", "$$");
}

test "preserves unclosed braces" {
    var environ = try testEnviron();
    defer environ.deinit();
    try expectExpanded(&environ, "${VAR", "${VAR");
}

test "ends unbraced names at other characters" {
    var environ = try testEnviron();
    defer environ.deinit();
    try expectExpanded(&environ, "$VAR.txt", "value.txt");
}

test "reports defaults as unset variables" {
    var environ = try testEnviron();
    defer environ.deinit();
    try expectUnset(&environ, "${VAR:-x}", "VAR:-x");
}
