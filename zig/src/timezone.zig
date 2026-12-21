const std = @import("std");
const datetime_mod = @import("datetime.zig");

pub const Timezone = struct {
    /// IANA timezone name, e.g. "America/New_York"
    name: []const u8,
    /// Transition rules: list of (timestamp, utc_offset_seconds, is_dst)
    transitions: []const Transition,
    /// The fixed offset if this is a fixed-offset zone (no transitions)
    fixed_offset: ?i32 = null,

    pub const Transition = struct {
        timestamp: i64,
        utc_offset: i32,
        is_dst: bool,
        abbreviation: []const u8,
    };

    /// Get the UTC offset for a given timestamp.
    pub fn offsetAt(self: Timezone, timestamp: i64) i32 {
        if (self.fixed_offset) |offset| return offset;
        if (self.transitions.len == 0) return 0;

        // Binary search for the last transition before or at timestamp
        var lo: usize = 0;
        var hi: usize = self.transitions.len;
        while (lo < hi) {
            const mid = (lo + hi) / 2;
            if (self.transitions[mid].timestamp <= timestamp) {
                lo = mid + 1;
            } else {
                hi = mid;
            }
        }
        if (lo == 0) {
            // Before the first transition, use the first transition's offset
            return self.transitions[0].utc_offset;
        }
        return self.transitions[lo - 1].utc_offset;
    }

    /// Get the abbreviation for a given timestamp.
    pub fn abbreviationAt(self: Timezone, timestamp: i64) []const u8 {
        if (self.transitions.len == 0) return self.name;

        var lo: usize = 0;
        var hi: usize = self.transitions.len;
        while (lo < hi) {
            const mid = (lo + hi) / 2;
            if (self.transitions[mid].timestamp <= timestamp) {
                lo = mid + 1;
            } else {
                hi = mid;
            }
        }
        if (lo == 0) return self.transitions[0].abbreviation;
        return self.transitions[lo - 1].abbreviation;
    }

    /// Convert a UTC timestamp to local time in this timezone.
    pub fn toLocal(self: Timezone, utc_timestamp: i64) i64 {
        return utc_timestamp + self.offsetAt(utc_timestamp);
    }

    /// Convert a local time to UTC timestamp in this timezone.
    /// Handles ambiguous times (during DST fall-back) by picking the first occurrence.
    pub fn toUtc(self: Timezone, local_timestamp: i64) i64 {
        // Find the offset that makes local_timestamp correspond to a valid UTC time
        // Try each transition period
        for (self.transitions) |t| {
            const candidate = local_timestamp - t.utc_offset;
            // Check if this candidate falls in the period where this offset was active
            const next_idx = blk: {
                for (self.transitions, 0..) |other, i| {
                    if (other.timestamp == t.timestamp) {
                        if (i + 1 < self.transitions.len) break :blk self.transitions[i + 1].timestamp;
                        break :blk std.math.maxInt(i64);
                    }
                }
                break :blk std.math.maxInt(i64);
            };
            if (candidate >= t.timestamp and candidate < next_idx) {
                return candidate;
            }
        }
        // Fallback: use the offset at the local time interpreted as UTC
        return local_timestamp - self.offsetAt(local_timestamp);
    }
};

/// Parse a TZif file (RFC 8536) from a byte slice.
pub fn parseTzif(allocator: std.mem.Allocator, data: []const u8, name: []const u8) !Timezone {
    if (data.len < 44) return error.InvalidTzif;
    if (!std.mem.eql(u8, data[0..4], "TZif")) return error.InvalidTzif;

    var pos: usize = 4;
    // Version
    const version = data[pos];
    pos += 1;
    pos += 15; // reserved

    // Read counts (big-endian)
    const isutcnt = readBe32(data[pos..][0..4]);
    pos += 4;
    const isstdcnt = readBe32(data[pos..][0..4]);
    pos += 4;
    const leapcnt = readBe32(data[pos..][0..4]);
    pos += 4;
    const timecnt = readBe32(data[pos..][0..4]);
    pos += 4;
    const typecnt = readBe32(data[pos..][0..4]);
    pos += 4;
    const charcnt = readBe32(data[pos..][0..4]);
    pos += 4;

    if (version == '2' or version == '3' or version == '4') {
        // Skip the v1 data block, read v2 header
        const v1_size = timecnt * 5 + typecnt * 6 + charcnt + leapcnt * 8 + isstdcnt + isutcnt;
        pos += v1_size;

        // Read v2 header
        if (pos + 44 > data.len) return error.InvalidTzif;
        pos += 20; // magic + version + reserved
        // v2 header count order: isutcnt, isstdcnt, leapcnt, timecnt, typecnt, charcnt
        const v2_isutcnt = readBe32(data[pos..][0..4]);
        pos += 4;
        const v2_isstdcnt = readBe32(data[pos..][0..4]);
        pos += 4;
        const v2_leapcnt = readBe32(data[pos..][0..4]);
        pos += 4;
        const v2_timecnt = readBe32(data[pos..][0..4]);
        pos += 4;
        const v2_typecnt = readBe32(data[pos..][0..4]);
        pos += 4;
        const v2_charcnt = readBe32(data[pos..][0..4]);
        pos += 4;

        // Use v2 counts
        return parseTzifBody(allocator, data, pos, v2_timecnt, v2_typecnt, v2_charcnt, v2_leapcnt, v2_isstdcnt, v2_isutcnt, name, true);
    }

    return parseTzifBody(allocator, data, pos, timecnt, typecnt, charcnt, leapcnt, isstdcnt, isutcnt, name, false);
}

