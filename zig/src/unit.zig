const std = @import("std");

pub const Dimension = struct {
    length: i8 = 0,
    mass: i8 = 0,
    time: i8 = 0,
    currency: i8 = 0,
    data: i8 = 0,
    temperature: i8 = 0,
    angle: i8 = 0,

    pub fn eql(self: Dimension, other: Dimension) bool {
        return self.length == other.length and
            self.mass == other.mass and
            self.time == other.time and
            self.currency == other.currency and
            self.data == other.data and
            self.temperature == other.temperature and
            self.angle == other.angle;
    }

    pub fn isEmpty(self: Dimension) bool {
        return self.eql(.{});
    }
};

pub const dimensions = struct {
    pub const LENGTH = "length";
    pub const MASS = "mass";
    pub const DURATION = "duration";
    pub const TEMPERATURE = "temperature";
    pub const DATA = "data";
    pub const VOLUME = "volume";
    pub const AREA = "area";
    pub const SPEED = "speed";
    pub const FORCE = "force";
    pub const PRESSURE = "pressure";
    pub const ENERGY = "energy";
    pub const POWER = "power";
    pub const FREQUENCY = "frequency";
    pub const CURRENCY = "currency";
    pub const ANGLE = "angle";
};

pub const Composition = enum(u8) {
    free,
    rate_only,
};

pub const DimensionTraits = struct {
    signature: Dimension,
    composition: Composition = .free,
    dynamic_factor: bool = false,
};

pub fn traitsOf(name: []const u8) DimensionTraits {
    if (std.mem.eql(u8, name, dimensions.LENGTH)) return .{ .signature = .{ .length = 1 } };
    if (std.mem.eql(u8, name, dimensions.MASS)) return .{ .signature = .{ .mass = 1 } };
    if (std.mem.eql(u8, name, dimensions.DURATION)) return .{ .signature = .{ .time = 1 } };
    if (std.mem.eql(u8, name, dimensions.DATA)) return .{ .signature = .{ .data = 1 } };
    if (std.mem.eql(u8, name, dimensions.TEMPERATURE)) return .{ .signature = .{ .temperature = 1 } };
    if (std.mem.eql(u8, name, dimensions.AREA)) return .{ .signature = .{ .length = 2 } };
    if (std.mem.eql(u8, name, dimensions.VOLUME)) return .{ .signature = .{ .length = 3 } };
    if (std.mem.eql(u8, name, dimensions.SPEED)) return .{ .signature = .{ .length = 1, .time = -1 } };
    if (std.mem.eql(u8, name, dimensions.FORCE)) return .{ .signature = .{ .length = 1, .mass = 1, .time = -2 } };
    if (std.mem.eql(u8, name, dimensions.PRESSURE)) return .{ .signature = .{ .length = -1, .mass = 1, .time = -2 } };
    if (std.mem.eql(u8, name, dimensions.ENERGY)) return .{ .signature = .{ .length = 2, .mass = 1, .time = -2 } };
    if (std.mem.eql(u8, name, dimensions.POWER)) return .{ .signature = .{ .length = 2, .mass = 1, .time = -3 } };
    if (std.mem.eql(u8, name, dimensions.FREQUENCY)) return .{ .signature = .{ .time = -1 } };
    if (std.mem.eql(u8, name, dimensions.ANGLE)) return .{ .signature = .{ .angle = 1 } };
    if (std.mem.eql(u8, name, dimensions.CURRENCY)) {
        return .{ .signature = .{ .currency = 1 }, .composition = .rate_only, .dynamic_factor = true };
    }
    return .{ .signature = .{} };
}

pub fn dimensionOf(name: []const u8) Dimension {
    return traitsOf(name).signature;
}

pub const families = struct {
    pub const METRIC = "metric";
    pub const IMPERIAL = "imperial";
    pub const TYPOGRAPHIC = "typographic";
    pub const DURATION = "duration";
    pub const DEGREE = "degree";
    pub const SI = "si";
    pub const DATA = "data";
    pub const CURRENCY = "currency";
    pub const ANGLE = "angle";
};

