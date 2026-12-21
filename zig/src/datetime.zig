const std = @import("std");

/// Duration with calendar units (years, months) and wall-clock units (seconds, nanoseconds).
pub const Duration = struct {
    years: ?i32 = null,
    months: ?i32 = null,
    seconds: ?i64 = null,
    nanoseconds: ?i64 = null,

    pub fn init() Duration {
        return .{};
    }

    pub fn fromSeconds(s: i64) Duration {
        return .{ .seconds = s };
    }

    pub fn fromNanoseconds(ns: i64) Duration {
        return .{ .nanoseconds = ns };
    }

    pub fn fromYears(y: i32) Duration {
        return .{ .years = y };
    }

    pub fn fromMonths(m: i32) Duration {
        return .{ .months = m };
    }

    pub fn isZero(self: Duration) bool {
        return (self.years orelse 0) == 0 and
            (self.months orelse 0) == 0 and
            (self.seconds orelse 0) == 0 and
            (self.nanoseconds orelse 0) == 0;
    }

    /// Normalize: ensure nanoseconds is within one second and shares sign with seconds.
    pub fn normalised(self: Duration) Duration {
        const per_second: i64 = 1_000_000_000;
        var s = self.seconds orelse 0;
        var ns = self.nanoseconds orelse 0;

        s += @divTrunc(ns, per_second);
        ns = @rem(ns, per_second);

        if (s > 0 and ns < 0) {
            s -= 1;
            ns += per_second;
        }
        if (s < 0 and ns > 0) {
            s += 1;
            ns -= per_second;
        }

        var result = self;
        result.seconds = s;
        result.nanoseconds = ns;
        return result;
    }

    /// Total seconds (approximate, treating years=365.25 days, months=30.44 days).
    pub fn totalSeconds(self: Duration) f64 {
        const years: f64 = @floatFromInt(self.years orelse 0);
        const months: f64 = @floatFromInt(self.months orelse 0);
        const secs: f64 = @floatFromInt(self.seconds orelse 0);
        const ns: f64 = @floatFromInt(self.nanoseconds orelse 0);

        // Average month = 30.436875 days, average year = 365.2425 days
        const avg_month_seconds: f64 = 30.436875 * 86400.0;
        const avg_year_seconds: f64 = 365.2425 * 86400.0;

        return years * avg_year_seconds + months * avg_month_seconds + secs + ns / 1e9;
    }

    pub fn add(self: Duration, rhs: Duration) Duration {
        var result = Duration{};
        result.years = (self.years orelse 0) + (rhs.years orelse 0);
        result.months = (self.months orelse 0) + (rhs.months orelse 0);
        result.seconds = (self.seconds orelse 0) + (rhs.seconds orelse 0);
        result.nanoseconds = (self.nanoseconds orelse 0) + (rhs.nanoseconds orelse 0);
        return result.normalised();
    }

    pub fn sub(self: Duration, rhs: Duration) Duration {
        var result = Duration{};
        result.years = (self.years orelse 0) - (rhs.years orelse 0);
        result.months = (self.months orelse 0) - (rhs.months orelse 0);
        result.seconds = (self.seconds orelse 0) - (rhs.seconds orelse 0);
        result.nanoseconds = (self.nanoseconds orelse 0) - (rhs.nanoseconds orelse 0);
        return result.normalised();
    }

    pub fn scale(self: Duration, factor: f64) Duration {
        var result = Duration{};
        if (self.years) |y| result.years = @intFromFloat(@as(f64, @floatFromInt(y)) * factor);
        if (self.months) |m| result.months = @intFromFloat(@as(f64, @floatFromInt(m)) * factor);
        if (self.seconds) |s| result.seconds = @intFromFloat(@as(f64, @floatFromInt(s)) * factor);
        if (self.nanoseconds) |ns| result.nanoseconds = @intFromFloat(@as(f64, @floatFromInt(ns)) * factor);
        return result.normalised();
    }

    pub fn toString(self: Duration, allocator: std.mem.Allocator) ![]u8 {
        var parts = std.ArrayList([]const u8).empty;
        defer {
            for (parts.items) |s| allocator.free(s);
            parts.deinit(allocator);
        }

        const n = self.normalised();

        if (n.years) |y| {
            if (y != 0) try parts.append(allocator, try std.fmt.allocPrint(allocator, "{d} yr{s}", .{ y, if (@abs(y) == 1) "" else "s" }));
        }
        if (n.months) |m| {
            if (m != 0) try parts.append(allocator, try std.fmt.allocPrint(allocator, "{d} month{s}", .{ m, if (@abs(m) == 1) "" else "s" }));
        }
        if (n.seconds) |s| {
            if (s != 0) {
                const abs_s = @abs(s);
                if (abs_s >= 86400 and abs_s % 86400 == 0) {
                    const days = @divTrunc(abs_s, 86400);
                    const sign = if (s < 0) "-" else "";
                    try parts.append(allocator, try std.fmt.allocPrint(allocator, "{s}{d} day{s}", .{ sign, days, if (days == 1) "" else "s" }));
                } else if (abs_s >= 3600 and abs_s % 3600 == 0) {
                    const hours = @divTrunc(abs_s, 3600);
                    const sign = if (s < 0) "-" else "";
                    try parts.append(allocator, try std.fmt.allocPrint(allocator, "{s}{d} hr{s}", .{ sign, hours, if (hours == 1) "" else "s" }));
                } else if (abs_s >= 60 and abs_s % 60 == 0) {
                    const mins = @divTrunc(abs_s, 60);
                    const sign = if (s < 0) "-" else "";
                    try parts.append(allocator, try std.fmt.allocPrint(allocator, "{s}{d} min{s}", .{ sign, mins, if (mins == 1) "" else "s" }));
                } else {
                    try parts.append(allocator, try std.fmt.allocPrint(allocator, "{d} sec{s}", .{ s, if (@abs(s) == 1) "" else "s" }));
                }
            }
        }
        if (n.nanoseconds) |ns| {
            if (ns != 0) try parts.append(allocator, try std.fmt.allocPrint(allocator, "{d} ns", .{ns}));
        }

        if (parts.items.len == 0) return allocator.dupe(u8, "0 sec");

        var result = std.ArrayList(u8).empty;
        defer result.deinit(allocator);
        for (parts.items, 0..) |part, i| {
            if (i > 0) try result.appendSlice(allocator, " ");
            try result.appendSlice(allocator, part);
        }
        return result.toOwnedSlice(allocator);
    }
};

