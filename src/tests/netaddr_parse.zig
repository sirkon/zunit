const std = @import("std");
const netaddr = @import("../unit/netaddr.zig");

fn expectAccepted(text: []const u8, tag: []const u8, port: u16) !void {
    const result = try netaddr.parse(text);
    try std.testing.expectEqualStrings(tag, @tagName(result.host));
    try std.testing.expectEqual(port, result.port);
}

test "netaddr: accepted literal verdicts" {
    const cases = [_]struct { text: []const u8, tag: []const u8, port: u16 }{
        .{ .text = "127.0.0.1:80", .tag = "ip4", .port = 80 },
        .{ .text = "0.0.0.0:0", .tag = "ip4", .port = 0 },
        .{ .text = ":80", .tag = "ip4", .port = 80 },
        .{ .text = "0.0.0.0:65535", .tag = "ip4", .port = 65535 },
        .{ .text = "255.255.255.255:65535", .tag = "ip4", .port = 65535 },
        .{ .text = "[::1]:443", .tag = "ip6", .port = 443 },
        .{ .text = "[::]:0", .tag = "ip6", .port = 0 },
        .{ .text = "[2001:db8::1]:65535", .tag = "ip6", .port = 65535 },
        .{ .text = "[::ffff:192.0.2.1]:80", .tag = "ip6", .port = 80 },
        .{ .text = "[::FFFF:192.0.2.1]:80", .tag = "ip6", .port = 80 },
        .{ .text = "[::1.2.3.4]:80", .tag = "ip6", .port = 80 },
        .{ .text = "[64:ff9b::192.0.2.33]:443", .tag = "ip6", .port = 443 },
        .{ .text = "localhost:8080", .tag = "unresolved", .port = 8080 },
        .{ .text = "example.com:443", .tag = "unresolved", .port = 443 },
        .{ .text = "example.com:0080", .tag = "unresolved", .port = 80 },
        .{ .text = "123:80", .tag = "unresolved", .port = 80 },
        .{ .text = "_svc.example:53", .tag = "unresolved", .port = 53 },
        .{ .text = "ho%st:80", .tag = "unresolved", .port = 80 },
        .{ .text = "a..b:80", .tag = "unresolved", .port = 80 },
        .{ .text = "héllo:80", .tag = "unresolved", .port = 80 },
    };
    for (cases) |case| try expectAccepted(case.text, case.tag, case.port);
}

test "netaddr: grammar failures" {
    const cases = [_][]const u8{
        "",
        "127.0.0.1",
        "127.0.0.1:",
        "[::1]:",
        "127.0.0.1:8a",
        "01.2.3.4:80",
        "1.2.3:80",
        "1.2.3.4.5:80",
        "1.2.3.4.:80",
        ".:80",
        "..:80",
        ":",
        "::1:80",
        "[::1]",
        "[::1]80",
        "[]:80",
        "[[::1]]:80",
        "[fe80::1%eth0]:80",
        "[1.2.3.4]:80",
        "[::1]:80:90",
        "host name:80",
        "host/name:80",
        "ho[st]:80",
        "ho]st:80",
        "127.0.0.1:80 ",
        " 127.0.0.1:80",
        "+80",
        "host:+80",
        "1.2.3:8a",
        "[::1]::80",
    };
    for (cases) |text| try std.testing.expectError(error.InvalidWire, netaddr.parse(text));
}

test "netaddr: value failures" {
    const octet = [_][]const u8{
        "256.1.1.1:80",
        "1.2.3.256:80",
        "99999999999999999999.1.1.1:80",
        "256.1.1.1:8a",
    };
    for (octet) |text| try std.testing.expectError(error.OctetOutOfRange, netaddr.parse(text));

    const port = [_][]const u8{
        "127.0.0.1:65536",
        "localhost:99999",
        "127.0.0.1:99999999999999999999",
        "1.2.3.4:65536",
    };
    for (port) |text| try std.testing.expectError(error.PortOutOfRange, netaddr.parse(text));
}

