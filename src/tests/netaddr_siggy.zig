const std = @import("std");
const siggy = @import("siggy");
const zunit = @import("../root.zig");

const NetAddr = zunit.NetAddr;
const Addr = NetAddr.Siggy;

const Config = struct { bind: Addr };
const Parser = siggy.parser(Config);

const OptionalConfig = struct { bind: ?Addr = null };
const OptionalParser = siggy.parser(OptionalConfig);

fn silentPrinter(allocator: std.mem.Allocator, diag: *siggy.Diagnostics) anyerror!void {
    _ = allocator;
    _ = diag;
}

test "netaddr/siggy: literal and quoted decode" {
    var value_arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer value_arena.deinit();

    var p: Parser = undefined;
    try p.init(std.testing.allocator, value_arena.allocator(), silentPrinter);

    const literal = try p.parse("bind = 127.0.0.1:80\n");
    try std.testing.expectEqual(std.posix.AF.INET, literal.bind.value.ip4.family);
    try std.testing.expectEqual(std.mem.nativeToBig(u16, 80), literal.bind.value.ip4.port);

    const quoted = try p.parse("bind = \"[::1]:443\"\n");
    try std.testing.expectEqual(std.posix.AF.INET6, quoted.bind.value.ip6.family);
    try std.testing.expectEqual(std.mem.nativeToBig(u16, 443), quoted.bind.value.ip6.port);

    const name = try p.parse("bind = \"ho#st:80\"\n");
    try std.testing.expectEqualStrings("ho#st", name.bind.value.unresolved.host);
    try std.testing.expectEqual(@as(u16, 80), name.bind.value.unresolved.port);

    const shorthand = try p.parse("bind = :0\n");
    try std.testing.expectEqual(std.posix.AF.INET, shorthand.bind.value.ip4.family);
    try std.testing.expectEqual(@as(u16, 0), std.mem.bigToNative(u16, shorthand.bind.value.ip4.port));
}

test "netaddr/siggy: diagnostics are verbatim and offsets are untouched" {
    var value_arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer value_arena.deinit();

    var p: Parser = undefined;
    try p.init(std.testing.allocator, value_arena.allocator(), silentPrinter);

    try std.testing.expectError(error.Custom, p.parse("bind = 127.0.0.1\n"));
    try std.testing.expectEqual(error.Custom, p.diagnostic.?.code);
    try std.testing.expectEqualStrings("invalid network address literal '127.0.0.1'", p.diagnostic.?.message);
    try std.testing.expectEqual(@as(usize, 7), p.diagnostic.?.offset);

    try std.testing.expectError(error.Custom, p.parse("bind = 127.0.0.1:8a\n"));
    try std.testing.expectEqualStrings("invalid network address literal '127.0.0.1:8a'", p.diagnostic.?.message);
    try std.testing.expectEqual(@as(usize, 7), p.diagnostic.?.offset);

    try std.testing.expectError(error.Custom, p.parse("bind = 256.1.1.1:80\n"));
    try std.testing.expectEqual(error.Custom, p.diagnostic.?.code);
    try std.testing.expectEqualStrings("'256.1.1.1:80' is out of range for an IPv4 octet", p.diagnostic.?.message);
    try std.testing.expectEqual(@as(usize, 7), p.diagnostic.?.offset);

    try std.testing.expectError(error.Custom, p.parse("bind = 127.0.0.1:65536\n"));
    try std.testing.expectEqual(error.Custom, p.diagnostic.?.code);
    try std.testing.expectEqualStrings("'127.0.0.1:65536' is out of range for a port", p.diagnostic.?.message);
    try std.testing.expectEqual(@as(usize, 7), p.diagnostic.?.offset);
}

test "netaddr/siggy: block and tagged shapes are refused" {
    var value_arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer value_arena.deinit();

    var p: Parser = undefined;
    try p.init(std.testing.allocator, value_arena.allocator(), silentPrinter);

    try std.testing.expectError(error.UnsupportedShape, p.parse("bind = { 127.0.0.1:80 }\n"));
    try std.testing.expectEqual(error.UnsupportedShape, p.diagnostic.?.code);
    try std.testing.expectEqualStrings("network address expects a literal or quoted value", p.diagnostic.?.message);
    try std.testing.expectEqual(@as(usize, 7), p.diagnostic.?.offset);

    try std.testing.expectError(error.UnsupportedShape, p.parse("bind = addr { }\n"));
    try std.testing.expectEqual(error.UnsupportedShape, p.diagnostic.?.code);
}

