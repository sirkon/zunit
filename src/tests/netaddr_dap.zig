const std = @import("std");
const dap = @import("dap");
const zunit = @import("../root.zig");

const NetAddr = zunit.NetAddr;
const Addr = NetAddr.Dap;

const ip4_default = Addr.fromIp4(.{ 127, 0, 0, 1 }, 8080);
const ip6_default = Addr.fromIp6(.{ 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1 }, 443);
const dns_default = Addr.fromUnresolved("example.com", 53) catch unreachable;

const Def = .{
    .bind = dap.Flag(Addr){
        .default = dap.defaultValue(Addr, ip4_default),
        .help = "Listen address.",
    },
    .peer = dap.Flag(Addr){
        .default = dap.defaultValue(Addr, ip6_default),
        .help = "Peer address.",
    },
    .dns = dap.Flag(Addr){
        .default = dap.defaultValue(Addr, dns_default),
        .help = "Resolver address.",
    },
    .target = dap.Argument(Addr){ .help = "Target address." },
};
const CLI = dap.generate(dap.App{ .name = "zunit-test", .help = "Test app." }, Def);

test "netaddr/dap: flag and argument decode" {
    var diag: dap.Diag = .{};
    defer diag.deinit(std.testing.allocator);

    var cli = try CLI.parse(std.testing.allocator, std.process.Environ.empty, &.{
        "--bind",           "[::1]:8443",
        "--dns",            "localhost:5353",
        "example.net:1234",
    }, &diag);
    defer CLI.deinit(&cli, std.testing.allocator);

    try std.testing.expectEqual(std.posix.AF.INET6, cli.bind.value.ip6.family);
    try std.testing.expectEqual(std.mem.nativeToBig(u16, 8443), cli.bind.value.ip6.port);

    try std.testing.expectEqual(std.posix.AF.INET6, cli.peer.value.ip6.family);
    try std.testing.expectEqual(std.mem.nativeToBig(u16, 443), cli.peer.value.ip6.port);

    try std.testing.expectEqualStrings("localhost", cli.dns.value.unresolved.host);
    try std.testing.expectEqual(@as(u16, 5353), cli.dns.value.unresolved.port);

    try std.testing.expectEqualStrings("example.net", cli.target.value.unresolved.host);
    try std.testing.expectEqual(@as(u16, 1234), cli.target.value.unresolved.port);
}

test "netaddr/dap: direct defaults of every variant" {
    var diag: dap.Diag = .{};
    defer diag.deinit(std.testing.allocator);

    var cli = try CLI.parse(std.testing.allocator, std.process.Environ.empty, &.{"127.0.0.1:1"}, &diag);
    defer CLI.deinit(&cli, std.testing.allocator);

    try std.testing.expectEqual(std.posix.AF.INET, cli.bind.value.ip4.family);
    try std.testing.expectEqual(@as(u16, 8080), std.mem.bigToNative(u16, cli.bind.value.ip4.port));
    try std.testing.expectEqualSlices(u8, &.{ 127, 0, 0, 1 }, &@as([4]u8, @bitCast(cli.bind.value.ip4.addr)));

    try std.testing.expectEqual(std.posix.AF.INET6, cli.peer.value.ip6.family);
    try std.testing.expectEqual(std.mem.nativeToBig(u16, 443), cli.peer.value.ip6.port);

    try std.testing.expectEqualStrings("example.com", cli.dns.value.unresolved.host);
    try std.testing.expectEqual(@as(u16, 53), cli.dns.value.unresolved.port);
}

test "netaddr/dap: canonical defaults in help text" {
    var data = try CLI.helpData(std.testing.allocator);
    defer data.deinit(std.testing.allocator);

    const expected = [_]struct { name: []const u8, text: []const u8 }{
        .{ .name = "bind", .text = "127.0.0.1:8080" },
        .{ .name = "peer", .text = "[::1]:443" },
        .{ .name = "dns", .text = "example.com:53" },
    };

    var seen: usize = 0;
    for (data.flag_groups) |group| {
        for (group.flags) |flag| {
            for (expected) |entry| {
                if (std.mem.eql(u8, flag.name, entry.name)) {
                    try std.testing.expectEqualStrings(entry.text, flag.default orelse "");
                    seen += 1;
                }
            }
        }
    }
    try std.testing.expectEqual(expected.len, seen);
}

