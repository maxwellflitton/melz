//! Times as the tools read and print them: ISO 8601, UTC.
const std = @import("std");
const Allocator = std.mem.Allocator;
const text = @import("../codec/root.zig").text;

const us_per_second = std.time.us_per_s;
const seconds_per_day = std.time.s_per_day;
const us_per_day = seconds_per_day * us_per_second;

/// Microseconds since the Unix epoch, within the years 1 to 9999.
pub const Micros = i64;

const first: Micros = daysFromDate(1, 1, 1) * us_per_day;
const last: Micros = daysFromDate(10000, 1, 1) * us_per_day - 1;

pub fn fromNanos(nanos: i96) Micros {
    return @intCast(@divFloor(nanos, std.time.ns_per_us));
}

/// `2026-09-20T09:00:00+00:00`, with six decimals when they are not zero.
pub fn print(arena: Allocator, micros: Micros) Allocator.Error![]const u8 {
    const date = dateFromDays(@divFloor(micros, us_per_day));
    const in_day: u64 = @intCast(@mod(micros, us_per_day));
    const seconds = in_day / us_per_second;
    const fraction = in_day % us_per_second;
    var out: std.ArrayList(u8) = .empty;
    try out.print(arena, "{d:0>4}-{d:0>2}-{d:0>2}T{d:0>2}:{d:0>2}:{d:0>2}", .{
        date.year, date.month, date.day, seconds / 3600, seconds / 60 % 60, seconds % 60,
    });
    if (fraction != 0) try out.print(arena, ".{d:0>6}", .{fraction});
    try out.appendSlice(arena, "+00:00");
    return out.items;
}

/// Reads the `since` grammar: a date, a date and time, or a span before `now`
/// such as `24h`, `7d` or `2w`. Null if it is none of these.
pub fn parseSince(raw: []const u8, now: Micros) ?Micros {
    const trimmed = text.trim(raw);
    const result = parseSpan(trimmed, now) orelse parseDateTime(trimmed) orelse return null;
    return if (result >= first and result <= last) result else null;
}

fn parseSpan(span: []const u8, now: Micros) ?Micros {
    if (span.len < 2) return null;
    const hours: i64 = switch (span[span.len - 1]) {
        'h', 'H' => 1,
        'd', 'D' => 24,
        'w', 'W' => 24 * 7,
        else => return null,
    };
    const digits = span[0 .. span.len - 1];
    for (digits) |byte| if (!std.ascii.isDigit(byte)) return null;
    const amount = std.fmt.parseInt(i64, digits, 10) catch return null;
    const length = std.math.mul(i64, amount, hours * 3600 * us_per_second) catch return null;
    return std.math.sub(i64, now, length) catch null;
}

/// Reads fixed-width pieces off the front of a string.
const Reader = struct {
    rest: []const u8,

    fn number(reader: *Reader, width: usize) ?i64 {
        if (reader.rest.len < width) return null;
        var value: i64 = 0;
        for (reader.rest[0..width]) |byte| {
            if (!std.ascii.isDigit(byte)) return null;
            value = value * 10 + (byte - '0');
        }
        reader.rest = reader.rest[width..];
        return value;
    }

    /// Takes the next byte if it is one of `options`.
    fn take(reader: *Reader, options: []const u8) ?u8 {
        if (reader.rest.len == 0 or std.mem.findScalar(u8, options, reader.rest[0]) == null) return null;
        defer reader.rest = reader.rest[1..];
        return reader.rest[0];
    }

    fn numberUpTo(reader: *Reader, max: i64) ?i64 {
        const value = reader.number(2) orelse return null;
        return if (value <= max) value else null;
    }
};

fn parseDateTime(raw: []const u8) ?Micros {
    var reader: Reader = .{ .rest = raw };
    const year = reader.number(4) orelse return null;
    _ = reader.take("-") orelse return null;
    const month = reader.number(2) orelse return null;
    _ = reader.take("-") orelse return null;
    const day = reader.number(2) orelse return null;
    if (year < 1 or month < 1 or month > 12 or day < 1 or day > daysInMonth(year, month)) return null;
    const midnight = daysFromDate(year, month, day) * us_per_day;
    if (reader.rest.len == 0) return midnight;

    _ = reader.take("T ") orelse return null;
    var seconds = (reader.numberUpTo(23) orelse return null) * 3600;
    _ = reader.take(":") orelse return null;
    seconds += (reader.numberUpTo(59) orelse return null) * 60;
    var fraction: i64 = 0;
    if (reader.take(":") != null) {
        seconds += reader.numberUpTo(59) orelse return null;
        if (reader.take(".") != null) {
            if (reader.rest.len == 0 or !std.ascii.isDigit(reader.rest[0])) return null;
            // Digits past the microseconds are dropped.
            var unit: i64 = us_per_second / 10;
            while (reader.number(1)) |digit| : (unit = @divTrunc(unit, 10)) fraction += digit * unit;
        }
    }

    if (reader.take("+-")) |sign| {
        var offset = (reader.numberUpTo(23) orelse return null) * 3600;
        _ = reader.take(":") orelse return null;
        offset += (reader.numberUpTo(59) orelse return null) * 60;
        seconds += if (sign == '+') -offset else offset;
    } else _ = reader.take("Z");
    if (reader.rest.len != 0) return null;
    return midnight + seconds * us_per_second + fraction;
}