pub const DateTimePrecision = enum {
    datetime,
    time,
    date,
    month,
    year,
};

/// A date-time value. Stores a unix timestamp (seconds since epoch) plus
/// optional timezone info and display precision.
pub const DateTime = struct {
    /// Seconds since Unix epoch (UTC).
    timestamp: i64,
    /// Nanosecond component (0-999999999).
    nanosecond: u32 = 0,
    /// Timezone offset in seconds from UTC. Null means UTC.
    utc_offset_seconds: ?i32 = null,
    /// Timezone name (e.g. "America/New_York"). Null means UTC/fixed offset.
    timezone_name: ?[]const u8 = null,
    precision: DateTimePrecision = .datetime,

    pub fn init(timestamp: i64) DateTime {
        return .{ .timestamp = timestamp };
    }

    pub fn fromUnixSeconds(seconds: i64) DateTime {
        return .{ .timestamp = seconds };
    }

    pub fn now() DateTime {
        return .{ .timestamp = std.time.timestamp() };
    }

    pub fn addDuration(self: DateTime, duration: Duration) DateTime {
        // For calendar units (years, months), we need to do calendar arithmetic.
        // For now, approximate using average lengths.
        var result = self;

        const total_secs = duration.totalSeconds();
        result.timestamp += @intFromFloat(total_secs);

        if (duration.nanoseconds) |ns| {
            result.nanosecond += @intCast(@abs(ns) % 1_000_000_000);
            if (result.nanosecond >= 1_000_000_000) {
                result.nanosecond -= 1_000_000_000;
                result.timestamp += 1;
            }
        }

        return result;
    }

    pub fn subDuration(self: DateTime, duration: Duration) DateTime {
        var neg = duration;
        if (neg.years) |y| neg.years = -y;
        if (neg.months) |m| neg.months = -m;
        if (neg.seconds) |s| neg.seconds = -s;
        if (neg.nanoseconds) |ns| neg.nanoseconds = -ns;
        return self.addDuration(neg);
    }

    pub fn diff(self: DateTime, other: DateTime) Duration {
        const delta = self.timestamp - other.timestamp;
        return Duration.fromSeconds(delta);
    }

    pub fn eql(self: DateTime, other: DateTime) bool {
        return self.timestamp == other.timestamp and self.nanosecond == other.nanosecond;
    }

    pub fn lessThan(self: DateTime, other: DateTime) bool {
        if (self.timestamp != other.timestamp) return self.timestamp < other.timestamp;
        return self.nanosecond < other.nanosecond;
    }

    /// Render as ISO 8601 / RFC 3339 string.
    pub fn toRFC3339(self: DateTime, allocator: std.mem.Allocator) ![]u8 {
        const epoch_seconds = self.timestamp;
        const days = @divFloor(epoch_seconds, 86400);
        const secs_of_day = epoch_seconds - days * 86400;

        const civil = daysToCivil(days);
        const hour: u8 = @intCast(@divTrunc(secs_of_day, 3600));
        const minute: u8 = @intCast(@divTrunc(@rem(secs_of_day, 3600), 60));
        const second: u8 = @intCast(@rem(secs_of_day, 60));

        var offset_str: []const u8 = "Z";
        var offset_buf: [16]u8 = undefined;
        if (self.utc_offset_seconds) |offset| {
            if (offset != 0) {
                const sign: u8 = if (offset < 0) '-' else '+';
                const abs_offset = @abs(offset);
                const oh = @divTrunc(abs_offset, 3600);
                const om = @divTrunc(abs_offset % 3600, 60);
                offset_str = std.fmt.bufPrint(&offset_buf, "{c}{d:0>2}:{d:0>2}", .{ sign, oh, om }) catch "Z";
            }
        }

        if (self.nanosecond > 0) {
            return std.fmt.allocPrint(allocator, "{d:0>4}-{d:0>2}-{d:0>2}T{d:0>2}:{d:0>2}:{d:0>2}.{d:0>9}{s}", .{
                @as(u32, @intCast(civil.year)), civil.month, civil.day, hour, minute, second, self.nanosecond, offset_str,
            });
        }

        return std.fmt.allocPrint(allocator, "{d:0>4}-{d:0>2}-{d:0>2}T{d:0>2}:{d:0>2}:{d:0>2}{s}", .{
            @as(u32, @intCast(civil.year)), civil.month, civil.day, hour, minute, second, offset_str,
        });
    }

    /// Display format: YYYY-MM-DD HH:MM:SS (TimezoneName)
    pub fn toDisplayString(self: DateTime, allocator: std.mem.Allocator) ![]u8 {
        const epoch_seconds = self.timestamp;
        const days = @divFloor(epoch_seconds, 86400);
        const secs_of_day = epoch_seconds - days * 86400;

        const civil = daysToCivil(days);
        const hour: u8 = @intCast(@divTrunc(secs_of_day, 3600));
        const minute: u8 = @intCast(@divTrunc(@rem(secs_of_day, 3600), 60));
        const second: u8 = @intCast(@rem(secs_of_day, 60));

        var tz_name_buf: [64]u8 = undefined;
        var tz_name: []const u8 = "Etc/UTC";
        if (self.timezone_name) |name| {
            tz_name = name;
        } else if (self.utc_offset_seconds) |offset| {
            if (offset == 0) {
                tz_name = "Etc/UTC";
            } else {
                const sign: u8 = if (offset < 0) '-' else '+';
                const abs_offset = @abs(offset);
                const oh = @divTrunc(abs_offset, 3600);
                const om = @divTrunc(abs_offset % 3600, 60);
                if (om == 0) {
                    tz_name = std.fmt.bufPrint(&tz_name_buf, "Etc/UTC{c}{d}", .{ sign, oh }) catch "Etc/UTC";
                } else {
                    tz_name = std.fmt.bufPrint(&tz_name_buf, "Etc/UTC{c}{d}:{d:0>2}", .{ sign, oh, om }) catch "Etc/UTC";
                }
            }
        }

        const year_u32: u32 = if (civil.year < 0) 0 else @intCast(civil.year);
        return std.fmt.allocPrint(allocator, "{d:0>4}-{d:0>2}-{d:0>2} {d:0>2}:{d:0>2}:{d:0>2} ({s})", .{
            year_u32, civil.month, civil.day, hour, minute, second, tz_name,
        });
    }

    /// Parse an ISO 8601 / RFC 3339 date-time string.
    pub fn parse(allocator: std.mem.Allocator, str: []const u8) !DateTime {
        _ = allocator;
        // Simple parser for YYYY-MM-DDTHH:MM:SS[Z|±HH:MM]
        // Also accepts YYYY-MM-DD
        if (str.len < 10) return error.InvalidDateTime;

        const year = try std.fmt.parseInt(i32, str[0..4], 10);
        if (str[4] != '-') return error.InvalidDateTime;
        const month = try std.fmt.parseInt(u8, str[5..7], 10);
        if (str[7] != '-') return error.InvalidDateTime;
        const day = try std.fmt.parseInt(u8, str[8..10], 10);

        var hour: u8 = 0;
        var minute: u8 = 0;
        var second: u8 = 0;
        var nanosecond: u32 = 0;
        var utc_offset: ?i32 = null;

        if (str.len > 10) {
            if (str[10] != 'T' and str[10] != ' ') return error.InvalidDateTime;
            if (str.len < 19) return error.InvalidDateTime;
            hour = try std.fmt.parseInt(u8, str[11..13], 10);
            if (str[13] != ':') return error.InvalidDateTime;
            minute = try std.fmt.parseInt(u8, str[14..16], 10);
            if (str[16] != ':') return error.InvalidDateTime;
            second = try std.fmt.parseInt(u8, str[17..19], 10);

            var idx: usize = 19;
            // Fractional seconds
            if (idx < str.len and str[idx] == '.') {
                idx += 1;
                var frac: u32 = 0;
                var digits: u8 = 0;
                while (idx < str.len and std.ascii.isDigit(str[idx]) and digits < 9) : (idx += 1) {
                    frac = frac * 10 + (str[idx] - '0');
                    digits += 1;
                }
                // Pad to 9 digits
                while (digits < 9) : (digits += 1) frac *= 10;
                nanosecond = frac;
            }

            // Timezone
            if (idx < str.len) {
                if (str[idx] == 'Z') {
                    utc_offset = 0;
                } else if (str[idx] == '+' or str[idx] == '-') {
                    const sign: i32 = if (str[idx] == '-') -1 else 1;
                    idx += 1;
                    if (idx + 5 > str.len) return error.InvalidDateTime;
                    const oh = try std.fmt.parseInt(i32, str[idx .. idx + 2], 10);
                    idx += 2;
                    if (str[idx] == ':') idx += 1;
                    if (idx + 2 > str.len) return error.InvalidDateTime;
                    const om = try std.fmt.parseInt(i32, str[idx .. idx + 2], 10);
                    utc_offset = sign * (oh * 3600 + om * 60);
                }
            }
        }

        const days = civilToDays(year, month, day);
        const secs_of_day = @as(i64, hour) * 3600 + @as(i64, minute) * 60 + second;
        var timestamp = days * 86400 + secs_of_day;

        // Apply timezone offset
        if (utc_offset) |off| {
            timestamp -= off;
        }

        return .{
            .timestamp = timestamp,
            .nanosecond = nanosecond,
            .utc_offset_seconds = utc_offset,
        };
    }
};