fn parseTzifBody(
    allocator: std.mem.Allocator,
    data: []const u8,
    start_pos: usize,
    timecnt: u32,
    typecnt: u32,
    charcnt: u32,
    leapcnt: u32,
    isstdcnt: u32,
    isutcnt: u32,
    name: []const u8,
    is_64bit: bool,
) !Timezone {
    _ = leapcnt;
    _ = isstdcnt;
    _ = isutcnt;

    var pos = start_pos;

    // Read transition times
    const transitions = try allocator.alloc(i64, timecnt);
    defer allocator.free(transitions);
    for (0..timecnt) |i| {
        if (is_64bit) {
            transitions[i] = readBe64(data[pos..][0..8]);
            pos += 8;
        } else {
            transitions[i] = readBe32(data[pos..][0..4]);
            pos += 4;
        }
    }

    // Read transition type indices
    const type_indices = try allocator.alloc(u8, timecnt);
    defer allocator.free(type_indices);
    for (0..timecnt) |i| {
        type_indices[i] = data[pos];
        pos += 1;
    }

    // Read ttinfo structs
    const TTInfo = struct {
        utc_offset: i32,
        is_dst: bool,
        abbr_index: u8,
    };
    const ttinfos = try allocator.alloc(TTInfo, typecnt);
    defer allocator.free(ttinfos);
    for (0..typecnt) |i| {
        const offset = readBe32(data[pos..][0..4]);
        pos += 4;
        const is_dst = data[pos] != 0;
        pos += 1;
        const abbr_index = data[pos];
        pos += 1;
        ttinfos[i] = .{ .utc_offset = @bitCast(offset), .is_dst = is_dst, .abbr_index = abbr_index };
    }

    // Read abbreviations
    const abbrevs = data[pos .. pos + charcnt];
    pos += charcnt;

    // Build transitions list
    var transition_list = std.ArrayList(Timezone.Transition).empty;
    defer transition_list.deinit(allocator);

    for (0..timecnt) |i| {
        const type_idx = type_indices[i];
        if (type_idx >= typecnt) return error.InvalidTzif;
        const info = ttinfos[type_idx];
        const abbr_start = info.abbr_index;
        var abbr_end = abbr_start;
        while (abbr_end < abbrevs.len and abbrevs[abbr_end] != 0) abbr_end += 1;
        const abbr = abbrevs[abbr_start..abbr_end];

        try transition_list.append(allocator, .{
            .timestamp = transitions[i],
            .utc_offset = info.utc_offset,
            .is_dst = info.is_dst,
            .abbreviation = abbr,
        });
    }

    // If no transitions, use the first ttinfo as fixed offset
    if (transition_list.items.len == 0 and typecnt > 0) {
        return Timezone{
            .name = try allocator.dupe(u8, name),
            .transitions = &.{},
            .fixed_offset = ttinfos[0].utc_offset,
        };
    }

    return Timezone{
        .name = try allocator.dupe(u8, name),
        .transitions = try transition_list.toOwnedSlice(allocator),
    };
}

fn readBe32(data: []const u8) u32 {
    return (@as(u32, data[0]) << 24) |
        (@as(u32, data[1]) << 16) |
        (@as(u32, data[2]) << 8) |
        @as(u32, data[3]);
}

fn readBe64(data: []const u8) i64 {
    const hi = readBe32(data[0..4]);
    const lo = readBe32(data[4..8]);
    return @bitCast((@as(u64, hi) << 32) | lo);
}

/// Load a timezone from the system zoneinfo directory.
pub fn loadFromSystem(allocator: std.mem.Allocator, name: []const u8) !Timezone {
    const path = try std.fmt.allocPrint(allocator, "/usr/share/zoneinfo/{s}", .{name});
    defer allocator.free(path);

    const file = std.fs.cwd().openFile(path, .{}) catch return error.TimezoneNotFound;
    defer file.close();

    const data = try file.readToEndAlloc(allocator, 1024 * 1024);
    defer allocator.free(data);

    return parseTzif(allocator, data, name);
}