test "netaddr/siggy: optionality is resolved before decode" {
    var value_arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer value_arena.deinit();

    var p: OptionalParser = undefined;
    try p.init(std.testing.allocator, value_arena.allocator(), silentPrinter);

    try std.testing.expect((try p.parse("bind = { }\n")).bind == null);
    try std.testing.expect((try p.parse("")).bind == null);

    const present = try p.parse("bind = [::1]:443\n");
    try std.testing.expectEqual(std.posix.AF.INET6, present.bind.?.value.ip6.family);
}

test "netaddr/siggy: stringify round trip" {
    var value_arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer value_arena.deinit();

    var p: Parser = undefined;
    try p.init(std.testing.allocator, value_arena.allocator(), silentPrinter);

    const original = Config{ .bind = Addr.fromIp4(.{ 10, 0, 0, 1 }, 22) };
    const text = p.stringify(original);
    try std.testing.expect(std.mem.indexOf(u8, text, "bind = 10.0.0.1:22") != null);

    const reparsed = try p.parse(text);
    try std.testing.expectEqual(std.posix.AF.INET, reparsed.bind.value.ip4.family);
    try std.testing.expect(std.meta.eql(original.bind.value.ip4, reparsed.bind.value.ip4));

    const named = Config{ .bind = try Addr.fromUnresolved("example.com", 53) };
    const named_text = p.stringify(named);
    try std.testing.expect(std.mem.indexOf(u8, named_text, "bind = example.com:53") != null);
    const named_reparsed = try p.parse(named_text);
    try std.testing.expectEqualStrings("example.com", named_reparsed.bind.value.unresolved.host);
    try std.testing.expectEqual(@as(u16, 53), named_reparsed.bind.value.unresolved.port);
}

test "netaddr/siggy: unresolved host survives the source arena reset" {
    var source_arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    var value_arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer value_arena.deinit();

    const literal = try source_arena.allocator().dupe(u8, "Example.COM:80");
    var value: Addr = undefined;
    var diag: siggy.Diagnostic = .{ .offset = 7 };

    try value.decode(
        source_arena.allocator(),
        value_arena.allocator(),
        siggy.AstNode{ .literal = literal },
        &diag,
    );
    try std.testing.expect(value.value.unresolved.host.ptr != literal.ptr);

    source_arena.deinit();

    try std.testing.expectEqualStrings("Example.COM", value.value.unresolved.host);
    try std.testing.expectEqual(@as(u16, 80), value.value.unresolved.port);
}

test "netaddr/siggy: decode leaves pre-filled offsets untouched" {
    var source_arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer source_arena.deinit();
    var value_arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer value_arena.deinit();

    var value: Addr = undefined;

    const cases = [_]struct { node: siggy.AstNode, code: anyerror, message: []const u8 }{
        .{
            .node = .{ .literal = "127.0.0.1" },
            .code = error.Custom,
            .message = "invalid network address literal '127.0.0.1'",
        },
        .{
            .node = .{ .quoted = "1.2.3:80" },
            .code = error.Custom,
            .message = "invalid network address literal '1.2.3:80'",
        },
        .{
            .node = .{ .literal = "256.1.1.1:80" },
            .code = error.Custom,
            .message = "'256.1.1.1:80' is out of range for an IPv4 octet",
        },
        .{
            .node = .{ .literal = "127.0.0.1:65536" },
            .code = error.Custom,
            .message = "'127.0.0.1:65536' is out of range for a port",
        },
        .{
            .node = .{ .block = undefined },
            .code = error.UnsupportedShape,
            .message = "network address expects a literal or quoted value",
        },
    };
    for (cases) |case| {
        var diag: siggy.Diagnostic = .{ .offset = 42 };
        try std.testing.expectError(case.code, value.decode(
            source_arena.allocator(),
            value_arena.allocator(),
            case.node,
            &diag,
        ));
        try std.testing.expectEqual(@as(usize, 42), diag.offset);
        try std.testing.expectEqualStrings(case.message, diag.message);
        try std.testing.expectEqual(case.code, diag.code);
    }
}

