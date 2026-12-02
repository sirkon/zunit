# zunit: network address literals for dap and siggy

Promoted from `.mailbox/network-addr/3.md`.

## Purpose and scope

`zunit.NetAddr` adds one dependency-free unit to the module: a `host:port` literal that decodes to exactly one of an
IPv4 socket address, an IPv6 socket address, or an unresolved DNS name with a port. It is usable in the same two places
as the volume and duration units, as a dap command-line value and as a siggy config leaf:

```zig
.bind = dap.Flag(zunit.NetAddr.Dap){ .help = "Listen address." }
listen: zunit.NetAddr.Siggy,
```

Unlike `Volume` and `Duration` it has no base parameter, so it is a plain namespace rather than a comptime factory.
Parsing is pure: `zunit.NetAddr` performs no syscalls, no DNS resolution, no name lookup, and no formatting while
decoding. `localhost` has no special meaning, and a name is never converted into an address.

Target Zig version is 0.17: the design depends on `std.Io.net` (Zig 0.17 removed `std.net`), and was verified with a
local 0.17.1 toolchain against dap v0.0.9 and siggy v0.0.1.

## Public surface

The package root exports exactly one new name:

```zig
pub const NetAddr = netaddr.Namespace;
```

`src/unit/netaddr.zig` holds the implementation and rebuilds the namespace from file-scope types, mirroring `volume.zig`
and `duration.zig`:

```zig
pub const Value = union(enum) {
    ip4: std.posix.sockaddr.in,
    ip6: std.posix.sockaddr.in6,
    unresolved: struct { host: []const u8, port: u16 },
};

pub const Namespace = struct {
    pub const Value = netaddr.Value;
    pub const Dap = netaddr.Dap;
    pub const Siggy = netaddr.Siggy;
};
```

The namespace has exactly three members: the shared value union and the two SDK wrappers. Both wrappers expose the
decoded value through a public field named `value`, not through an accessor, so `addr.value` is a `NetAddr.Value` for
either SDK.

## Value model

- `ip4` and `ip6` are ready-to-use socket addresses. `port` is in network byte order (`std.mem.nativeToBig(u16, port)`);
  `family` is `std.posix.AF.INET` / `.INET6`; `ip6.flowinfo` and `ip6.scope_id` are `0`; `ip6.addr` is the 16-byte
  big-endian address copied from `std.Io.net.Ip6Address.bytes`.
- `ip4.addr` is `@bitCast([4]u8{ a, b, c, d })`, which stores the octets in memory order on both endiannesses, matching
  what `sockaddr.in.addr` expects. `@bitCast` of that field back to `[4]u8` returns the same four octets, which is what
  encoding uses.
- Service fields that differ per platform (`zero` on Linux and Windows, `len` on macOS and the BSDs) are never written.
  Values are built with struct-literal defaults, so the same code compiles and behaves correctly on every supported
  layout.
- `unresolved.host` is the host slice from the literal, borrowed by the pure parser and owned by the wrapper after
  decode. `unresolved.port` is in host byte order, unlike the socket-address variants.
- Zero is a valid port, and `0.0.0.0:0` is a valid value. A port is never `null` and never optional.

Parsing produces `host` bytes and a host-order port; materialization writes the socket address:

```zig
fn ip4Value(bytes: [4]u8, port: u16) std.posix.sockaddr.in {
    return .{ .port = std.mem.nativeToBig(u16, port), .addr = @bitCast(bytes) };
}

fn ip6Value(bytes: [16]u8, port: u16) std.posix.sockaddr.in6 {
    return .{ .port = std.mem.nativeToBig(u16, port), .flowinfo = 0, .addr = bytes, .scope_id = 0 };
}
```

Neither helper touches an allocator. Ownership is attached only by the SDK wrappers, which is what keeps the "pure
parsing" promise true even though a decoded value may own its host.

## Literal grammar

Every accepted spelling carries a mandatory port. The literal is split into a host part and a port part, the host is
classified, and the port is scanned, in that order and only that order.

