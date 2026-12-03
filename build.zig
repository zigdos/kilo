const std = @import("std");

// zig build -Doptimize=ReleaseSmall         kilo for this machine, in zig-out/bin
// zig build -Dtarget=x86_64-windows         or another system: x86_64-macos,
//                                           aarch64-macos, aarch64-linux-musl, ...
// zig build dist                            every system in dist_targets, packed in
//                                           zig-out/dist/: kilo-<version>-<system>
//                                           .tar.gz (.zip for Windows) with
//                                           README.md and LICENSE.txt, and SHA256SUMS.
//                                           Runs the installed tar, zip, and
//                                           sha256sum (shasum on macOS).
pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    b.installArtifact(kiloExe(b, target, optimize));

    const run = b.addRunArtifact(kiloExe(b, target, optimize));
    if (b.args) |args| run.addArgs(args);
    b.step("run", "Run kilo (zig build run -- file)").dependOn(&run.step);

    // dist: each system's files in zig-out/dist/<package>/, then packed there
    const dist = b.step("dist", "Pack kilo for every system in dist_targets (tar, zip, sha256sum)");
    const dist_dir = b.getInstallPath(.{ .custom = "dist" }, "");
    // macOS has BSD tar (other options, and Apple metadata to keep out) and
    // shasum instead of GNU tar and sha256sum
    const on_mac = b.graph.host.result.os.tag == .macos;
    const sums = b.addSystemCommand(if (on_mac) &.{ "shasum", "-a", "256" } else &.{"sha256sum"});
    sums.setCwd(.{ .cwd_relative = dist_dir });
    sums.has_side_effects = true; // the archives change without its arguments changing
    for (dist_targets) |t| {
        const exe = kiloExe(b, b.resolveTargetQuery(std.Target.Query.parse(.{ .arch_os_abi = t }) catch unreachable), .ReleaseSmall);
        const system = if (std.mem.endsWith(u8, t, "-musl")) t[0 .. t.len - "-musl".len] else t;
        const package = b.fmt("kilo-{s}-{s}", .{ version, system });
        const dir: std.Build.InstallDir = .{ .custom = b.fmt("dist/{s}", .{package}) };
        const files = [_]*std.Build.Step{
            &b.addInstallArtifact(exe, .{ .dest_dir = .{ .override = dir } }).step,
            &b.addInstallFileWithDir(b.path("README.md"), dir, "README.md").step,
            &b.addInstallFileWithDir(b.path("LICENSE.txt"), dir, "LICENSE.txt").step,
        };
        const archive = if (std.mem.indexOf(u8, t, "windows") != null) b.fmt("{s}.zip", .{package}) else b.fmt("{s}.tar.gz", .{package});
        // zip -FS: entries no longer in the folder leave the archive too
        const pack = if (std.mem.endsWith(u8, archive, ".zip"))
            b.addSystemCommand(&.{ "zip", "-qrFS", archive, package })
        else if (on_mac)
            b.addSystemCommand(&.{ "tar", "--uid", "0", "--gid", "0", "--numeric-owner", "--no-mac-metadata", "-czf", archive, package })
        else
            b.addSystemCommand(&.{ "tar", "--owner=0", "--group=0", "--numeric-owner", "-czf", archive, package });
        if (on_mac) pack.setEnvironmentVariable("COPYFILE_DISABLE", "1"); // no ._ files
        pack.setCwd(.{ .cwd_relative = dist_dir });
        for (files) |f| pack.step.dependOn(f);
        sums.addArg(archive);
        sums.step.dependOn(&pack.step);
    }
    dist.dependOn(&b.addInstallFileWithDir(sums.captureStdOut(), .{ .custom = "dist" }, "SHA256SUMS").step);
}

// The version in the package names: build.zig.zon's
const version = @as(struct {
    name: @Type(.enum_literal),
    version: []const u8,
    fingerprint: u64,
    minimum_zig_version: []const u8,
    dependencies: struct {},
    paths: []const []const u8,
}, @import("build.zig.zon")).version;

const dist_targets = [_][]const u8{
    "x86_64-linux-musl",
    "aarch64-linux-musl",
    "riscv64-linux-musl",
    "x86_64-macos",
    "aarch64-macos",
    "x86_64-windows",
    "aarch64-windows",
};
// The BSDs (FreeBSD, NetBSD, OpenBSD) need their C library, which Zig 0.14
// can't provide when cross-compiling: build kilo on the BSD itself with
// `zig build -Doptimize=ReleaseSmall`.

fn kiloExe(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode) *std.Build.Step.Compile {
    const os = target.result.os.tag;
    const exe = b.addExecutable(.{
        .name = "kilo",
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .strip = optimize != .Debug,
    });
    // Linux and Windows: Zig talks to the system itself. macOS and the BSDs:
    // only through their C library, so link it.
    if (os != .linux and os != .windows) exe.linkLibC();
    return exe;
}
