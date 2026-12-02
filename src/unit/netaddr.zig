const std = @import("std");
const core = @import("core.zig");

const Self = @This();

pub const Value = union(enum) {
    ip4: std.posix.sockaddr.in,
    ip6: std.posix.sockaddr.in6,
    unresolved: struct {
        host: []const u8,
        port: u16,
    },
};

const Parsed = union(enum) {
    ip4: [4]u8,
    ip6: [16]u8,
    unresolved: []const u8,
};

const ParseResult = struct {
    host: Parsed,
    port: u16,
};

pub const ParseError = error{ InvalidWire, OctetOutOfRange, PortOutOfRange };

const kind = "network address";

fn isDigit(c: u8) bool {
    return c >= '0' and c <= '9';
}

fn isIpv4Shape(host: []const u8) bool {
    var saw_dot = false;
    for (host) |c| {
        if (c == '.') {
            saw_dot = true;
        } else if (!isDigit(c)) {
            return false;
        }
    }
    return saw_dot;
}

fn isUnresolvedHost(host: []const u8) bool {
    if (host.len == 0) return true;
    for (host) |c| {
        if (c <= 0x20 or c == 0x7f or c == ':' or c == '/' or c == '[' or c == ']') return true;
    }
    return false;
}

fn parseIp4(host: []const u8) ParseError![4]u8 {
    const addr = std.Io.net.Ip4Address.parse(host, 0) catch |err| return switch (err) {
        error.Overflow => error.OctetOutOfRange,
        error.NonCanonical, error.InvalidEnd, error.InvalidCharacter, error.Incomplete => error.InvalidWire,
    };
    return addr.bytes;
}

fn parseIp6(host: []const u8) ParseError![16]u8 {
    const addr = std.Io.net.Ip6Address.parse(host, 0) catch |err| return switch (err) {
        error.ParseFailed, error.UnresolvedScope => error.InvalidWire,
    };
    return addr.bytes;
}

fn scanPort(text: []const u8) ParseError!u16 {
    if (text.len == 0) return error.InvalidWire;

    var port: u16 = 0;
    for (text) |c| {
        if (!isDigit(c)) return error.InvalidWire;
        port = std.math.mul(u16, port, 10) catch return error.PortOutOfRange;
        port = std.math.add(u16, port, c - '0') catch return error.PortOutOfRange;
    }
    return port;
}

pub fn parse(text: []const u8) ParseError!ParseResult {
    if (text.len == 0) return error.InvalidWire;

    if (text[0] == '[') {
        const close = std.mem.indexOfScalar(u8, text, ']') orelse return error.InvalidWire;
        if (close + 1 >= text.len or text[close + 1] != ':') return error.InvalidWire;

        const host = text[1..close];
        if (host.len == 0) return error.InvalidWire;

        const bytes = try parseIp6(host);
        const port = try scanPort(text[close + 2 ..]);
        return .{ .host = .{ .ip6 = bytes }, .port = port };
    }

    const colon = std.mem.lastIndexOfScalar(u8, text, ':') orelse return error.InvalidWire;
    const host = text[0..colon];
    if (std.mem.indexOfScalar(u8, host, ':') != null) return error.InvalidWire;

    const parsed: Parsed = if (host.len == 0)
        .{ .ip4 = .{ 0, 0, 0, 0 } }
    else if (isIpv4Shape(host))
        .{ .ip4 = try parseIp4(host) }
    else blk: {
        if (isUnresolvedHost(host)) return error.InvalidWire;
        break :blk .{ .unresolved = host };
    };

    const port = try scanPort(text[colon + 1 ..]);
    return .{ .host = parsed, .port = port };
}

fn ip4Value(bytes: [4]u8, port: u16) std.posix.sockaddr.in {
    return .{ .port = std.mem.nativeToBig(u16, port), .addr = @bitCast(bytes) };
}

fn ip6Value(bytes: [16]u8, port: u16) std.posix.sockaddr.in6 {
    return .{ .port = std.mem.nativeToBig(u16, port), .flowinfo = 0, .addr = bytes, .scope_id = 0 };
}

const EncodeError = std.Io.Writer.Error || std.mem.Allocator.Error;

fn encodeValue(value: Value, allocator: std.mem.Allocator) EncodeError![]const u8 {
    switch (value) {
        .ip4 => |addr| {
            var allocating: std.Io.Writer.Allocating = .init(allocator);
            defer allocating.deinit();

            const ip4: std.Io.net.Ip4Address = .{
                .bytes = @bitCast(addr.addr),
                .port = std.mem.bigToNative(u16, addr.port),
            };
            try ip4.format(&allocating.writer);
            return allocating.toOwnedSlice();
        },
        .ip6 => |addr| {
            var allocating: std.Io.Writer.Allocating = .init(allocator);
            defer allocating.deinit();

            const ip6: std.Io.net.Ip6Address = .{
                .bytes = addr.addr,
                .port = std.mem.bigToNative(u16, addr.port),
            };
            try ip6.format(&allocating.writer);
            return allocating.toOwnedSlice();
        },
        .unresolved => |addr| return std.fmt.allocPrint(allocator, "{s}:{d}", .{ addr.host, addr.port }),
    }
}