### Split rule

1. If the literal starts with `[`, the first `]` must exist, the byte after it must be `:`, and everything after that
   colon is the port. The bracket contents are parsed as IPv6, exactly, with no shell-style escaping and no scope.
2. Otherwise the literal is split at its last `:`. A literal with no `:` has a missing port. A `:` left inside the host
   part means the literal was an unbracketed IPv6 attempt and is rejected. An empty host is the `:port` shorthand and
   becomes `0.0.0.0`.
3. A non-empty unbracketed host made only of decimal digits and dots, with at least one dot, is an IPv4 attempt and must
   pass the strict IPv4 parser. It is never retried as a DNS name. A digits-only host such as `123` has no dot and is a
   DNS name.

The whole literal is consumed; trailing bytes are never ignored, and whitespace is never part of a literal.

### Host classification

- **IPv4**: four decimal octets, each `0..255`, written without leading zeros except the single digit `0`. This is
  exactly `std.Io.net.Ip4Address.parse`, whose `NonCanonical`, `Incomplete`, `InvalidCharacter` and `InvalidEnd` are
  grammar failures and whose `Overflow` is a value failure.
- **IPv6**: RFC 5952 parsing including `::` shortening, uppercase input and embedded IPv4, exactly
  `std.Io.net.Ip6Address.parse`. An embedded IPv4 form yields `ip6`, never `ip4`, so `[::ffff:192.0.2.1]:80` is an IPv6
  socket address. A zone/scope suffix (`%eth0`) produces `error.UnresolvedScope`, which is a grammar failure: no OS call
  is ever made to resolve it.
- **DNS name**: the prelude's negative byte rule, plus ASCII control bytes. Reject empty hosts, any byte `<= 0x20`,
  `0x7f`, and `:`, `/`, `[`, `]`. Everything else is accepted byte-for-byte: no case folding, no IDNA, no RFC 1123
  label structure, no length limit, and `%`, `_`, `@`, `?`, `#`, non-ASCII bytes, leading/trailing/consecutive dots are
  all legal.

### Port

A run of decimal digits with no sign, accumulated with checked `u16` arithmetic. Leading zeros are accepted with no
length limit (`0080` and `80` decode identically, and a run of zeros never overflows). A non-digit byte is a grammar
failure; a value above `65535` is a value failure.

### Verdicts

| input                                       | verdict                                                           |
| ------------------------------------------- | ----------------------------------------------------------------- |
| `127.0.0.1:80`                              | `ip4`, octets `127.0.0.1`, port 80                                |
| `0.0.0.0:0`                                 | `ip4`, port 0                                                     |
| `:80`                                       | `ip4`, `0.0.0.0`, port 80                                         |
| `[::1]:443`                                 | `ip6`                                                             |
| `[::]:0`                                    | `ip6`, all-zero address                                           |
| `[2001:db8::1]:65535`                       | `ip6`                                                             |
| `[::ffff:192.0.2.1]:80`                     | `ip6`, not `ip4`                                                  |
| `[::FFFF:192.0.2.1]:80`                     | `ip6`, encodes as `[::ffff:192.0.2.1]:80`                         |
| `[::1.2.3.4]:80`                            | `ip6`, encodes as `[::102:304]:80`                                |
| `localhost:8080`                            | `unresolved`, host `localhost`                                    |
| `example.com:443`                           | `unresolved`                                                      |
| `example.com:0080`                          | `unresolved`, port 80, encodes as `example.com:80`                |
| `123:80`                                    | `unresolved`, host `123`                                          |
| `_svc.example:53`, `ho%st:80`               | `unresolved`                                                      |
| `""`                                        | grammar error                                                     |
| `127.0.0.1`                                 | grammar error: a port is mandatory                                |
| `127.0.0.1:`, `[::1]:`                      | grammar error: empty port                                         |
| `127.0.0.1:8a`                              | grammar error: non-digit port                                     |
| `127.0.0.1:65536`                           | value error: port out of range                                    |
| `01.2.3.4:80`                               | grammar error: leading zero in an octet                           |
| `1.2.3:80`, `1.2.3.4.5:80`, `1.2.3.4.:80`   | grammar error: a digits-and-dots host must be a full IPv4 address |
| `256.1.1.1:80`                              | value error: IPv4 octet out of range                              |
| `.:80`, `..:80`                             | grammar error: dotted host is not an IPv4 address                 |
| `:`, `::1:80`                               | grammar error: empty port, or unbracketed IPv6                    |
| `[::1]`                                     | grammar error: missing port                                       |
| `[::1]80`                                   | grammar error: missing `:` after the bracket                      |
| `[]:80`                                     | grammar error: empty bracketed host                               |
| `[[::1]]:80`                                | grammar error: bracketed content must be IPv6                     |
| `[fe80::1%eth0]:80`                         | grammar error: scopes are unsupported                             |
| `[1.2.3.4]:80`                              | grammar error: bracketed content must be IPv6                     |
| `[::1]:80:90`                               | grammar error: port contains a colon                              |
| `host name:80`, `host/name:80`, `ho[st]:80` | grammar error: forbidden host byte                                |
| `127.0.0.1:80 `, ` 127.0.0.1:80`            | grammar error: whitespace is never part of the literal            |
| `+80`, `host:+80`                           | grammar error: only decimal digits are a port                     |