pub const UnitDef = struct {
    id: []const u8,
    aliases: []const []const u8 = &.{},
    symbol: []const u8 = "",
    name: []const u8 = "",
    symbol_prefix: bool = false,
    factor: f64 = 1,
    dimension: []const u8,
    family: []const u8 = "",
    offset: f64 = 0,
    prefixable: bool = false,
    decimals: ?u8 = null,
    implicit_target: []const u8 = "",

    pub fn symbolOf(self: UnitDef) []const u8 {
        return if (self.symbol.len == 0) self.id else self.symbol;
    }

    pub fn nameOf(self: UnitDef) []const u8 {
        return if (self.name.len == 0) self.id else self.name;
    }
};

pub const UnitTerm = struct {
    def: UnitDef,
    exponent: i8 = 1,
};

pub const CompoundUnit = struct {
    terms: []const UnitTerm,

    pub fn dimension(self: CompoundUnit) Dimension {
        var d = Dimension{};
        for (self.terms) |term| {
            const base = dimensionOf(term.def.dimension);
            d.length += base.length * term.exponent;
            d.mass += base.mass * term.exponent;
            d.time += base.time * term.exponent;
            d.currency += base.currency * term.exponent;
            d.data += base.data * term.exponent;
            d.temperature += base.temperature * term.exponent;
            d.angle += base.angle * term.exponent;
        }
        return d;
    }

    pub fn factor(self: CompoundUnit) f64 {
        var f: f64 = 1;
        for (self.terms) |term| {
            f *= std.math.pow(f64, term.def.factor, @as(f64, @floatFromInt(term.exponent)));
        }
        return f;
    }

    pub fn hasStableFactor(self: CompoundUnit) bool {
        for (self.terms) |term| {
            if (traitsOf(term.def.dimension).dynamic_factor) return false;
        }
        return true;
    }

    pub fn render(self: CompoundUnit, allocator: std.mem.Allocator) ![]u8 {
        // Combine terms with same unit ID by summing exponents
        var combined = std.StringHashMap(struct { def: UnitDef, exp: i8 }).init(allocator);
        defer combined.deinit();
        for (self.terms) |term| {
            const entry = try combined.getOrPut(term.def.id);
            if (!entry.found_existing) {
                entry.value_ptr.* = .{ .def = term.def, .exp = 0 };
            }
            entry.value_ptr.exp += term.exponent;
        }

        var over = std.ArrayList([]const u8).empty;
        defer {
            for (over.items) |s| allocator.free(s);
            over.deinit(allocator);
        }
        var under = std.ArrayList([]const u8).empty;
        defer {
            for (under.items) |s| allocator.free(s);
            under.deinit(allocator);
        }

        var it = combined.iterator();
        while (it.next()) |entry| {
            const term_def = entry.value_ptr.def;
            const exp_total = entry.value_ptr.exp;
            if (exp_total == 0) continue;
            const base = term_def.symbolOf();
            const exp = @abs(exp_total);
            const rendered = if (exp == 1)
                try allocator.dupe(u8, base)
            else if (exp == 2)
                try std.fmt.allocPrint(allocator, "{s}²", .{base})
            else if (exp == 3)
                try std.fmt.allocPrint(allocator, "{s}³", .{base})
            else
                try std.fmt.allocPrint(allocator, "{s}^{d}", .{ base, exp });

            if (exp_total > 0) {
                try over.append(allocator, rendered);
            } else {
                try under.append(allocator, rendered);
            }
        }

        const over_str = try joinUnits(allocator, over.items);

        if (under.items.len == 0) return over_str;
        defer allocator.free(over_str);

        const under_str = try joinUnits(allocator, under.items);
        defer allocator.free(under_str);

        if (under.items.len > 1) {
            return std.fmt.allocPrint(allocator, "{s}/({s})", .{ over_str, under_str });
        }
        return std.fmt.allocPrint(allocator, "{s}/{s}", .{ over_str, under_str });
    }

    pub fn name(self: CompoundUnit, allocator: std.mem.Allocator) ![]u8 {
        var parts = std.ArrayList([]const u8).empty;
        defer {
            for (parts.items) |s| allocator.free(s);
            parts.deinit(allocator);
        }

        for (self.terms) |term| {
            if (term.exponent < 0) continue;
            const base = term.def.nameOf();
            const exp = @abs(term.exponent);
            const rendered = if (exp == 1)
                try allocator.dupe(u8, base)
            else if (exp == 2)
                try std.fmt.allocPrint(allocator, "square {s}", .{base})
            else if (exp == 3)
                try std.fmt.allocPrint(allocator, "cubic {s}", .{base})
            else
                try std.fmt.allocPrint(allocator, "{s}^{d}", .{ base, exp });
            try parts.append(allocator, rendered);
        }

        for (self.terms) |term| {
            if (term.exponent > 0) continue;
            const base = term.def.nameOf();
            const exp = @abs(term.exponent);
            const rendered = if (exp == 1)
                try std.fmt.allocPrint(allocator, "per {s}", .{base})
            else if (exp == 2)
                try std.fmt.allocPrint(allocator, "per square {s}", .{base})
            else if (exp == 3)
                try std.fmt.allocPrint(allocator, "per cubic {s}", .{base})
            else
                try std.fmt.allocPrint(allocator, "per {s}^{d}", .{ base, exp });
            try parts.append(allocator, rendered);
        }

        return joinStrings(allocator, parts.items, " ");
    }

    pub fn sole(self: CompoundUnit) ?UnitDef {
        if (self.terms.len != 1 or self.terms[0].exponent != 1) return null;
        return self.terms[0].def;
    }

    /// Multiply two compound units: add exponents of matching units.
    /// Returns null if the result is dimensionless (all exponents cancel).
    pub fn mul(self: CompoundUnit, other: CompoundUnit, allocator: std.mem.Allocator) !?CompoundUnit {
        return self.combine(other, 1, allocator);
    }

    /// Divide two compound units: subtract exponents of matching units.
    /// Returns null if the result is dimensionless (all exponents cancel).
    pub fn div(self: CompoundUnit, other: CompoundUnit, allocator: std.mem.Allocator) !?CompoundUnit {
        return self.combine(other, -1, allocator);
    }

    fn combine(self: CompoundUnit, other: CompoundUnit, other_sign: i8, allocator: std.mem.Allocator) !?CompoundUnit {
        // Build a map of unit id → (def, net exponent)
        var map = std.StringHashMap(struct { def: UnitDef, exp: i8 }).init(allocator);
        defer map.deinit();

        // Add self's terms
        for (self.terms) |term| {
            const entry = try map.getOrPut(term.def.id);
            if (!entry.found_existing) {
                entry.value_ptr.* = .{ .def = term.def, .exp = 0 };
            }
            entry.value_ptr.exp += term.exponent;
        }

        // Add other's terms (with sign)
        for (other.terms) |term| {
            const entry = try map.getOrPut(term.def.id);
            if (!entry.found_existing) {
                entry.value_ptr.* = .{ .def = term.def, .exp = 0 };
            }
            entry.value_ptr.exp += other_sign * term.exponent;
        }

        // Collect non-zero terms
        var terms = std.ArrayList(UnitTerm).empty;
        defer terms.deinit(allocator);

        var it = map.iterator();
        while (it.next()) |entry| {
            if (entry.value_ptr.exp != 0) {
                try terms.append(allocator, .{ .def = entry.value_ptr.def, .exponent = entry.value_ptr.exp });
            }
        }

        if (terms.items.len == 0) return null; // dimensionless

        const owned = try allocator.dupe(UnitTerm, terms.items);
        return CompoundUnit{ .terms = owned };
    }

    /// Raise this compound unit to an integer power.
    /// Returns null if the result is dimensionless (power 0).
    pub fn pow(self: CompoundUnit, power: i8, allocator: std.mem.Allocator) !?CompoundUnit {
        if (power == 0) return null;

        var terms = std.ArrayList(UnitTerm).empty;
        defer terms.deinit(allocator);

        for (self.terms) |term| {
            const new_exp = term.exponent * power;
            if (new_exp != 0) {
                try terms.append(allocator, .{ .def = term.def, .exponent = new_exp });
            }
        }

        if (terms.items.len == 0) return null;

        const owned = try allocator.dupe(UnitTerm, terms.items);
        return CompoundUnit{ .terms = owned };
    }

    pub fn leadingCurrency(self: CompoundUnit) ?UnitDef {
        var currency: ?UnitDef = null;
        for (self.terms) |term| {
            if (term.exponent < 0) continue;
            if (currency != null or term.exponent != 1) return null;
            if (!term.def.symbol_prefix or term.def.symbol.len == 0) return null;
            currency = term.def;
        }
        return currency;
    }
};