pub const CivilDate = struct {
    year: i32,
    month: u8,
    day: u8,
};

/// Days from civil date (Howard Hinnant's algorithm).
pub fn civilToDays(year: i32, month: u8, day: u8) i64 {
    var y: i64 = year;
    const m: i64 = month;
    const d: i64 = day;

    y -= if (m <= 2) 1 else 0;
    const era = @divFloor(y, 400);
    const yoe = y - era * 400; // [0, 399]
    const mp = m + (if (m > 2) @as(i64, -3) else 9); // [0, 11]
    const doy = @divTrunc(153 * mp + 2, 5) + d - 1; // [0, 365]
    const doe = yoe * 365 + @divTrunc(yoe, 4) - @divTrunc(yoe, 100) + doy; // [0, 146096]
    return era * 146097 + doe - 719468;
}

/// Civil date from days since epoch (Howard Hinnant's algorithm).
pub fn daysToCivil(days: i64) CivilDate {
    const z = days + 719468;
    const era = @divFloor(z, 146097);
    const doe = z - era * 146097; // [0, 146096]
    const yoe = @divTrunc(doe - @divTrunc(doe, 1460) + @divTrunc(doe, 36524) - @divTrunc(doe, 146096), 365); // [0, 399]
    var y = yoe + era * 400;
    const doy = doe - (365 * yoe + @divTrunc(yoe, 4) - @divTrunc(yoe, 100)); // [0, 365]
    const mp = @divTrunc(5 * doy + 2, 153); // [0, 11]
    const d = doy - @divTrunc(153 * mp + 2, 5) + 1; // [1, 31]
    const m = mp + (if (mp < 10) @as(i64, 3) else -9); // [1, 12]
    y += if (m <= 2) 1 else 0;
    // Clamp to i32 range to avoid @intCast panic
    const year_i32: i32 = if (y > std.math.maxInt(i32)) std.math.maxInt(i32) else if (y < std.math.minInt(i32)) std.math.minInt(i32) else @intCast(y);
    return .{ .year = year_i32, .month = @intCast(m), .day = @intCast(d) };
}