test "netaddr: structure is checked before host and host before port" {
    try std.testing.expectError(error.InvalidWire, netaddr.parse("1.2.3:8a"));
    try std.testing.expectError(error.InvalidWire, netaddr.parse("127.0.0.1:8a"));
    try std.testing.expectError(error.OctetOutOfRange, netaddr.parse("256.1.1.1:8a"));
    try std.testing.expectError(error.PortOutOfRange, netaddr.parse("1.2.3.4:65536"));
}

test "netaddr: ipv4 boundaries and shapes" {
    try expectAccepted("0.0.0.0:1", "ip4", 1);
    try expectAccepted("255.255.255.255:1", "ip4", 1);
    try expectAccepted("0:1", "unresolved", 1);
    try std.testing.expectError(error.OctetOutOfRange, netaddr.parse("256.0.0.0:1"));
    try std.testing.expectError(error.InvalidWire, netaddr.parse("00.0.0.0:1"));
    try std.testing.expectError(error.InvalidWire, netaddr.parse("010.0.0.0:1"));
    try std.testing.expectError(error.InvalidWire, netaddr.parse("1.2.3:1"));
    try std.testing.expectError(error.InvalidWire, netaddr.parse("1.2.3.4.5:1"));
    try std.testing.expectError(error.InvalidWire, netaddr.parse("1.2.3.4.:1"));
    try std.testing.expectError(error.InvalidWire, netaddr.parse(".1.2.3.4:1"));
}

test "netaddr: port boundaries and leading zeros" {
    try expectAccepted("127.0.0.1:0", "ip4", 0);
    try expectAccepted("127.0.0.1:65535", "ip4", 65535);
    try expectAccepted("127.0.0.1:0080", "ip4", 80);
    try std.testing.expectError(error.PortOutOfRange, netaddr.parse("127.0.0.1:65536"));
    try std.testing.expectError(error.InvalidWire, netaddr.parse("127.0.0.1:"));
    try std.testing.expectError(error.InvalidWire, netaddr.parse("127.0.0.1:8a"));
    try std.testing.expectError(error.InvalidWire, netaddr.parse("127.0.0.1:-1"));
    try std.testing.expectError(error.InvalidWire, netaddr.parse("127.0.0.1:+1"));

    var buf: [1024]u8 = undefined;
    const prefix = "123:";
    @memcpy(buf[0..prefix.len], prefix);
    @memset(buf[prefix.len .. buf.len - 2], '0');
    @memcpy(buf[buf.len - 2 ..], "80");
    const result = try netaddr.parse(&buf);
    try std.testing.expectEqual(@as(u16, 80), result.port);
    switch (result.host) {
        .unresolved => |host| try std.testing.expectEqualStrings("123", host),
        else => return error.TestUnexpectedResult,
    }
}

test "netaddr: unresolved host bytes are preserved" {
    const cases = [_][]const u8{
        "localhost",
        "Example.COM",
        "123",
        "_svc.example",
        "ho%st",
        "a@b",
        "a?b",
        "ho#st",
        "a..b",
        ".a",
        "a.",
        "héllo",
    };
    for (cases) |host| {
        const text = try std.fmt.allocPrint(std.testing.allocator, "{s}:80", .{host});
        defer std.testing.allocator.free(text);
        const result = try netaddr.parse(text);
        switch (result.host) {
            .unresolved => |parsed| try std.testing.expectEqualStrings(host, parsed),
            else => return error.TestUnexpectedResult,
        }
    }
}

