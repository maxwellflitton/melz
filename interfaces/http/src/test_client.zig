//! A client for the tests: writes a request as it is given, and reads until the
//! server closes the connection.
const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const net = Io.net;

/// A request line and the headers every correct request has.
pub const post_head = "POST /mcp HTTP/1.1\r\nhost: 127.0.0.1\r\ncontent-type: application/json\r\n" ++
    "accept: application/json, text/event-stream\r\n";

pub fn post(arena: Allocator, body: []const u8) ![]const u8 {
    return arena.print(post_head ++ "mcp-protocol-version: 2025-11-25\r\ncontent-length: {d}\r\n\r\n{s}", .{ body.len, body });
}

pub const Response = struct {
    status: u16,
    /// The status line and the headers.
    head: []const u8,
    body: []const u8,

    /// Points into `bytes`. Checks what is true of every response.
    pub fn parse(bytes: []const u8) !Response {
        const head, const body = std.mem.cut(u8, bytes, "\r\n\r\n") orelse return error.NoResponse;
        const after_version = std.mem.cutPrefix(u8, head, "HTTP/1.1 ") orelse return error.NotHttp;
        const response: Response = .{
            .status = try std.fmt.parseInt(u16, after_version[0..3], 10),
            .head = head,
            .body = body,
        };
        try std.testing.expectEqualStrings("close", response.header("connection") orelse "");
        return response;
    }

    pub fn header(response: Response, name: []const u8) ?[]const u8 {
        var lines = std.mem.splitSequence(u8, response.head, "\r\n");
        while (lines.next()) |line| {
            const line_name, const value = std.mem.cut(u8, line, ": ") orelse continue;
            if (std.ascii.eqlIgnoreCase(line_name, name)) return value;
        }
        return null;
    }
};

pub fn connect(io: Io, address: net.IpAddress) !net.Stream {
    return address.connect(io, .{ .mode = .stream });
}

pub fn write(io: Io, stream: net.Stream, bytes: []const u8) !void {
    var writer = stream.writer(io, &.{});
    try writer.interface.writeAll(bytes);
}

pub fn readResponse(io: Io, arena: Allocator, stream: net.Stream) !Response {
    var buffer: [4096]u8 = undefined;
    var reader = stream.reader(io, &buffer);
    return .parse(try reader.interface.allocRemaining(arena, .unlimited));
}

/// Sends one request on a connection of its own.
pub fn exchange(io: Io, arena: Allocator, address: net.IpAddress, request: []const u8) !Response {
    const stream = try connect(io, address);
    defer stream.close(io);
    try write(io, stream, request);
    return readResponse(io, arena, stream);
}