The same rules apply to a siggy quoted payload: by the time the wrapper's `decode` sees the text, siggy has removed the
quotes and resolved the escapes.

### Check order

One fixed order decides which failure is reported for a doubly invalid literal: structure, then host, then port. The
first failure sets the class and the message.

| input             | reported failure                                      |
| ----------------- | ----------------------------------------------------- |
| `1.2.3:8a`        | grammar, about the IPv4 host                          |
| `127.0.0.1:8a`    | grammar, about the port                               |
| `256.1.1.1:8a`    | value, about the IPv4 octet                           |
| `1.2.3.4:65536`   | value, about the port                                 |

## Parsing pipeline

`parse` is a free function with no allocator, no syscalls and no formatting:

```zig
const Parsed = union(enum) {
    ip4: [4]u8,
    ip6: [16]u8,
    unresolved: []const u8,
};

const ParseResult = struct {
    host: Parsed,
    port: u16, // host byte order
};

const ParseError = error{ InvalidWire, OctetOutOfRange, PortOutOfRange };

pub fn parse(text: []const u8) ParseError!ParseResult;
```

Two tags carry the value class because the two value failures need different diagnostic nouns and the class cannot be
recovered afterwards. Address parsing delegates to std and maps its errors:

- `Ip4Address.parse(host, 0)`: `Overflow` becomes `OctetOutOfRange`; `NonCanonical`, `InvalidEnd`, `InvalidCharacter`
  and `Incomplete` become `InvalidWire`.
- `Ip6Address.parse(host, 0)`: `UnresolvedScope` (a `%scope` suffix) and `ParseFailed` both become `InvalidWire`.

The port argument to both std parsers is `0` and is discarded: only `.bytes` is kept, and the real port is applied by
`ip4Value` / `ip6Value` in materialization. The parser therefore returns a value that is independent of any allocator
and of any OS state.

## Canonical encoding

`encode` always produces text that `decode` accepts back, and always includes a port, including `0`:

| value                           | encodes as                  |
| ------------------------------- | --------------------------- |
| `ip4` `127.0.0.1:80`            | `127.0.0.1:80`              |
| `ip4` `0.0.0.0:0` from `:0`     | `0.0.0.0:0`                 |
| `ip6` `::1:443`                 | `[::1]:443`                 |
| `ip6` `::`                      | `[::]:0`                    |
| `ip6` `::ffff:192.0.2.1`        | `[::ffff:192.0.2.1]:443`    |
| `ip6` `64:ff9b::192.0.2.33`     | `[64:ff9b::192.0.2.33]:443` |
| `ip6` `::1.2.3.4`               | `[::102:304]:443`           |
| `ip6` `1:0:0:2:0:0:3:4`         | `[1::2:0:0:3:4]:443`        |
| `unresolved` `Example.COM:80`   | `Example.COM:80`            |
| `unresolved` `example.com:0080` | `example.com:80`            |