test "netaddr: canonical encoding" {
    const cases = [_]struct { text: []const u8, encoded: []const u8 }{
        .{ .text = "127.0.0.1:80", .encoded = "127.0.0.1:80" },
        .{ .text = ":0", .encoded = "0.0.0.0:0" },
        .{ .text = ":80", .encoded = "0.0.0.0:80" },
        .{ .text = "[::1]:443", .encoded = "[::1]:443" },
        .{ .text = "[::]:0", .encoded = "[::]:0" },
        .{ .text = "[::ffff:192.0.2.1]:80", .encoded = "[::ffff:192.0.2.1]:80" },
        .{ .text = "[::FFFF:192.0.2.1]:80", .encoded = "[::ffff:192.0.2.1]:80" },
        .{ .text = "[64:ff9b::192.0.2.33]:443", .encoded = "[64:ff9b::192.0.2.33]:443" },
        .{ .text = "[::1.2.3.4]:80", .encoded = "[::102:304]:80" },
        .{ .text = "[1:0:0:2:0:0:3:4]:443", .encoded = "[1::2:0:0:3:4]:443" },
        .{ .text = "[2001:DB8::1]:80", .encoded = "[2001:db8::1]:80" },
        .{ .text = "[2001:db8:0:1:1:1:1:1]:80", .encoded = "[2001:db8:0:1:1:1:1:1]:80" },
        .{ .text = "[0:0:0:0:0:0:0:1]:80", .encoded = "[::1]:80" },
        .{ .text = "Example.COM:80", .encoded = "Example.COM:80" },
        .{ .text = "example.com:0080", .encoded = "example.com:80" },
        .{ .text = "123:80", .encoded = "123:80" },
    };
    for (cases) |case| {
        var addr = try netaddr.Dap.decode(std.testing.allocator, case.text);
        defer addr.deinit(std.testing.allocator);
        const encoded = try addr.encode(std.testing.allocator);
        defer std.testing.allocator.free(encoded);
        try std.testing.expectEqualStrings(case.encoded, encoded);
    }
}

fn expectSameValue(expected: netaddr.Value, actual: netaddr.Value) !void {
    switch (expected) {
        .ip4 => |addr| switch (actual) {
            .ip4 => |got| try std.testing.expect(std.meta.eql(addr, got)),
            else => return error.TestUnexpectedResult,
        },
        .ip6 => |addr| switch (actual) {
            .ip6 => |got| try std.testing.expect(std.meta.eql(addr, got)),
            else => return error.TestUnexpectedResult,
        },
        .unresolved => |addr| switch (actual) {
            .unresolved => |got| {
                try std.testing.expectEqual(addr.port, got.port);
                try std.testing.expectEqualStrings(addr.host, got.host);
            },
            else => return error.TestUnexpectedResult,
        },
    }
}

fn expectDapRoundTrip(original: netaddr.Dap) !void {
    const encoded = try original.encode(std.testing.allocator);
    defer std.testing.allocator.free(encoded);

    var decoded = try netaddr.Dap.decode(std.testing.allocator, encoded);
    defer decoded.deinit(std.testing.allocator);

    try expectSameValue(original.value, decoded.value);
}

test "netaddr: dap round trip for every constructor" {
    try expectDapRoundTrip(netaddr.Dap.fromIp4(.{ 127, 0, 0, 1 }, 80));
    try expectDapRoundTrip(netaddr.Dap.fromIp4(.{ 0, 0, 0, 0 }, 0));
    try expectDapRoundTrip(netaddr.Dap.fromIp6(.{ 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1 }, 443));
    try expectDapRoundTrip(netaddr.Dap.fromIp6(.{ 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0xff, 0xff, 192, 0, 2, 1 }, 80));
    try expectDapRoundTrip(try netaddr.Dap.fromUnresolved("Example.COM", 8080));
    try expectDapRoundTrip(try netaddr.Dap.fromUnresolved("héllo", 0));
    try expectDapRoundTrip(netaddr.Dap.fromValue(.{
        .ip4 = .{ .port = std.mem.nativeToBig(u16, 9), .addr = @bitCast([4]u8{ 1, 2, 3, 4 }) },
    }));
}