fn expectSameValue(expected: NetAddr.Value, actual: NetAddr.Value) !void {
    switch (expected) {
        .ip4 => |addr| try std.testing.expect(std.meta.eql(addr, actual.ip4)),
        .ip6 => |addr| try std.testing.expect(std.meta.eql(addr, actual.ip6)),
        .unresolved => |addr| {
            try std.testing.expectEqual(addr.port, actual.unresolved.port);
            try std.testing.expectEqualStrings(addr.host, actual.unresolved.host);
        },
    }
}

fn expectSiggyRoundTrip(original: Addr) !void {
    const encoded = try original.encode(std.testing.allocator);
    defer std.testing.allocator.free(encoded);

    var source_arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer source_arena.deinit();
    var value_arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer value_arena.deinit();

    var decoded: Addr = undefined;
    var diag: siggy.Diagnostic = .{};
    try decoded.decode(
        source_arena.allocator(),
        value_arena.allocator(),
        siggy.AstNode{ .literal = encoded },
        &diag,
    );

    try expectSameValue(original.value, decoded.value);
}

test "netaddr/siggy: round trip for every constructor" {
    try expectSiggyRoundTrip(Addr.fromIp4(.{ 127, 0, 0, 1 }, 80));
    try expectSiggyRoundTrip(Addr.fromIp4(.{ 0, 0, 0, 0 }, 0));
    try expectSiggyRoundTrip(Addr.fromIp6(.{ 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1 }, 443));
    try expectSiggyRoundTrip(Addr.fromIp6(.{ 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0xff, 0xff, 192, 0, 2, 1 }, 80));
    try expectSiggyRoundTrip(try Addr.fromUnresolved("Example.COM", 8080));
    try expectSiggyRoundTrip(try Addr.fromUnresolved("héllo", 0));
    try expectSiggyRoundTrip(Addr.fromValue(.{
        .ip4 = .{ .port = std.mem.nativeToBig(u16, 9), .addr = @bitCast([4]u8{ 1, 2, 3, 4 }) },
    }));
}

test "netaddr/siggy: decode allocates nothing for ip4 and ip6" {
    var failing = std.testing.FailingAllocator.init(std.testing.allocator, .{ .fail_index = 0 });
    const allocator = failing.allocator();

    var ip4: Addr = undefined;
    var diag: siggy.Diagnostic = .{};
    try ip4.decode(allocator, allocator, siggy.AstNode{ .literal = "127.0.0.1:80" }, &diag);
    try std.testing.expectEqual(@as(usize, 0), failing.allocations);
    try std.testing.expectEqual(std.posix.AF.INET, ip4.value.ip4.family);

    var ip6: Addr = undefined;
    try ip6.decode(allocator, allocator, siggy.AstNode{ .literal = "[::1]:80" }, &diag);
    try std.testing.expectEqual(@as(usize, 0), failing.allocations);
    try std.testing.expectEqual(std.posix.AF.INET6, ip6.value.ip6.family);

    var name: Addr = undefined;
    try std.testing.expectError(
        error.OutOfMemory,
        name.decode(allocator, allocator, siggy.AstNode{ .literal = "example.com:80" }, &diag),
    );
}

test "netaddr/siggy: unresolved decode allocates exactly once" {
    var counting = std.testing.FailingAllocator.init(std.testing.allocator, .{});
    var value_arena = std.heap.ArenaAllocator.init(counting.allocator());
    defer value_arena.deinit();

    var source_arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer source_arena.deinit();

    var value: Addr = undefined;
    var diag: siggy.Diagnostic = .{};
    try value.decode(
        source_arena.allocator(),
        value_arena.allocator(),
        siggy.AstNode{ .literal = "example.com:80" },
        &diag,
    );
    try std.testing.expectEqual(@as(usize, 1), counting.allocations);
    try std.testing.expectEqualStrings("example.com", value.value.unresolved.host);
}