- `ip4` and `ip6` are formatted by rebuilding the matching `std.Io.net` address from the socket address
  (`@bitCast(addr)` back to `[4]u8`, `addr` as-is for `ip6`, port through `bigToNative`), then calling `format` on a
  `std.Io.Writer.Allocating`. `Ip4Address.format` takes the address by value and `Ip6Address.format` takes it by
  `*const`; the difference is invisible in the design.
- The formatters already emit the whole `host:port` spelling, brackets included: lowercase hex, longest zero run
  compressed (leftmost on ties, only runs of two or more), `[::ffff:a.b.c.d]:port` for IPv4-mapped and
  `[64:ff9b::a.b.c.d]:port` for NAT64.
- `unresolved` is `std.fmt.allocPrint(allocator, "{s}:{d}", .{ host, port })`, which preserves the host bytes exactly,
  case included.
- The `:port` shorthand is not restored: `:80` decodes to `ip4` `0.0.0.0` and encodes as `0.0.0.0:80`. A port with
  leading zeros always encodes without them.
- The only error translation is `Dap.encode`, whose error set is `std.mem.Allocator.Error`: `Io.Writer.Error` is
  exactly `error{WriteFailed}`, and `Allocating` reports out-of-memory through it, so mapping `WriteFailed` to
  `OutOfMemory` loses nothing. `Siggy.encode` returns `anyerror`, so it passes `WriteFailed` through unchanged.

## Error classes and diagnostics

| failure class                                        | dap            | siggy                    |
| ---------------------------------------------------- | -------------- | ------------------------ |
| structure, host bytes, classification, syntax, scope | `InvalidWire`  | `error.Custom` + message |
| port bytes that are not decimal digits               | `InvalidWire`  | `error.Custom` + message |
| IPv4 octet above 255                                 | `InvalidValue` | `error.Custom` + message |
| port above 65535                                     | `InvalidValue` | `error.Custom` + message |
| block or tagged node                                 | not applicable | `UnsupportedShape` + msg |

The messages are:

| class       | siggy message                                       |
| ----------- | --------------------------------------------------- |
| grammar     | `invalid network address literal '{text}'`          |
| octet range | `'{text}' is out of range for an IPv4 octet`        |
| port range  | `'{text}' is out of range for a port`               |
| node shape  | `network address expects a literal or quoted value` |

- The grammar message is produced by `core.fail` with `kind = "network address"`, whose `InvalidWire` branch is
  `"invalid {s} literal '{s}'"`.
- The shape message is produced by `core.failShape` with the same `kind`.
- The two value messages are formatted directly by the wrapper with
  `std.fmt.allocPrint(source_arena, "'{s}' is out of range for {s}", .{ text, noun })` and `diag.code = error.Custom`,
  because `core.fail`'s overflow branch is unquoted (`"{s} is out of range for {s}"`, as used by the volume and
  duration units). `core.zig` needs no change for this unit.
- Messages are formatted into `source_arena`; siggy persists the surviving diagnostic into the value arena itself.
  `diag.offset` arrives pre-filled and is never touched.
- All four messages are asserted verbatim in tests and are therefore API. A scope ID is a grammar failure, as the
  prelude requires, not a value failure.

## Wrapper contracts

`Dap`:

```zig
pub const Dap = struct {
    value: Value,
    owned_host: ?[]u8 = null,

    pub fn decode(
        allocator: std.mem.Allocator,
        data: []const u8,
    ) (error{ InvalidWire, InvalidValue } || std.mem.Allocator.Error)!Dap;

    pub fn encode(self: *const Dap, allocator: std.mem.Allocator) std.mem.Allocator.Error![]const u8;

    pub fn deinit(self: *Dap, allocator: std.mem.Allocator) void;

    pub fn fromValue(value: Value) Dap;
    pub fn fromIp4(bytes: [4]u8, port: u16) Dap;
    pub fn fromIp6(bytes: [16]u8, port: u16) Dap;
    pub fn fromUnresolved(host: []const u8, port: u16) error{InvalidHost}!Dap;
};
```

`decode` runs `parse`, materializes the value, and duplicates an `unresolved` host with `allocator`, storing the copy in
`owned_host` and pointing `value.unresolved.host` at it. It performs exactly one allocation and only for `unresolved`;
`ip4` and `ip6` never allocate. `OctetOutOfRange` and `PortOutOfRange` both surface as `error.InvalidValue`.

`Siggy`:

```zig
pub const Siggy = struct {
    value: Value,

    pub fn decode(
        self: *Siggy,
        source_arena: std.mem.Allocator,
        value_arena: std.mem.Allocator,
        node: anytype,
        diag: anytype,
    ) anyerror!void;

    pub fn encode(self: *const Siggy, allocator: std.mem.Allocator) anyerror![]const u8;

    pub fn fromValue(value: Value) Siggy;
    pub fn fromIp4(bytes: [4]u8, port: u16) Siggy;
    pub fn fromIp6(bytes: [16]u8, port: u16) Siggy;
    pub fn fromUnresolved(host: []const u8, port: u16) error{InvalidHost}!Siggy;
};
```

`decode` accepts only `.literal` and `.quoted` nodes and rejects `.block` and `.tagged` with `core.failShape`. It
duplicates an `unresolved` host into `value_arena` and allocates nothing else, so the decoded value survives the
source-arena reset. `Siggy` has no `deinit`: the value arena owns the host, and a decoded `Siggy` may be copied freely.

`node` and `diag` are `anytype`, so the module never imports siggy; at every call site they are siggy's `AstNode` and
`*siggy.Diagnostic`, and the test submodule proves it against the real SDK.

### Constructors

The constructors are allocation-free and produce `owned_host = null`:

- `fromValue(value)` is infallible and trusts the caller for the host lifetime. Every constructor's `fromValue` is the
  low-level escape hatch, and a caller that passes an `unresolved` value with an invalid host can make `encode` emit
  text that `decode` rejects.
- `fromIp4(bytes, port)` and `fromIp6(bytes, port)` are infallible and reuse `ip4Value` / `ip6Value`.
- `fromUnresolved(host, port)` is fallible with `error{InvalidHost}` and rejects exactly the DNS byte rule the decoder
  enforces: empty, any byte `<= 0x20` or `0x7f`, and `:`, `/`, `[`, `]`. This is what keeps the round-trip invariant
  true for every safe constructor: without the check, `fromUnresolved("", 80)` would encode to `:80` and decode as
  `ip4` `0.0.0.0:80`, and `fromUnresolved("a:b", 80)` would encode to text the decoder rejects.

A dap `.direct` default authored with a constructor is not stored verbatim: dap builds a temporary, calls `encode`,
frees the wire text, and calls `decode` on it. The value that ends up in the view is therefore a decoded one, which owns
its host and is released by `Dap.deinit`. This is why the round-trip property is a requirement and not a nicety.

### Ownership and copies

`Value` is exposed as a plain public field, as the prelude requires, and Zig has no read-only fields, so ownership has
to be stated:

- A decoded `Dap` with a non-null `owned_host` owns that slice and frees it in `deinit`. Copying such a value and
  calling `deinit` on both copies is a double free; the `Dap` doc comment states the rule.
- Hand-built values always have `owned_host = null`, so `deinit` does nothing for them and they are safe to copy. Their
  host may point at a comptime literal or at caller-owned memory, and the wrapper neither frees nor copies it.
- `Siggy` never owns anything outside the value arena, so it is always safe to copy.

### Allocation profile