test "netaddr: decoded socket fields" {
    var ip4 = try netaddr.Dap.decode(std.testing.allocator, "127.0.0.1:80");
    defer ip4.deinit(std.testing.allocator);
    try std.testing.expectEqual(@as(std.posix.sa_family_t, std.posix.AF.INET), ip4.value.ip4.family);
    try std.testing.expectEqual(std.mem.nativeToBig(u16, 80), ip4.value.ip4.port);
    try std.testing.expectEqualSlices(u8, &.{ 127, 0, 0, 1 }, &@as([4]u8, @bitCast(ip4.value.ip4.addr)));
    const zero: [8]u8 = @splat(0);
    try std.testing.expectEqualSlices(u8, &zero, &ip4.value.ip4.zero);

    var ip6 = try netaddr.Dap.decode(std.testing.allocator, "[::1]:443");
    defer ip6.deinit(std.testing.allocator);
    try std.testing.expectEqual(@as(std.posix.sa_family_t, std.posix.AF.INET6), ip6.value.ip6.family);
    try std.testing.expectEqual(std.mem.nativeToBig(u16, 443), ip6.value.ip6.port);
    try std.testing.expectEqual(@as(u32, 0), ip6.value.ip6.flowinfo);
    try std.testing.expectEqual(@as(u32, 0), ip6.value.ip6.scope_id);
    var expected: [16]u8 = @splat(0);
    expected[15] = 1;
    try std.testing.expectEqualSlices(u8, &expected, &ip6.value.ip6.addr);
}

test "netaddr: fromUnresolved rejects what the decoder rejects" {
    const forbidden = [_][]const u8{ "", "a b", "a\tb", "a\nb", "a\x7fb", "a:b", "a/b", "a[b", "a]b" };
    for (forbidden) |host| {
        try std.testing.expectError(error.InvalidHost, netaddr.Dap.fromUnresolved(host, 80));
        try std.testing.expectError(error.InvalidHost, netaddr.Siggy.fromUnresolved(host, 80));
    }

    const allowed = [_][]const u8{ "a", "a.b", "a..b", ".a", "a.", "%", "_", "@", "?", "#", "héllo", "123" };
    for (allowed) |host| {
        const dap = try netaddr.Dap.fromUnresolved(host, 80);
        try std.testing.expectEqualStrings(host, dap.value.unresolved.host);
        try std.testing.expectEqual(@as(u16, 80), dap.value.unresolved.port);

        const siggy = try netaddr.Siggy.fromUnresolved(host, 80);
        try std.testing.expectEqualStrings(host, siggy.value.unresolved.host);
        try std.testing.expectEqual(@as(u16, 80), siggy.value.unresolved.port);
    }
}

test "netaddr: decode allocates nothing for ip4 and ip6" {
    var failing = std.testing.FailingAllocator.init(std.testing.allocator, .{ .fail_index = 0 });
    const allocator = failing.allocator();

    const ip4 = try netaddr.Dap.decode(allocator, "127.0.0.1:80");
    try std.testing.expectEqual(@as(usize, 0), failing.allocations);
    try std.testing.expectEqual(std.posix.AF.INET, ip4.value.ip4.family);

    const ip6 = try netaddr.Dap.decode(allocator, "[::1]:80");
    try std.testing.expectEqual(@as(usize, 0), failing.allocations);
    try std.testing.expectEqual(std.posix.AF.INET6, ip6.value.ip6.family);

    try std.testing.expectError(error.OutOfMemory, netaddr.Dap.decode(allocator, "example.com:80"));
}

test "netaddr: unresolved decode allocates exactly once" {
    var counting = std.testing.FailingAllocator.init(std.testing.allocator, .{});
    const allocator = counting.allocator();

    var addr = try netaddr.Dap.decode(allocator, "example.com:80");
    try std.testing.expectEqual(@as(usize, 1), counting.allocations);
    addr.deinit(allocator);
    try std.testing.expectEqual(@as(usize, 1), counting.deallocations);

    const built = try netaddr.Dap.fromUnresolved("example.com", 80);
    try std.testing.expectEqual(@as(usize, 1), counting.allocations);
    var copy = built;
    copy.deinit(allocator);
    try std.testing.expectEqual(@as(usize, 1), counting.allocations);
}
