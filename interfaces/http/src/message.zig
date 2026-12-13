//! One HTTP request in, one HTTP response out. Knows nothing of sockets or time.
//!
//! Section names in comments are those of the MCP transport specification:
//! https://modelcontextprotocol.io/specification/2025-11-25/basic/transports#streamable-http
//!
//! Only the head is parsed by `std.http`. Its body reader is not used, because
//! in Zig 0.17.1 a chunk size near 2^64 makes it overflow, which would let one
//! request stop the server.
const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const http = std.http;
const net = Io.net;
const mcp = @import("comb").mcp;

/// The one endpoint.
pub const path = "/mcp";

pub const Rules = struct {
    /// Accepted as well as loopback origins.
    allow_origins: []const []const u8 = &.{},
    /// Anything longer would be refused by the core.
    max_body_len: usize = (mcp.jsonrpc.ParseOptions{}).max_bytes,
};

pub const Response = struct {
    status: http.Status,
    content_type: []const u8 = "text/plain",
    body: []const u8 = "",
    /// Answers a `HEAD`, which must not be sent a body.
    head_only: bool = false,

    fn refusal(status: http.Status, reason: []const u8) Response {
        return .{ .status = status, .body = reason };
    }

    pub const timed_out: Response = .refusal(.request_timeout, "The request took too long to arrive.\n");
    const out_of_memory: Response = .refusal(.internal_server_error, "Out of memory.\n");

    /// Every response ends the connection. That way a connection is never idle,
    /// and no mistake about where a request ends can affect the next one.
    pub fn send(response: Response, out: *Io.Writer) Io.Writer.Error!void {
        try out.print("HTTP/1.1 {d} {s}\r\nconnection: close\r\ncontent-length: {d}\r\n", .{
            @backingInt(response.status), response.status.phrase() orelse "", response.body.len,
        });
        if (response.body.len > 0) try out.print("content-type: {s}\r\n", .{response.content_type});
        if (response.status == .method_not_allowed) try out.writeAll("allow: POST\r\n");
        try out.writeAll("\r\n");
        if (!response.head_only) try out.writeAll(response.body);
        try out.flush();
    }
};

/// What came of reading a request.
pub const Received = union(enum) {
    /// A body for the core.
    message: []const u8,
    /// The answer to a request that does not get that far.
    refused: Response,

    fn refuse(status: http.Status, reason: []const u8) Received {
        return .{ .refused = .refusal(status, reason) };
    }

    const truncated: Received = .refuse(.bad_request, "The request ended early.\n");
    const too_large: Received = .refuse(.payload_too_large, "The message is too large.\n");
    const bad_chunk: Received = .refuse(.bad_request, "Malformed chunked encoding.\n");
};

pub const ReceiveError = error{
    /// There is nobody to answer: the connection failed, or closed unused.
    Disconnected,
};

/// Reads and checks one request. The buffer of `in` limits the size of the head.
/// `out` is used only to tell a client that asked whether to go on.
pub fn receive(arena: Allocator, in: *Io.Reader, out: *Io.Writer, rules: Rules) ReceiveError!Received {
    return receiveInner(arena, in, out, rules) catch |err| switch (err) {
        error.OutOfMemory => .{ .refused = .out_of_memory },
        error.ReadFailed, error.WriteFailed, error.HttpConnectionClosing => error.Disconnected,
        error.HttpRequestTruncated, error.EndOfStream => .truncated,
        error.HttpHeadersOversize => .refuse(.request_header_fields_too_large, "The headers are too large.\n"),
    };
}

const InnerError = http.Reader.HeadError || Allocator.Error || error{ WriteFailed, EndOfStream };

fn receiveInner(arena: Allocator, in: *Io.Reader, out: *Io.Writer, rules: Rules) InnerError!Received {
    var server: http.Server = .init(in, out);
    // The head points into the buffer of `in`, so it must be finished with
    // before any of the body is read.
    const head_bytes = try server.reader.receiveHead();
    const head = http.Server.Request.Head.parse(head_bytes) catch |err| return switch (err) {
        error.UnknownHttpMethod => .refuse(.not_implemented, "Unknown HTTP method.\n"),
        error.HttpTransferEncodingUnsupported, error.CompressionUnsupported => unsupported_encoding,
        else => .refuse(.bad_request, "Malformed HTTP request.\n"),
    };
    if (check(head, head_bytes, rules)) |refusal| {
        var response = refusal;
        response.head_only = head.method == .HEAD;
        return .{ .refused = response };
    }

    const chunked = head.transfer_encoding == .chunked;
    const content_length = head.content_length orelse 0;
    if (content_length > rules.max_body_len) return .too_large;
    if (head.expect != null) {
        try out.writeAll("HTTP/1.1 100 Continue\r\n\r\n");
        try out.flush();
    }
    if (chunked) return receiveChunked(arena, in, rules.max_body_len);
    return .{ .message = try in.readAllocAll(arena, @intCast(content_length)) };
}

const unsupported_encoding: Received = .refuse(.unsupported_media_type, "Compressed messages are not supported.\n");