// Tests
test "duration basic" {
    const d = Duration.fromSeconds(90);
    try std.testing.expectEqual(@as(i64, 90), d.seconds.?);
}

test "duration normalise" {
    const d = Duration{ .seconds = 1, .nanoseconds = -500_000_000 };
    const n = d.normalised();
    try std.testing.expectEqual(@as(i64, 0), n.seconds.?);
    try std.testing.expectEqual(@as(i64, 500_000_000), n.nanoseconds.?);
}

test "duration add" {
    const a = Duration.fromSeconds(30);
    const b = Duration.fromSeconds(45);
    const c = a.add(b);
    try std.testing.expectEqual(@as(i64, 75), c.seconds.?);
}

test "datetime parse ISO" {
    const dt = try DateTime.parse(std.testing.allocator, "2024-01-15T10:30:00Z");
    try std.testing.expectEqual(@as(i64, 1705314600), dt.timestamp);
}

test "datetime parse date only" {
    const dt = try DateTime.parse(std.testing.allocator, "2024-01-15");
    try std.testing.expectEqual(@as(i64, 1705276800), dt.timestamp);
}

test "datetime to RFC3339" {
    const allocator = std.testing.allocator;
    const dt = DateTime.fromUnixSeconds(1705314600);
    const str = try dt.toRFC3339(allocator);
    defer allocator.free(str);
    try std.testing.expectEqualStrings("2024-01-15T10:30:00Z", str);
}

test "datetime add duration" {
    const dt = DateTime.fromUnixSeconds(1705314600); // 2024-01-15T10:30:00Z
    const dur = Duration.fromSeconds(3600); // +1 hour
    const result = dt.addDuration(dur);
    try std.testing.expectEqual(@as(i64, 1705318200), result.timestamp);
}