`parse`, `ip4Value`, `ip6Value` and every constructor allocate nothing. Decode allocates exactly once, only for an
`unresolved` host, and only in the wrapper: `Dap.decode` in its own allocator, `Siggy.decode` in `value_arena`. `encode`
allocates only its output text, and a failing siggy `decode` allocates its message in `source_arena`.

## dap integration constraints

Verified against dap v0.0.9 (commit 2abdabc, `minimum_zig_version = "0.17.0"`); names refer to `src/dap.zig`:

- The custom-type gate is presence-only: `isDecodable` accepts a struct declaring `decode`, `encode` and `deinit`. No
  dap type appears in any required signature.
- `decodeInto` runs `out.* = try T.decode(allocator, data)` inside a function whose error set is
  `DecodeError || std.mem.Allocator.Error`, where `DecodeError` is
  `std.mem.Allocator.Error || error{ InvalidWire, InvalidValue }`. The wrapper's error set is exactly the
  non-allocator half plus allocator errors.
- `View` owns every custom value and releases it through the mandatory `deinit`; `deinit` must free internal
  allocations and must not free the value itself. That is the split `owned_host` implements.
- `assignDirectDefault` builds a temporary `T`, calls `tmp.encode(allocator)`, frees the wire text, and then calls
  `T.decode(allocator, wire)`. A borrowed host would dangle here, which is why decode duplicates it.
- Help text renders defaults through `encode` as well, so a `.direct` default must encode to a spelling that decodes
  back to an equal value.
- `encode` is invoked on a `var` (auto-ref), so the shared spelling `encode(self: *const Self, allocator)` serves dap.

## siggy integration constraints

Verified against siggy v0.0.1 (commit 9933fec, `minimum_zig_version = "0.17.0"`):

- The custom-leaf gate (`isCustom`, `src/siggy/support.zig`) accepts a struct declaring `decode` and `encode`, where
  `decode`'s first parameter is exactly `*T` with at least two parameters total and `encode`'s first parameter is
  exactly `T` or `*const T`. A mutable `*T` self on `encode` is not recognized.
- The call is `T.decode(self_ptr, source_arena, value_arena, node, &diag)` (`src/siggy/schema.zig`); siggy
  pre-allocates `Self` in the value arena, so `decode` only fills it.
- `source_arena` is scratch and is freed before `parse` returns: never keep its memory in the decoded value. Quoted
  payloads and literal copies live in `source_arena`, so the `unresolved` host must be duplicated into `value_arena`.
- `AstNode` is `union(enum) { literal: []const u8, quoted: []const u8, block: *Block, tagged: Tagged }` and carries no
  offset; `diag.offset` arrives pre-filled and must not be touched.
- On error from a custom `decode`, siggy keeps the `diag.code` and `diag.message` set by the wrapper and surfaces
  `classify(diag.code)`, the identity for every `ParsingError` member. Both `Custom` and `UnsupportedShape` are
  members, which is why the grammar/value/shape split reaches the user unchanged.
- The encoder calls `T.encode(&value, alloc)` for a `*const T` self (`encodeCustom`, `src/siggy/schema.zig`).
- siggy resolves optionality before consulting a custom decoder: `k = { }` for a `?zunit.NetAddr.Siggy` field yields
  `null` and the wrapper's `decode` never runs.

## Module layout, tests and docs

```text
src/
  root.zig            # adds: pub const NetAddr = netaddr.Namespace;
  unit/
    netaddr.zig       # Value, parse, materializers, encoders, Dap, Siggy, Namespace
  tests/
    netaddr_parse.zig # grammar, canonicalization, purity
    netaddr_dap.zig   # dap decode/encode/defaults/deinit
    netaddr_siggy.zig # siggy decode/encode/diagnostics/arena discipline
```

- `src/unit/netaddr.zig` imports only `std` and `core.zig`, so the layering rule is unchanged: no dap and no siggy
  import in the public module, and none in `build.zig`'s module definition.