fn joinUnits(allocator: std.mem.Allocator, parts: []const []const u8) ![]u8 {
    return joinStrings(allocator, parts, "·");
}

fn joinStrings(allocator: std.mem.Allocator, parts: []const []const u8, sep: []const u8) ![]u8 {
    if (parts.len == 0) return allocator.dupe(u8, "");
    var result = std.ArrayList(u8).empty;
    defer result.deinit(allocator);
    for (parts, 0..) |part, i| {
        if (i > 0) try result.appendSlice(allocator, sep);
        try result.appendSlice(allocator, part);
    }
    return result.toOwnedSlice(allocator);
}

pub fn soleUnit(def: UnitDef) CompoundUnit {
    const terms = [_]UnitTerm{.{ .def = def }};
    return .{ .terms = &terms };
}

pub const Prefix = struct {
    name: []const u8,
    symbol: []const u8,
    multiplier: f64,
    alt: []const []const u8 = &.{},
    case_sensitive: bool = false,
    data_only: bool = false,

    pub fn leading(self: Prefix, q: []const u8) ?[]const u8 {
        // Check name (case-insensitive)
        if (q.len >= self.name.len and std.ascii.eqlIgnoreCase(q[0..self.name.len], self.name)) return self.name;
        // Check symbol
        if (q.len >= self.symbol.len) {
            if (self.case_sensitive) {
                if (std.mem.eql(u8, q[0..self.symbol.len], self.symbol)) return self.symbol;
            } else {
                if (std.ascii.eqlIgnoreCase(q[0..self.symbol.len], self.symbol)) return self.symbol;
            }
        }
        // Check alt spellings
        for (self.alt) |spelling| {
            if (spelling.len == 0) continue;
            if (q.len >= spelling.len and std.mem.eql(u8, q[0..spelling.len], spelling)) return spelling;
        }
        return null;
    }
};