/// Everything the head alone can be refused for, or null.
fn check(head: http.Server.Request.Head, head_bytes: []const u8, rules: Rules) ?Response {
    var origin_ok = true;
    var version_ok = true;
    var accept: enum { absent, unsuitable, ok } = .absent;
    var hosts: usize = 0;

    var headers: http.HeaderIterator = .init(head_bytes);
    while (headers.next()) |header| {
        // A name with a space before its colon would not be recognised below,
        // though a proxy in front might have taken it for the real header.
        if (std.mem.findAny(u8, header.name, " \t\r\n\x00") != null or std.mem.findAny(u8, header.value, "\r\n\x00") != null)
            return .refusal(.bad_request, "Malformed HTTP header.\n");
        if (std.ascii.eqlIgnoreCase(header.name, "host")) {
            hosts += 1;
        } else if (std.ascii.eqlIgnoreCase(header.name, "origin")) {
            origin_ok = origin_ok and originAllowed(header.value, rules.allow_origins);
        } else if (std.ascii.eqlIgnoreCase(header.name, "mcp-protocol-version")) {
            version_ok = version_ok and for (mcp.protocol_versions) |version| {
                if (std.mem.eql(u8, version, header.value)) break true;
            } else false;
        } else if (std.ascii.eqlIgnoreCase(header.name, "accept")) {
            if (accept != .ok) accept = if (acceptsJson(header.value)) .ok else .unsuitable;
        } else if (std.ascii.eqlIgnoreCase(header.name, "content-length")) {
            // std also takes "+5" and "1_0", which a proxy may read otherwise.
            for (header.value) |c| if (!std.ascii.isDigit(c))
                return .refusal(.bad_request, "Malformed Content-Length.\n");
        }
    }

    // "Security Warning", 1: on all incoming connections, so before anything
    // else. This is what stops a web page from reaching a server on loopback
    // through a name it controls.
    if (!origin_ok) return .refusal(.forbidden, "This origin is not allowed.\n");

    // RFC 9112, 3.2.
    if (hosts > 1 or (hosts == 0 and head.version == .@"HTTP/1.1"))
        return .refusal(.bad_request, "There must be one Host header.\n");

    const target_path, _ = std.mem.cutScalar(u8, head.target, '?') orelse .{ head.target, "" };
    if (!std.mem.eql(u8, target_path, path)) return .refusal(.not_found, "The MCP endpoint is " ++ path ++ ".\n");

    // "Listening for Messages from the Server", 3: 405 says that there is no
    // event stream here. "Session Management", 5: and no session to delete.
    if (head.method != .POST) return .refusal(.method_not_allowed, "Use POST.\n");

    // "Protocol Version Header": any version but the core's is 400. Without the
    // header a server should assume 2025-03-26, which exists so that older
    // clients, and `initialize` itself, are served; so that is what happens.
    if (!version_ok) return .refusal(.bad_request, unsupported_version);

    const media_type = mediaType(head.content_type orelse "");
    if (!std.ascii.eqlIgnoreCase(media_type, "application/json"))
        return .refusal(.unsupported_media_type, "Content-Type must be application/json.\n");
    if (head.transfer_compression != .identity) return unsupported_encoding.refused;

    // "Sending Messages to the Server", 2: the client must list both
    // application/json and text/event-stream. What to do if it does not is left
    // open. Only JSON is ever sent here, so only a header that rules JSON out is
    // refused. By RFC 9110, 12.5.1, no header at all means anything will do.
    if (accept == .unsuitable) return .refusal(.not_acceptable, "Accept must include application/json.\n");

    // RFC 9112, 6.1: a sign of request smuggling.
    if (head.transfer_encoding == .chunked and head.content_length != null)
        return .refusal(.bad_request, "Content-Length and Transfer-Encoding exclude each other.\n");
    if (head.expect) |expect| if (!std.ascii.eqlIgnoreCase(expect, "100-continue"))
        return .refusal(.expectation_failed, "Unknown expectation.\n");
    return null;
}

const unsupported_version = text: {
    var text: []const u8 = "Unsupported MCP-Protocol-Version. Supported:";
    for (mcp.protocol_versions) |version| text = text ++ " " ++ version;
    break :text text ++ "\n";
};

/// Without parameters such as `charset`.
fn mediaType(value: []const u8) []const u8 {
    const end = std.mem.findScalar(u8, value, ';') orelse value.len;
    return std.mem.trim(u8, value[0..end], " \t");
}

fn acceptsJson(value: []const u8) bool {
    var ranges = std.mem.splitScalar(u8, value, ',');
    next: while (ranges.next()) |range| {
        for ([_][]const u8{ "application/json", "application/*", "*/*" }) |suitable| {
            if (std.ascii.eqlIgnoreCase(mediaType(range), suitable)) break;
        } else continue;
        // A weight of zero means "not this".
        var parameters = std.mem.splitScalar(u8, range, ';');
        _ = parameters.next();
        while (parameters.next()) |parameter| {
            const name, const weight = std.mem.cutScalar(u8, parameter, '=') orelse continue;
            if (!std.ascii.eqlIgnoreCase(std.mem.trim(u8, name, " \t"), "q")) continue;
            if (std.mem.trim(u8, weight, " \t0.").len == 0) continue :next;
        }
        return true;
    }
    return false;
}