test "netaddr/dap: canonical encoding" {
    const cases = [_]struct { text: []const u8, encoded: []const u8 }{
        .{ .text = "127.0.0.1:80", .encoded = "127.0.0.1:80" },
        .{ .text = ":80", .encoded = "0.0.0.0:80" },
        .{ .text = "[::1]:443", .encoded = "[::1]:443" },
        .{ .text = "[::ffff:192.0.2.1]:80", .encoded = "[::ffff:192.0.2.1]:80" },
        .{ .text = "example.com:0080", .encoded = "example.com:80" },
        .{ .text = "Example.COM:80", .encoded = "Example.COM:80" },
    };
    for (cases) |case| {
        var addr = try Addr.decode(std.testing.allocator, case.text);
        defer addr.deinit(std.testing.allocator);
        const encoded = try addr.encode(std.testing.allocator);
        defer std.testing.allocator.free(encoded);
        try std.testing.expectEqualStrings(case.encoded, encoded);

        var reparsed = try Addr.decode(std.testing.allocator, encoded);
        defer reparsed.deinit(std.testing.allocator);
        try std.testing.expectEqual(@tagName(addr.value), @tagName(reparsed.value));
    }
}

test "netaddr/dap: constructors round trip through dap" {
    const built = [_]Addr{
        Addr.fromIp4(.{ 10, 0, 0, 1 }, 22),
        Addr.fromIp6(.{ 0x20, 0x01, 0x0d, 0xb8, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1 }, 22),
        try Addr.fromUnresolved("Example.COM", 22),
    };
    for (built) |original| {
        const encoded = try original.encode(std.testing.allocator);
        defer std.testing.allocator.free(encoded);

        var decoded = try Addr.decode(std.testing.allocator, encoded);
        defer decoded.deinit(std.testing.allocator);

        try std.testing.expectEqual(@tagName(original.value), @tagName(decoded.value));
        switch (original.value) {
            .ip4 => |addr| try std.testing.expect(std.meta.eql(addr, decoded.value.ip4)),
            .ip6 => |addr| try std.testing.expect(std.meta.eql(addr, decoded.value.ip6)),
            .unresolved => |addr| {
                try std.testing.expectEqual(addr.port, decoded.value.unresolved.port);
                try std.testing.expectEqualStrings(addr.host, decoded.value.unresolved.host);
            },
        }
    }
}

test "netaddr/dap: deinit releases only owned hosts" {
    var decoded = try Addr.decode(std.testing.allocator, "example.com:80");
    decoded.deinit(std.testing.allocator);
    decoded.deinit(std.testing.allocator);

    var built = try Addr.fromUnresolved("example.com", 80);
    built.deinit(std.testing.allocator);

    var ip4 = try Addr.decode(std.testing.allocator, "127.0.0.1:80");
    ip4.deinit(std.testing.allocator);

    var ip6 = try Addr.decode(std.testing.allocator, "[::1]:80");
    ip6.deinit(std.testing.allocator);
}

test "netaddr/dap: constructors do not allocate" {
    var counting = std.testing.FailingAllocator.init(std.testing.allocator, .{ .fail_index = 0 });
    const allocator = counting.allocator();

    var ip4 = Addr.fromIp4(.{ 127, 0, 0, 1 }, 80);
    ip4.deinit(allocator);
    var ip6 = Addr.fromIp6(.{ 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1 }, 80);
    ip6.deinit(allocator);
    var dns = try Addr.fromUnresolved("example.com", 80);
    dns.deinit(allocator);

    try std.testing.expectEqual(@as(usize, 0), counting.allocations);
}