pub const prefixes = [_]Prefix{
    .{ .name = "nano", .symbol = "n", .multiplier = 1e-9 },
    .{ .name = "micro", .symbol = "µ", .multiplier = 1e-6, .alt = &.{ "u", "μ" } },
    .{ .name = "milli", .symbol = "m", .multiplier = 1e-3, .case_sensitive = true },
    .{ .name = "centi", .symbol = "c", .multiplier = 1e-2 },
    .{ .name = "deci", .symbol = "d", .multiplier = 1e-1 },
    .{ .name = "kilo", .symbol = "k", .multiplier = 1e3 },
    .{ .name = "mega", .symbol = "M", .multiplier = 1e6, .case_sensitive = true },
    .{ .name = "giga", .symbol = "G", .multiplier = 1e9 },
    .{ .name = "tera", .symbol = "T", .multiplier = 1e12 },
    .{ .name = "pico", .symbol = "p", .multiplier = 1e-12, .case_sensitive = true },
    .{ .name = "peta", .symbol = "P", .multiplier = 1e15, .case_sensitive = true },
    .{ .name = "kibi", .symbol = "Ki", .multiplier = 1024.0, .data_only = true },
    .{ .name = "mebi", .symbol = "Mi", .multiplier = 1048576.0, .data_only = true },
    .{ .name = "gibi", .symbol = "Gi", .multiplier = 1073741824.0, .data_only = true },
    .{ .name = "tebi", .symbol = "Ti", .multiplier = 1099511627776.0, .data_only = true },
};

pub const CompoundAlias = struct {
    name: []const u8,
    composition: []const u8,
};