fn originAllowed(origin: []const u8, allowed: []const []const u8) bool {
    for (allowed) |candidate| if (std.ascii.eqlIgnoreCase(candidate, origin)) return true;

    const scheme, const authority = std.mem.cut(u8, origin, "://") orelse return false;
    if (!std.ascii.eqlIgnoreCase(scheme, "http") and !std.ascii.eqlIgnoreCase(scheme, "https")) return false;
    if (net.IpAddress.parseLiteral(authority)) |address| return isLoopback(address) else |_| {}
    const host, const port = std.mem.cutScalar(u8, authority, ':') orelse .{ authority, "0" };
    _ = std.fmt.parseInt(u16, port, 10) catch return false;
    return std.ascii.eqlIgnoreCase(host, "localhost");
}

pub fn isLoopback(address: net.IpAddress) bool {
    return switch (address) {
        .ip4 => |ip4| ip4.bytes[0] == 127,
        // `Ip6Address.isLoopBack` looks at only some of the bytes.
        .ip6 => |ip6| std.mem.eql(u8, &ip6.bytes, &net.Ip6Address.loopback(0).bytes),
    };
}

/// RFC 9112, 7.1. Trailers are skipped.
fn receiveChunked(arena: Allocator, in: *Io.Reader, max_len: usize) InnerError!Received {
    var body: Io.Writer.Allocating = .init(arena);
    while (true) {
        const line = try takeLine(in) orelse return .bad_chunk;
        const digits = std.mem.trimEnd(u8, line[0 .. std.mem.findScalar(u8, line, ';') orelse line.len], " \t");
        for (digits) |c| if (!std.ascii.isHex(c)) return .bad_chunk;
        const len = std.fmt.parseInt(u64, digits, 16) catch |err| switch (err) {
            error.Overflow => return .too_large,
            error.InvalidCharacter => return .bad_chunk,
        };
        if (len == 0) break;
        if (len > max_len - body.written().len) return .too_large;
        in.streamExact(&body.writer, @intCast(len)) catch |err| switch (err) {
            // Writing to memory fails only when there is none.
            error.WriteFailed => return error.OutOfMemory,
            else => |e| return e,
        };
        const end = try takeLine(in) orelse return .bad_chunk;
        if (end.len != 0) return .bad_chunk;
    }
    while (try takeLine(in)) |trailer| {
        if (trailer.len == 0) return .{ .message = body.written() };
    }
    return .bad_chunk;
}

/// Null if the line does not fit in the buffer.
fn takeLine(in: *Io.Reader) error{ ReadFailed, EndOfStream }!?[]const u8 {
    const line = in.takeDelimiterInclusive('\n') catch |err| switch (err) {
        error.StreamTooLong => return null,
        else => |e| return e,
    };
    const without_newline = line[0 .. line.len - 1];
    return std.mem.cutSuffix(u8, without_newline, "\r") orelse without_newline;
}

/// Passes a message to the core. The response may be allocated in `arena`.
///
/// A message the core cannot make sense of is not an HTTP error: the answer is
/// a JSON-RPC error with status 200.
pub fn answer(store: *mcp.Store, io: Io, arena: Allocator, message: []const u8) Io.Cancelable!Response {
    return answerInner(store, io, arena, message) catch |err| switch (err) {
        error.Canceled => error.Canceled,
        error.OutOfMemory => .out_of_memory,
    };
}

fn answerInner(store: *mcp.Store, io: Io, arena: Allocator, message: []const u8) mcp.HandleError!Response {
    // "Sending Messages to the Server", 4: a response that cannot be accepted
    // must get an HTTP error. None can be, as the core never asks for anything.
    if (try isResponse(arena, message))
        return .refusal(.bad_request, "This server sends no requests, so it expects no responses.\n");
    const response = try mcp.handle(store, io, arena, message) orelse return .{ .status = .accepted };
    return .{ .status = .ok, .content_type = "application/json", .body = response };
}

/// Whether this is a JSON-RPC response: it has a result or an error, and no
/// method. Text that is not JSON is not, and is left for the core to refuse.
fn isResponse(arena: Allocator, message: []const u8) Allocator.Error!bool {
    var scanner: std.json.Scanner = .initCompleteInput(arena, message);
    defer scanner.deinit();
    return hasOutcome(arena, &scanner) catch |err| switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        else => false,
    };
}

fn hasOutcome(arena: Allocator, scanner: *std.json.Scanner) !bool {
    if (try scanner.next() != .object_begin) return false;
    var has_outcome = false;
    while (true) {
        const name = switch (try scanner.nextAlloc(arena, .alloc_if_needed)) {
            .string, .allocated_string => |name| name,
            else => break,
        };
        if (std.mem.eql(u8, name, "method")) return false;
        if (std.mem.eql(u8, name, "result") or std.mem.eql(u8, name, "error")) has_outcome = true;
        try scanner.skipValue();
    }
    return has_outcome and try scanner.next() == .end_of_document;
}
