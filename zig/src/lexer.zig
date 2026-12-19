const std = @import("std");
const value = @import("value.zig");

pub const TokenType = enum {
    number,
    string,
    string_literal,
    operator,
};

pub const TokenData = union(TokenType) {
    number: struct {
        n: value.Number,
        from_base: u8 = 10,
    },
    string: []const u8,
    string_literal: []const u8,
    operator: []const u8,
};

pub const Token = struct {
    raw: []const u8,
    type: TokenType,
    data: TokenData,
    start: usize,
    end: usize,

    pub fn isAdjacent(self: Token, rhs: Token) bool {
        return self.end == rhs.start;
    }
};

pub const Lexer = struct {
    data: []const u8,
    cursor: usize = 0,
    allocator: std.mem.Allocator,

    const State = enum {
        reset,
        number,
        operator,
        number_base,
        number_exponent_sign,
        number_exponent,
        string,
        string_literal,
    };

    pub fn init(allocator: std.mem.Allocator, data: []const u8) Lexer {
        return .{ .allocator = allocator, .data = data };
    }

    pub fn next(self: *Lexer) !?Token {
        var state: State = .reset;
        var start_pos = self.cursor;
        var n: f64 = 0;
        var base: u8 = 10;
        var nfrac: u32 = 0;
        var exp_sign: i32 = 1;
        var exp_value: u32 = 0;
        var string_lit: std.ArrayList(u8) = .empty;
        defer string_lit.deinit(self.allocator);
        var string_literal_opener: u8 = 0;

        while (self.cursor < self.data.len) {
            const c = self.data[self.cursor];

            switch (state) {
                .reset => {
                    if (isDigit(c)) {
                        if (c == '0') {
                            state = .number_base;
                            self.cursor += 1;
                            continue;
                        }
                        state = .number;
                        continue;
                    }
                    if (isSpace(c)) {
                        start_pos += 1;
                        self.cursor += 1;
                        continue;
                    }
                    if (c == '"' or c == '\'') {
                        // glued to a number it is a prime mark
                        if (self.cursor > 0 and isDigit(self.data[self.cursor - 1])) {
                            self.cursor += 1;
                            return Token{
                                .raw = self.data[start_pos..self.cursor],
                                .type = .string,
                                .data = .{ .string = self.data[start_pos..self.cursor] },
                                .start = start_pos,
                                .end = self.cursor,
                            };
                        }
                        state = .string_literal;
                        string_literal_opener = c;
                        start_pos += 1;
                        self.cursor += 1;
                        continue;
                    }
                    if (isValidChar(c)) {
                        state = .string;
                        continue;
                    }
                    if (isFractionDelim(c) and self.cursor + 1 < self.data.len and isDigit(self.data[self.cursor + 1])) {
                        state = .number;
                        continue;
                    }
                    if (!isAlnum(c)) {
                        state = .operator;
                        continue;
                    }
                    self.cursor += 1;
                },
                .number_base => {
                    state = .number;
                    switch (toLower(c)) {
                        'x' => base = 16,
                        'b' => base = 2,
                        'o' => base = 8,
                        else => {
                            // Not a base prefix, treat '0' as a number and reprocess c
                            state = .number;
                            n = 0;
                            // fall through to number handling
                            if (isFractionDelim(c)) {
                                if (nfrac == 0) nfrac = 1;
                                self.cursor += 1;
                                continue;
                            }
                            if (c == '_') {
                                self.cursor += 1;
                                continue;
                            }
                            const pos = std.mem.indexOfScalar(u8, "0123456789abcdef", toLower(c)) orelse {
                                // Commit the '0' as a number token
                                return Token{
                                    .raw = self.data[start_pos..self.cursor],
                                    .type = .number,
                                    .data = .{ .number = .{ .n = value.Number.init(0), .from_base = 10 } },
                                    .start = start_pos,
                                    .end = self.cursor,
                                };
                            };
                            if (pos >= base) {
                                return Token{
                                    .raw = self.data[start_pos..self.cursor],
                                    .type = .number,
                                    .data = .{ .number = .{ .n = value.Number.init(0), .from_base = 10 } },
                                    .start = start_pos,
                                    .end = self.cursor,
                                };
                            }
                            n = n * @as(f64, @floatFromInt(base)) + @as(f64, @floatFromInt(pos));
                            self.cursor += 1;
                            continue;
                        },
                    }
                    self.cursor += 1;
                },
                .number => {
                    if (isFractionDelim(c)) {
                        if (base != 10) {
                            return self.tryCommit(state, start_pos, n, base, nfrac, exp_sign, exp_value, &string_lit);
                        }
                        if (nfrac == 0) nfrac = 1;
                        self.cursor += 1;
                        continue;
                    }
                    // Thousands separators: _ always, , when followed by a digit (no space)
                    if (c == '_' or (c == ',' and self.cursor + 1 < self.data.len and isDigit(self.data[self.cursor + 1]))) {
                        self.cursor += 1;
                        continue;
                    }
                    // 'e' or 'E' for exponent
                    if (base == 10 and (c == 'e' or c == 'E') and self.hasExponentDigits(self.cursor + 1)) {
                        state = .number_exponent_sign;
                        self.cursor += 1;
                        continue;
                    }
                    const pos = std.mem.indexOfScalar(u8, "0123456789abcdef", toLower(c)) orelse {
                        return self.tryCommit(state, start_pos, n, base, nfrac, exp_sign, exp_value, &string_lit);
                    };
                    if (pos >= base) {
                        return self.tryCommit(state, start_pos, n, base, nfrac, exp_sign, exp_value, &string_lit);
                    }
                    n = n * @as(f64, @floatFromInt(base)) + @as(f64, @floatFromInt(pos));
                    if (nfrac > 0) nfrac += 1;
                    self.cursor += 1;
                },
                .number_exponent_sign => {
                    state = .number_exponent;
                    if (c == '-') {
                        exp_sign = -1;
                        self.cursor += 1;
                        continue;
                    }
                    if (c == '+') {
                        self.cursor += 1;
                        continue;
                    }
                    // Not a sign, treat as start of exponent digits
                    if (!isDigit(c)) {
                        return self.tryCommit(state, start_pos, n, base, nfrac, exp_sign, exp_value, &string_lit);
                    }
                    exp_value = exp_value * 10 + @as(u32, c - '0');
                    self.cursor += 1;
                },
                .number_exponent => {
                    if (!isDigit(c)) {
                        return self.tryCommit(state, start_pos, n, base, nfrac, exp_sign, exp_value, &string_lit);
                    }
                    exp_value = exp_value * 10 + @as(u32, c - '0');
                    self.cursor += 1;
                },
                .operator => {
                    const is_standalone = switch (c) {
                        '(', ')', '-', '+', ',', '^', '/', '%', ';' => true,
                        else => false,
                    };
                    if (is_standalone) {
                        if (self.cursor - start_pos == 0) self.cursor += 1;
                        return self.tryCommit(state, start_pos, n, base, nfrac, exp_sign, exp_value, &string_lit);
                    }
                    if (isAlnum(c) or isSpace(c) or isValidChar(c) or c == '"' or c == '\'' or
                        (isFractionDelim(c) and self.cursor + 1 < self.data.len and isDigit(self.data[self.cursor + 1])))
                    {
                        return self.tryCommit(state, start_pos, n, base, nfrac, exp_sign, exp_value, &string_lit);
                    }
                    self.cursor += 1;
                },
                .string => {
                    if (isValidChar(c)) {
                        self.cursor += 1;
                        continue;
                    }
                    // digits end a word unless being called as a function
                    if (isDigit(c) and self.isCalled(self.cursor)) {
                        self.cursor += 1;
                        continue;
                    }
                    return self.tryCommit(state, start_pos, n, base, nfrac, exp_sign, exp_value, &string_lit);
                },
                .string_literal => {
                    if (c == string_literal_opener) {
                        const tok = try self.tryCommit(state, start_pos, n, base, nfrac, exp_sign, exp_value, &string_lit);
                        self.cursor += 1;
                        return tok;
                    }
                    if (c == '\\') {
                        self.cursor += 1;
                        if (self.cursor < self.data.len) {
                            try string_lit.append(self.allocator, self.data[self.cursor]);
                            self.cursor += 1;
                        }
                        // If backslash is last char, cursor is now at data.len, loop will exit
                        continue;
                    } else {
                        try string_lit.append(self.allocator, c);
                    }
                    self.cursor += 1;
                },
            }
        }

        return self.tryCommit(state, start_pos, n, base, nfrac, exp_sign, exp_value, &string_lit);
    }

    fn tryCommit(
        self: *Lexer,
        state: State,
        start_pos: usize,
        n: f64,
        base: u8,
        nfrac: u32,
        exp_sign: i32,
        exp_value: u32,
        string_lit: *std.ArrayList(u8),
    ) !?Token {
        const raw = self.data[start_pos..self.cursor];
        switch (state) {
            .number, .number_exponent_sign, .number_exponent, .number_base => {
                var val: f64 = undefined;
                if (base == 10) {
                    // Clean the raw string: remove thousands separators (_ and ,)
                    // then parse with std.fmt.parseFloat for correct rounding
                    var cleaned_buf: [256]u8 = undefined;
                    var cleaned_len: usize = 0;
                    for (raw) |c| {
                        if (c == '_' or c == ',') continue;
                        if (cleaned_len < cleaned_buf.len) {
                            cleaned_buf[cleaned_len] = c;
                            cleaned_len += 1;
                        }
                    }
                    val = std.fmt.parseFloat(f64, cleaned_buf[0..cleaned_len]) catch {
                        // Fallback to manual computation if parseFloat fails
                        const scale = exp_sign * @as(i32, @intCast(exp_value)) - @as(i32, @intCast(if (nfrac > 0) nfrac - 1 else 0));
                        val = n;
                        if (scale > 0) {
                            val *= std.math.pow(f64, 10.0, @floatFromInt(scale));
                        } else if (scale < 0) {
                            val /= std.math.pow(f64, 10.0, @floatFromInt(-scale));
                        }
                        return Token{
                            .raw = raw,
                            .type = .number,
                            .data = .{ .number = .{ .n = value.Number.init(val), .from_base = base } },
                            .start = start_pos,
                            .end = self.cursor,
                        };
                    };
                } else {
                    const scale = exp_sign * @as(i32, @intCast(exp_value)) - @as(i32, @intCast(if (nfrac > 0) nfrac - 1 else 0));
                    val = n;
                    if (scale > 0) {
                        val *= std.math.pow(f64, 10.0, @floatFromInt(scale));
                    } else if (scale < 0) {
                        val /= std.math.pow(f64, 10.0, @floatFromInt(-scale));
                    }
                }
                return Token{
                    .raw = raw,
                    .type = .number,
                    .data = .{ .number = .{ .n = value.Number.init(val), .from_base = base } },
                    .start = start_pos,
                    .end = self.cursor,
                };
            },
            .string => {
                return Token{
                    .raw = raw,
                    .type = .string,
                    .data = .{ .string = raw },
                    .start = start_pos,
                    .end = self.cursor,
                };
            },
            .string_literal => {
                const owned = try self.allocator.dupe(u8, string_lit.items);
                return Token{
                    .raw = raw,
                    .type = .string_literal,
                    .data = .{ .string_literal = owned },
                    .start = start_pos,
                    .end = self.cursor,
                };
            },
            .operator => {
                return Token{
                    .raw = raw,
                    .type = .operator,
                    .data = .{ .operator = raw },
                    .start = start_pos,
                    .end = self.cursor,
                };
            },
            .reset => return null,
        }
    }

    fn hasExponentDigits(self: *Lexer, pos: usize) bool {
        var p = pos;
        if (p < self.data.len and (self.data[p] == '+' or self.data[p] == '-')) p += 1;
        return p < self.data.len and isDigit(self.data[p]);
    }

    fn isCalled(self: *Lexer, pos: usize) bool {
        var p = pos;
        while (p < self.data.len and (isValidChar(self.data[p]) or isDigit(self.data[p]))) p += 1;
        while (p < self.data.len and isSpace(self.data[p])) p += 1;
        return p < self.data.len and self.data[p] == '(';
    }

    pub fn peek(self: *Lexer, n: usize) !?Token {
        if (self.cursor >= self.data.len) return null;
        const old = self.cursor;
        defer self.cursor = old;
        var tok: ?Token = null;
        var i: usize = 0;
        while (i <= n) : (i += 1) {
            tok = try self.next();
            if (tok == null) break;
        }
        return tok;
    }

    pub fn peekIf(self: *Lexer, token_type: TokenType) !?Token {
        if (try self.peek(0)) |tok| {
            if (tok.type == token_type) return tok;
        }
        return null;
    }

    pub fn isWordSequence(self: *Lexer, words: []const []const u8) !bool {
        const old = self.cursor;
        defer self.cursor = old;
        var i: usize = 0;
        while (try self.peekIf(.string)) |tok| {
            if (i == words.len) break;
            if (!std.mem.eql(u8, tok.raw, words[i])) break;
            i += 1;
            _ = try self.next();
        }
        return i == words.len;
    }
};

fn isDigit(c: u8) bool {
    return c >= '0' and c <= '9';
}

fn isSpace(c: u8) bool {
    return c == ' ' or c == '\t' or c == '\n' or c == '\r';
}

fn isAlnum(c: u8) bool {
    return isDigit(c) or (c >= 'a' and c <= 'z') or (c >= 'A' and c <= 'Z');
}

fn isAlpha(c: u8) bool {
    return (c >= 'a' and c <= 'z') or (c >= 'A' and c <= 'Z');
}

fn toLower(c: u8) u8 {
    if (c >= 'A' and c <= 'Z') return c + 32;
    return c;
}

fn isFractionDelim(c: u8) bool {
    return c == '.';
}

fn isValidChar(c: u8) bool {
    return isAlpha(c) or (c & 0x80) != 0 or c == '$';
}
