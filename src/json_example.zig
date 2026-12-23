const std = @import("std");

const User = struct {
    name: []const u8,
    age: u32,
    email: ?[]const u8 = null, // may be missing in JSON
    tags: []const []const u8,
};

test "parse JSON into struct" {
    const input =
        \\{
        \\  "name": "Ann",
        \\  "age": 30,
        \\  "tags": ["admin", "dev"]
        \\}
    ;

    var scanner = std.json.Scanner.initCompleteInput(std.testing.allocator, input);
    defer scanner.deinit();
    var diag: std.json.Diagnostics = .{};
    scanner.enableDiagnostics(&diag);

    const parsed = std.json.parseFromTokenSource(User, std.testing.allocator, &scanner, .{}) catch |err| {
        std.debug.print("{d}:{d}: {s}\n", .{ diag.getLine(), diag.getColumn(), @errorName(err) });
        return err;
    };
    defer parsed.deinit();
    const user = parsed.value;

    try std.testing.expectEqualStrings("Ann", user.name);
    try std.testing.expectEqual(30, user.age);
    try std.testing.expectEqual(null, user.email);
    try std.testing.expectEqual(2, user.tags.len);
    try std.testing.expectEqualStrings("admin", user.tags[0]);
}

test "report location of JSON error" {
    const input =
        \\{
        \\  "name": "Ann",
        \\  "age": "old",
        \\  "tags": []
        \\}
    ;

    var scanner = std.json.Scanner.initCompleteInput(std.testing.allocator, input);
    defer scanner.deinit();
    // Reads its position from `scanner`, so use it only while `scanner` is alive.
    var diag: std.json.Diagnostics = .{};
    scanner.enableDiagnostics(&diag);

    try std.testing.expectError(
        error.InvalidCharacter,
        std.json.parseFromTokenSource(User, std.testing.allocator, &scanner, .{}),
    );
    // Just after the bad value "old".
    try std.testing.expectEqual(3, diag.getLine());
    try std.testing.expectEqual(15, diag.getColumn());
}