/// Well-known timezone aliases.
pub const custom_links = [_]struct { name: []const u8, target: []const u8 }{
    .{ .name = "nyc", .target = "America/New_York" },
    .{ .name = "ny", .target = "America/New_York" },
    .{ .name = "dc", .target = "America/New_York" },
    .{ .name = "ldn", .target = "Europe/London" },
    .{ .name = "sf", .target = "America/Los_Angeles" },
    .{ .name = "PST", .target = "America/Los_Angeles" },
    .{ .name = "PDT", .target = "America/Los_Angeles" },
    .{ .name = "PT", .target = "America/Los_Angeles" },
    .{ .name = "MST", .target = "America/Denver" },
    .{ .name = "MDT", .target = "America/Denver" },
    .{ .name = "MT", .target = "America/Denver" },
    .{ .name = "CST", .target = "America/Chicago" },
    .{ .name = "CDT", .target = "America/Chicago" },
    .{ .name = "CT", .target = "America/Chicago" },
    .{ .name = "EST", .target = "America/New_York" },
    .{ .name = "EDT", .target = "America/New_York" },
    .{ .name = "ET", .target = "America/New_York" },
    .{ .name = "BST", .target = "Europe/London" },
    .{ .name = "CET", .target = "Europe/Paris" },
    .{ .name = "CEST", .target = "Europe/Paris" },
    .{ .name = "EET", .target = "Europe/Athens" },
    .{ .name = "EEST", .target = "Europe/Athens" },
    .{ .name = "MSK", .target = "Europe/Moscow" },
    .{ .name = "IST", .target = "Asia/Kolkata" },
    .{ .name = "HKT", .target = "Asia/Hong_Kong" },
    .{ .name = "KST", .target = "Asia/Seoul" },
    .{ .name = "JST", .target = "Asia/Tokyo" },
    .{ .name = "AEST", .target = "Australia/Sydney" },
    .{ .name = "AEDT", .target = "Australia/Sydney" },
};

/// Resolve a timezone name or alias to a loaded Timezone.
pub fn resolve(allocator: std.mem.Allocator, query: []const u8) !Timezone {
    // Check custom links (case-insensitive)
    for (custom_links) |link| {
        if (std.ascii.eqlIgnoreCase(link.name, query)) {
            return loadFromSystem(allocator, link.target);
        }
    }

    // Try as-is (IANA name)
    if (loadFromSystem(allocator, query)) |tz| return tz else |_| {}

    // Try with spaces replaced by underscores
    const underscored = try allocator.dupe(u8, query);
    defer allocator.free(underscored);
    for (underscored) |*c| {
        if (c.* == ' ') c.* = '_';
    }
    if (loadFromSystem(allocator, underscored)) |tz| return tz else |_| {}

    // General approach: try common IANA region prefixes with title-cased query
    const regions = [_][]const u8{
        "America/", "Europe/", "Asia/", "Africa/", "Australia/", "Pacific/",
        "Atlantic/", "Indian/", "Antarctica/", "Arctic/",
    };
    // Title-case the query: "tokyo" → "Tokyo", "new york" → "New_York"
    const titled = try allocator.dupe(u8, underscored);
    defer allocator.free(titled);
    var capitalize_next = true;
    for (titled) |*c| {
        if (c.* == '_') {
            capitalize_next = true;
        } else if (capitalize_next) {
            c.* = std.ascii.toUpper(c.*);
            capitalize_next = false;
        }
    }
    for (regions) |region| {
        const candidate = try std.fmt.allocPrint(allocator, "{s}{s}", .{ region, titled });
        defer allocator.free(candidate);
        if (loadFromSystem(allocator, candidate)) |tz| return tz else |_| {}
    }

    return error.TimezoneNotFound;
}

// Tests
test "parse TZif and get offset" {
    const allocator = std.testing.allocator;

    // Load UTC (should have zero offset)
    const tz = try loadFromSystem(allocator, "UTC");
    defer allocator.free(tz.transitions);
    defer allocator.free(tz.name);

    try std.testing.expectEqual(@as(i32, 0), tz.offsetAt(0));
    try std.testing.expectEqual(@as(i32, 0), tz.offsetAt(1705314600));
}

test "custom links resolution" {
    const allocator = std.testing.allocator;

    // "nyc" should resolve to America/New_York
    const tz = resolve(allocator, "nyc") catch |err| {
        // May fail if zoneinfo not available; that's ok for this test
        if (err == error.TimezoneNotFound) return;
        return err;
    };
    defer allocator.free(tz.transitions);
    defer allocator.free(tz.name);

    try std.testing.expectEqualStrings("America/New_York", tz.name);
}