const Date = struct { year: u32, month: u32, day: u32 };

fn isLeap(year: i64) bool {
    return @mod(year, 4) == 0 and (@mod(year, 100) != 0 or @mod(year, 400) == 0);
}

fn daysInMonth(year: i64, month: i64) i64 {
    return switch (month) {
        2 => if (isLeap(year)) 29 else 28,
        4, 6, 9, 11 => 30,
        else => 31,
    };
}

/// Days since the Unix epoch in the Gregorian calendar. Counts years from
/// March, so that a leap day comes last: Howard Hinnant's `days_from_civil`.
fn daysFromDate(year: i64, month: i64, day: i64) i64 {
    const y = if (month <= 2) year - 1 else year;
    const era = @divFloor(y, 400);
    const year_of_era = y - era * 400;
    const day_of_year = @divFloor(153 * @mod(month + 9, 12) + 2, 5) + day - 1;
    const day_of_era = year_of_era * 365 + @divFloor(year_of_era, 4) - @divFloor(year_of_era, 100) + day_of_year;
    return era * 146097 + day_of_era - 719468;
}

/// The inverse of `daysFromDate`, for dates in the years 1 to 9999.
fn dateFromDays(days: i64) Date {
    const z = days + 719468;
    const era = @divFloor(z, 146097);
    const doe = z - era * 146097;
    const yoe = @divFloor(doe - @divFloor(doe, 1460) + @divFloor(doe, 36524) - @divFloor(doe, 146096), 365);
    const doy = doe - (365 * yoe + @divFloor(yoe, 4) - @divFloor(yoe, 100));
    const mp = @divFloor(5 * doy + 2, 153);
    const month = if (mp < 10) mp + 3 else mp - 9;
    return .{
        .year = @intCast(yoe + era * 400 + @intFromBool(month <= 2)),
        .month = @intCast(month),
        .day = @intCast(doy - @divFloor(153 * mp + 2, 5) + 1),
    };
}

const testing = std.testing;

fn expectSince(expected: ?[]const u8, raw: []const u8) !void {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const now = parseDateTime("2026-09-26T12:00:00").?;
    const since = parseSince(raw, now) orelse return testing.expectEqual(expected, null);
    try testing.expectEqualStrings(expected orelse return error.TestExpectedInvalid, try print(arena.allocator(), since));
}

test "since accepts dates, times and spans" {
    try expectSince("2026-09-20T00:00:00+00:00", "2026-09-20");
    try expectSince("2024-02-29T00:00:00+00:00", " 2024-02-29\n");
    try expectSince("2026-09-20T09:00:00+00:00", "2026-09-20T09:00:00Z");
    try expectSince("2026-09-20T09:00:00+00:00", "2026-09-20 09:00");
    try expectSince("2026-09-20T07:00:00+00:00", "2026-09-20T09:00:00+02:00");
    try expectSince("2026-09-20T01:30:00+00:00", "2026-09-19T20:00:00-05:30");
    try expectSince("2026-09-20T09:00:00.500000+00:00", "2026-09-20T09:00:00.5");
    try expectSince("2026-09-20T09:00:00.123456+00:00", "2026-09-20T09:00:00.1234567Z");
    try expectSince("2026-09-25T12:00:00+00:00", "24h");
    try expectSince("2026-09-19T12:00:00+00:00", "7D");
    try expectSince("2026-09-12T12:00:00+00:00", "2w");
    try expectSince("2026-09-26T12:00:00+00:00", "0d");
}

test "since refuses everything else" {
    for ([_][]const u8{
        "",                          "yesterday",                "5m",                  "h",
        "-1d",                       "1.5h",                     "2026-13-01",          "2026-02-29",
        "2026-9-1",                  "0000-01-01",               "2026-09-20T",         "2026-09-20T24:00:00",
        "2026-09-20T09:00:60",       "2026-09-20T09:00:00.",     "2026-09-20T09:00:0Z", "2026-09-20T09:00:00+24:00",
        "2026-09-20T09:00:00z",      "2026-09-20T09:00:00Z now", "99999999w",           "99999999999999999999d",
        "0001-01-01T00:00:00+02:00",
    }) |raw| try expectSince(null, raw);
}

test "dates survive a round trip" {
    var days = daysFromDate(1, 1, 1);
    while (days < daysFromDate(10000, 1, 1)) : (days += 97) {
        const date = dateFromDays(days);
        try testing.expectEqual(days, daysFromDate(date.year, date.month, date.day));
    }
    try testing.expectEqual(0, daysFromDate(1970, 1, 1));
    try testing.expectEqual(20716, daysFromDate(2026, 9, 20));
}

test "print rounds towards the past and shows microseconds only when needed" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    try testing.expectEqualStrings("1970-01-01T00:00:00+00:00", try print(arena.allocator(), fromNanos(999)));
    try testing.expectEqualStrings("1969-12-31T23:59:59.999999+00:00", try print(arena.allocator(), fromNanos(-1)));
}