fn outOfRange(
    allocator: std.mem.Allocator,
    diag: anytype,
    text: []const u8,
    noun: []const u8,
) anyerror {
    diag.code = error.Custom;
    diag.message = std.fmt.allocPrint(allocator, "'{s}' is out of range for {s}", .{ text, noun }) catch "";
    return error.Custom;
}

/// A decoded network address. When `owned_host` is non-null the wrapper owns
/// that slice and releases it in `deinit`; copying such a value and deiniting
/// both copies is a double free. Hand-built values never own their host.
pub const Dap = struct {
    value: Value,
    owned_host: ?[]u8 = null,

    pub fn decode(
        allocator: std.mem.Allocator,
        data: []const u8,
    ) (error{ InvalidWire, InvalidValue } || std.mem.Allocator.Error)!Dap {
        const result = parse(data) catch |err| return switch (err) {
            error.InvalidWire => error.InvalidWire,
            error.OctetOutOfRange, error.PortOutOfRange => error.InvalidValue,
        };

        return switch (result.host) {
            .ip4 => |bytes| .{ .value = .{ .ip4 = ip4Value(bytes, result.port) } },
            .ip6 => |bytes| .{ .value = .{ .ip6 = ip6Value(bytes, result.port) } },
            .unresolved => |host| blk: {
                const owned = try allocator.dupe(u8, host);
                break :blk .{
                    .value = .{ .unresolved = .{ .host = owned, .port = result.port } },
                    .owned_host = owned,
                };
            },
        };
    }

    pub fn encode(self: *const Dap, allocator: std.mem.Allocator) std.mem.Allocator.Error![]const u8 {
        return encodeValue(self.value, allocator) catch |err| switch (err) {
            error.WriteFailed => error.OutOfMemory,
            error.OutOfMemory => error.OutOfMemory,
        };
    }

    pub fn deinit(self: *Dap, allocator: std.mem.Allocator) void {
        if (self.owned_host) |host| allocator.free(host);
        self.owned_host = null;
    }

    pub fn fromValue(value: Value) Dap {
        return .{ .value = value };
    }

    pub fn fromIp4(bytes: [4]u8, port: u16) Dap {
        return .{ .value = .{ .ip4 = ip4Value(bytes, port) } };
    }

    pub fn fromIp6(bytes: [16]u8, port: u16) Dap {
        return .{ .value = .{ .ip6 = ip6Value(bytes, port) } };
    }

    pub fn fromUnresolved(host: []const u8, port: u16) error{InvalidHost}!Dap {
        if (isUnresolvedHost(host)) return error.InvalidHost;
        return .{ .value = .{ .unresolved = .{ .host = host, .port = port } } };
    }
};

/// A decoded network address for siggy. The host of an `unresolved` value
/// lives in the value arena, so the wrapper owns nothing of its own and may be
/// copied freely.
pub const Siggy = struct {
    value: Value,

    pub fn decode(
        self: *Siggy,
        source_arena: std.mem.Allocator,
        value_arena: std.mem.Allocator,
        node: anytype,
        diag: anytype,
    ) anyerror!void {
        const text: []const u8 = switch (node) {
            .literal => |text| text,
            .quoted => |text| text,
            else => return core.failShape(source_arena, diag, kind),
        };

        const result = parse(text) catch |err| return switch (err) {
            error.InvalidWire => core.fail(source_arena, diag, error.InvalidWire, text, kind, ""),
            error.OctetOutOfRange => outOfRange(source_arena, diag, text, "an IPv4 octet"),
            error.PortOutOfRange => outOfRange(source_arena, diag, text, "a port"),
        };

        switch (result.host) {
            .ip4 => |bytes| self.value = .{ .ip4 = ip4Value(bytes, result.port) },
            .ip6 => |bytes| self.value = .{ .ip6 = ip6Value(bytes, result.port) },
            .unresolved => |host| {
                const owned = try value_arena.dupe(u8, host);
                self.value = .{ .unresolved = .{ .host = owned, .port = result.port } };
            },
        }
    }

    pub fn encode(self: *const Siggy, allocator: std.mem.Allocator) anyerror![]const u8 {
        return encodeValue(self.value, allocator);
    }

    pub fn fromValue(value: Value) Siggy {
        return .{ .value = value };
    }

    pub fn fromIp4(bytes: [4]u8, port: u16) Siggy {
        return .{ .value = .{ .ip4 = ip4Value(bytes, port) } };
    }

    pub fn fromIp6(bytes: [16]u8, port: u16) Siggy {
        return .{ .value = .{ .ip6 = ip6Value(bytes, port) } };
    }

    pub fn fromUnresolved(host: []const u8, port: u16) error{InvalidHost}!Siggy {
        if (isUnresolvedHost(host)) return error.InvalidHost;
        return .{ .value = .{ .unresolved = .{ .host = host, .port = port } } };
    }
};

pub const Namespace = struct {
    pub const Value = Self.Value;
    pub const Dap = Self.Dap;
    pub const Siggy = Self.Siggy;
};