- All three test files are added to `src/tests/root.zig`; a file that is not listed there does not run.
- `src/tests/core.zig` extends its `root:` assertions with `NetAddr`: `@hasDecl(zunit, "NetAddr")`, `Dap` has `decode`,
  `encode` and `deinit`, `Siggy` has `decode` and `encode` and no `deinit`, and neither wrapper has `value64` or
  `fromNanos`.
- `README.md` gains a short `NetAddr` example next to the volume and duration ones.
- `AGENTS.md` gains `src/unit/netaddr.zig` and the three test files in its architecture section, with a note that this
  unit has no base parameter.
- `AGENTS-SDK.md` is updated where it claims the root exports "exactly two base enums and two comptime factories": the
  public-surface section, a literal-grammar subsection, the wrapper-API section, the canonical-encoding table, and the
  errors table.

## Test obligations

- Every row of the verdict table, with the exact error class; the check-order cases `1.2.3:8a`, `127.0.0.1:8a`,
  `256.1.1.1:8a` and `1.2.3.4:65536`.
- IPv4 boundaries `0` and `255`, `256`, leading zeros, too few and too many octets, trailing dot.
- IPv6 canonicalization: `::`, `::1`, the leftmost-tie run, a single zero group left uncompressed, uppercase input,
  IPv4-mapped, NAT64, a non-mapped embedded IPv4 (`::1.2.3.4` -> `::102:304`), and scope rejection.
- Port boundaries `0`, `65535`, `65536`, empty, non-digit, a long run of leading zeros, and `0080` encoding as `80`.
- Unresolved host byte rules, byte-for-byte case preservation, and non-ASCII bytes.
- Round trip for every variant: `encode` then `decode` yields an equal value, field-by-field for `ip4`/`ip6` and
  `std.mem.eql` for `unresolved` hosts, including values built by all four constructors.
- `fromUnresolved` rejection for each forbidden byte class, and acceptance of `%`, `_`, non-ASCII and dotted forms.
- Allocation discipline with `std.testing.FailingAllocator`: `fail_index = 0` still decodes `ip4` and `ip6` literals in
  both wrappers, and makes an `unresolved` literal fail with `OutOfMemory`; with a counting allocator a successful
  `unresolved` decode records exactly one allocation and `ip4`/`ip6` record none.
- dap: flag and argument decode, canonical encode output in help text, `.direct` defaults for all three variants
  round-tripped through dap's own encode/decode machinery, `deinit` releasing only owned hosts, and leak freedom under
  `std.testing.allocator`.
- siggy: literal and quoted decode, block and tagged rejection, verbatim diagnostics with untouched offsets,
  `stringify` round trip, and the value surviving a source-arena reset including the unresolved host.
- Direct `parse` tests via a relative import of `../unit/netaddr.zig`, in the style of `src/tests/core.zig`.

## Platform scope

Nothing in the design is Linux-specific. `ip4Value` and `ip6Value` write only fields that exist on every supported
layout and leave `len` and `zero` to their defaults, so the macOS, BSD and Windows layouts are served by the same code
without a special case. Linux is the target that is actually tested; a cross-target compile check is not part of this
change, and no artificial target restriction is added.

## Where this design supersedes the prelude

The prelude is the charter; this document is normative wherever the correspondence moved past its prose:

- the public type is `zunit.NetAddr`, a plain namespace with `Value`, `Dap` and `Siggy`, not a base-parametrized
  factory;
- "`host` borrows the input without allocations" holds for `parse` only: the pure parser borrows, and each SDK wrapper
  duplicates the host because both SDK contracts forbid keeping the input or `source_arena` alive;
- a host made of digits and dots with at least one dot must be a full valid IPv4 address and is never retried as a
  name, while a digits-only host such as `123` is an unresolved name;
- port leading zeros are accepted and canonicalized away, since the prelude constrains leading zeros only for IPv4
  octets;
- a zone/scope suffix is a grammar error, never resolved, and `fromUnresolved` refuses a host the decoder would refuse.