pub const compound_aliases = [_]CompoundAlias{
    .{ .name = "mps", .composition = "m/s" },
    .{ .name = "kmh", .composition = "km/h" },
    .{ .name = "kph", .composition = "km/h" },
    .{ .name = "mph", .composition = "mi/h" },
    .{ .name = "sqm", .composition = "m^2" },
    .{ .name = "sqkm", .composition = "km^2" },
    .{ .name = "sqft", .composition = "ft^2" },
    .{ .name = "sqmi", .composition = "mi^2" },
    .{ .name = "sqyd", .composition = "yd^2" },
    .{ .name = "sqin", .composition = "in^2" },
    .{ .name = "cc", .composition = "cm^3" },
    .{ .name = "fps", .composition = "ft/s" },
    .{ .name = "fpm", .composition = "ft/min" },
    .{ .name = "kbps", .composition = "kbit/s" },
    .{ .name = "mbps", .composition = "Mbit/s" },
    .{ .name = "gbps", .composition = "Gbit/s" },
};

pub const UnitDatabase = struct {
    arena: std.heap.ArenaAllocator,
    units: std.ArrayList(UnitDef) = .empty,

    pub fn init(backing_allocator: std.mem.Allocator) UnitDatabase {
        var db = UnitDatabase{
            .arena = std.heap.ArenaAllocator.init(backing_allocator),
        };
        // Register builtin units
        const builtin = @import("builtin_units.zig");
        for (builtin.builtins) |unit| {
            db.registerUnit(unit) catch {};
        }
        return db;
    }

    pub fn deinit(self: *UnitDatabase) void {
        self.units.deinit(self.allocator());
        self.arena.deinit();
    }

    pub fn allocator(self: *UnitDatabase) std.mem.Allocator {
        return self.arena.allocator();
    }

    pub fn registerUnit(self: *UnitDatabase, unit: UnitDef) !void {
        try self.units.append(self.allocator(), unit);
    }

    fn matchExact(self: *UnitDatabase, q: []const u8) !std.ArrayList(UnitDef) {
        var result: std.ArrayList(UnitDef) = .empty;
        errdefer result.deinit(self.allocator());
        if (q.len == 0) return result;

        for (self.units.items) |unit| {
            if (std.ascii.eqlIgnoreCase(unit.id, q) or
                std.mem.eql(u8, unit.symbol, q) or
                matchesAnyAlias(unit.aliases, q))
            {
                try result.append(self.allocator(), unit);
            }
        }
        return result;
    }

    fn expandPrefixed(self: *UnitDatabase, q: []const u8) !std.ArrayList(UnitDef) {
        var result: std.ArrayList(UnitDef) = .empty;
        errdefer result.deinit(self.allocator());

        for (prefixes) |prefix| {
            const spelling = prefix.leading(q) orelse continue;
            if (q.len <= spelling.len) continue;

            const rest = q[spelling.len..];
            var bases = try self.matchExact(rest);
            defer bases.deinit(self.allocator());

            for (bases.items) |base| {
                if (!base.prefixable or base.offset != 0) continue;
                if (prefix.data_only and !std.mem.eql(u8, base.dimension, dimensions.DATA)) continue;

                const new_id = try self.allocator().dupe(u8, q);
                const new_symbol = try std.fmt.allocPrint(self.allocator(), "{s}{s}", .{ prefix.symbol, base.symbolOf() });
                const new_name = try std.fmt.allocPrint(self.allocator(), "{s}{s}", .{ prefix.name, base.nameOf() });

                try result.append(self.allocator(), UnitDef{
                    .id = new_id,
                    .symbol = new_symbol,
                    .name = new_name,
                    .factor = prefix.multiplier * base.factor,
                    .dimension = base.dimension,
                    .family = base.family,
                });
            }
        }

        return result;
    }

    pub fn findUnitCandidates(self: *UnitDatabase, q: []const u8) !std.ArrayList(UnitDef) {
        var exact = try self.matchExact(q);
        if (exact.items.len > 0) return exact;
        exact.deinit(self.allocator());

        var prefixed = try self.expandPrefixed(q);
        if (prefixed.items.len > 0) return prefixed;
        prefixed.deinit(self.allocator());

        // Try plural forms
        if (q.len > 1 and (q[q.len - 1] == 's' or q[q.len - 1] == 'S')) {
            const singular = q[0 .. q.len - 1];
            var singular_exact = try self.matchExact(singular);
            if (singular_exact.items.len > 0) return singular_exact;
            singular_exact.deinit(self.allocator());

            var singular_prefixed = try self.expandPrefixed(singular);
            if (singular_prefixed.items.len > 0) return singular_prefixed;
            singular_prefixed.deinit(self.allocator());

            if (q.len > 2 and std.ascii.eqlIgnoreCase(q[q.len - 2 ..], "es")) {
                const singular_es = q[0 .. q.len - 2];
                var es_exact = try self.matchExact(singular_es);
                if (es_exact.items.len > 0) return es_exact;
                es_exact.deinit(self.allocator());

                var es_prefixed = try self.expandPrefixed(singular_es);
                if (es_prefixed.items.len > 0) return es_prefixed;
                es_prefixed.deinit(self.allocator());
            }
        }

        return .empty;
    }

    pub fn findUnit(self: *UnitDatabase, id: []const u8) !?UnitDef {
        var candidates = try self.findUnitCandidates(id);
        defer candidates.deinit(self.allocator());
        if (candidates.items.len > 0) return candidates.items[0];

        // Check compound aliases — if it maps to a sole unit, return that
        for (compound_aliases) |alias| {
            if (std.ascii.eqlIgnoreCase(alias.name, id)) {
                if (try self.expandComposition(alias.composition)) |compound| {
                    defer self.allocator().free(compound.terms);
                    if (compound.sole()) |sole_def| return sole_def;
                }
            }
        }

        return null;
    }

    pub fn findCompounds(self: *UnitDatabase, q: []const u8) !std.ArrayList(CompoundUnit) {
        var result: std.ArrayList(CompoundUnit) = .empty;
        errdefer result.deinit(self.allocator());

        // Check for superscript suffixes ² and ³
        if (std.mem.endsWith(u8, q, "²")) {
            const base = q[0 .. q.len - "²".len];
            var compounds = try self.findCompounds(base);
            defer compounds.deinit(self.allocator());
            for (compounds.items) |compound| {
                // If there's a separator (/ or *), apply ² only to the last term
                const has_sep = std.mem.indexOfAny(u8, base, "/*") != null;
                var new_terms = try self.allocator().alloc(UnitTerm, compound.terms.len);
                for (compound.terms, 0..) |term, i| {
                    if (has_sep and i == compound.terms.len - 1) {
                        new_terms[i] = .{ .def = term.def, .exponent = term.exponent * 2 };
                    } else if (has_sep) {
                        new_terms[i] = term;
                    } else {
                        new_terms[i] = .{ .def = term.def, .exponent = term.exponent * 2 };
                    }
                }
                try result.append(self.allocator(), .{ .terms = new_terms });
            }
            return result;
        }
        if (std.mem.endsWith(u8, q, "³")) {
            const base = q[0 .. q.len - "³".len];
            var compounds = try self.findCompounds(base);
            defer compounds.deinit(self.allocator());
            for (compounds.items) |compound| {
                const has_sep = std.mem.indexOfAny(u8, base, "/*") != null;
                var new_terms = try self.allocator().alloc(UnitTerm, compound.terms.len);
                for (compound.terms, 0..) |term, i| {
                    if (has_sep and i == compound.terms.len - 1) {
                        new_terms[i] = .{ .def = term.def, .exponent = term.exponent * 3 };
                    } else if (has_sep) {
                        new_terms[i] = term;
                    } else {
                        new_terms[i] = .{ .def = term.def, .exponent = term.exponent * 3 };
                    }
                }
                try result.append(self.allocator(), .{ .terms = new_terms });
            }
            return result;
        }

        // Parse compound syntax: unit*unit, unit/unit, etc.
        if (std.mem.indexOfAny(u8, q, "*/^") != null) {
            if (try self.expandComposition(q)) |compound| {
                try result.append(self.allocator(), compound);
                return result;
            }
        }

        // Check compound aliases
        for (compound_aliases) |alias| {
            if (std.ascii.eqlIgnoreCase(alias.name, q)) {
                if (try self.expandComposition(alias.composition)) |compound| {
                    try result.append(self.allocator(), compound);
                    return result;
                }
            }
        }

        // Fall back to unit candidates
        var candidates = try self.findUnitCandidates(q);
        defer candidates.deinit(self.allocator());
        for (candidates.items) |def| {
            const terms = try self.allocator().alloc(UnitTerm, 1);
            terms[0] = .{ .def = def };
            try result.append(self.allocator(), .{ .terms = terms });
        }

        return result;
    }

    fn expandComposition(self: *UnitDatabase, spec: []const u8) !?CompoundUnit {
        var terms: std.ArrayList(UnitTerm) = .empty;
        defer terms.deinit(self.allocator());

        var sign: i8 = 1;
        var i: usize = 0;
        while (i <= spec.len) {
            const end = std.mem.indexOfAny(u8, spec[i..], "/*") orelse spec.len - i;
            var token = spec[i .. i + end];

            var exponent: i8 = 1;
            if (std.mem.indexOfScalar(u8, token, '^')) |caret| {
                if (caret + 1 < token.len) {
                    exponent = @as(i8, @intCast(token[caret + 1] - '0'));
                    token = token[0..caret];
                }
            }

            var candidates = try self.findUnitCandidates(token);
            defer candidates.deinit(self.allocator());
            if (candidates.items.len == 0) return null;

            try terms.append(self.allocator(), .{
                .def = candidates.items[0],
                .exponent = exponent * sign,
            });

            if (i + end >= spec.len) break;
            sign = if (spec[i + end] == '/') -1 else 1;
            i = i + end + 1;
        }

        const owned_terms = try self.allocator().dupe(UnitTerm, terms.items);
        return CompoundUnit{ .terms = owned_terms };
    }

    pub fn factorOf(self: *UnitDatabase, unit: UnitDef) !f64 {
        _ = self;
        if (!traitsOf(unit.dimension).dynamic_factor) return unit.factor;
        // Currency requires a provider — not yet implemented
        return error.NoCurrencyProvider;
    }

    pub fn conversionRatio(self: *UnitDatabase, from: CompoundUnit, to: CompoundUnit) !f64 {
        // Build a map of unit id → net exponent
        var net = std.StringHashMap(struct { def: UnitDef, exp: i32 }).init(self.allocator());
        defer net.deinit();

        for (from.terms) |term| {
            const entry = try net.getOrPut(term.def.id);
            if (!entry.found_existing) {
                entry.value_ptr.* = .{ .def = term.def, .exp = 0 };
            }
            entry.value_ptr.exp += term.exponent;
        }
        for (to.terms) |term| {
            const entry = try net.getOrPut(term.def.id);
            if (!entry.found_existing) {
                entry.value_ptr.* = .{ .def = term.def, .exp = 0 };
            }
            entry.value_ptr.exp -= term.exponent;
        }

        var ratio: f64 = 1;
        var it = net.iterator();
        while (it.next()) |entry| {
            if (entry.value_ptr.exp == 0) continue;
            const base = try self.factorOf(entry.value_ptr.def);
            ratio *= std.math.pow(f64, base, @as(f64, @floatFromInt(entry.value_ptr.exp)));
        }

        return ratio;
    }

    pub fn convert(self: *UnitDatabase, n: f64, from: UnitDef, to: UnitDef) !f64 {
        if (std.mem.eql(u8, from.id, to.id)) return n;

        if (!std.mem.eql(u8, from.dimension, to.dimension)) {
            return error.DimensionMismatch;
        }

        const from_factor = try self.factorOf(from);
        const to_factor = try self.factorOf(to);

        const base = n * from_factor + from.offset;
        return (base - to.offset) / to_factor;
    }
};

fn matchesAnyAlias(aliases: []const []const u8, q: []const u8) bool {
    for (aliases) |alias| {
        if (std.ascii.eqlIgnoreCase(alias, q)) return true;
    }
    return false;
}
