const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    // Build options
    const options = b.addOptions();
    options.addOption(bool, "embed_tz", true);

    // Core library module
    const numen_mod = b.addModule("numen", .{
        .root_source_file = b.path("src/numen.zig"),
        .target = target,
        .optimize = optimize,
    });
    numen_mod.addOptions("build_options", options);

    // Static library
    const lib = b.addLibrary(.{
        .name = "numen",
        .root_module = numen_mod,
        .linkage = .static,
    });
    b.installArtifact(lib);

    // REPL executable
    const repl_mod = b.createModule(.{
        .root_source_file = b.path("src/repl/main.zig"),
        .target = target,
        .optimize = optimize,
    });
    repl_mod.addImport("numen", numen_mod);
    repl_mod.addOptions("build_options", options);

    const repl = b.addExecutable(.{
        .name = "numen-repl",
        .root_module = repl_mod,
    });
    b.installArtifact(repl);

    // Tests — separate module instance
    const test_mod = b.createModule(.{
        .root_source_file = b.path("src/numen.zig"),
        .target = target,
        .optimize = optimize,
    });
    test_mod.addOptions("build_options", options);

    const lib_unit_tests = b.addTest(.{
        .root_module = test_mod,
    });

    const run_lib_unit_tests = b.addRunArtifact(lib_unit_tests);

    // Corpus tests
    const corpus_mod = b.createModule(.{
        .root_source_file = b.path("tests/corpus_runner.zig"),
        .target = target,
        .optimize = optimize,
    });
    corpus_mod.addImport("numen", numen_mod);
    corpus_mod.addOptions("build_options", options);

    const corpus_tests = b.addTest(.{
        .root_module = corpus_mod,
    });

    const run_corpus_tests = b.addRunArtifact(corpus_tests);

    const test_step = b.step("test", "Run unit tests");
    test_step.dependOn(&run_lib_unit_tests.step);
    test_step.dependOn(&run_corpus_tests.step);

    // Run REPL
    const run_repl = b.addRunArtifact(repl);
    run_repl.step.dependOn(b.getInstallStep());
    if (b.args) |args| run_repl.addArgs(args);

    const repl_step = b.step("run", "Run the REPL");
    repl_step.dependOn(&run_repl.step);
}
