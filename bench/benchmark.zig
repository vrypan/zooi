//! Repeatable workloads using the public API. Rendering writes to /dev/null:
//! timings include frame construction, retained diffing and the output syscall,
//! but exclude terminal emulator work. Allocation and warmup are outside timing.
const std = @import("std");
const builtin = @import("builtin");
const zooi = @import("zooi");

const samples = 7;
const Counts = struct {
    bytes: u64 = 0,
    lines: u64 = 0,
    checksum: u64 = 0,

    fn add(self: *Counts, other: Counts) void {
        self.bytes += other.bytes;
        self.lines += other.lines;
        self.checksum +%= other.checksum;
    }
};

const Result = struct {
    median_ns: f64,
    min_ns: f64,
    counts: Counts,
};

fn measure(io: std.Io, iterations: usize, sample_count: usize, workload: anytype) !Result {
    // Warm both retained grids, arenas and code paths before taking samples.
    for (0..16) |_| std.mem.doNotOptimizeAway(try workload.run());
    var times: [samples]u64 = undefined;
    var totals: Counts = .{};
    for (times[0..sample_count]) |*time| {
        var counts: Counts = .{};
        const start = std.Io.Clock.Timestamp.now(io, .awake);
        for (0..iterations) |_| counts.add(try workload.run());
        std.mem.doNotOptimizeAway(counts);
        const elapsed = start.durationTo(std.Io.Clock.Timestamp.now(io, .awake)).raw.toNanoseconds();
        time.* = @intCast(elapsed);
        totals.add(counts);
    }
    std.mem.sort(u64, times[0..sample_count], {}, std.sort.asc(u64));
    const denominator: f64 = @floatFromInt(iterations);
    return .{
        .median_ns = @as(f64, @floatFromInt(times[sample_count / 2])) / denominator,
        .min_ns = @as(f64, @floatFromInt(times[0])) / denominator,
        .counts = totals,
    };
}

const FrameKind = enum { full_ascii, full_unicode, unchanged, selection };

const Frames = struct {
    screen: zooi.Screen,
    kind: FrameKind,
    text: [2][]const u8,
    sequence: usize = 0,

    fn run(self: *Frames) !Counts {
        const alternate = self.sequence % 2;
        const text = self.text[
            switch (self.kind) {
                .full_ascii, .full_unicode => alternate,
                .unchanged, .selection => 0,
            }
        ];
        self.screen.begin();
        for (0..self.screen.size.rows) |row| {
            self.screen.move(@intCast(row), 0);
            self.screen.writeStyled(text, if (self.kind == .selection and row == alternate)
                .{ .reverse = true }
            else
                .{});
        }
        try self.screen.present();
        self.sequence +%= 1;
        const frame = self.screen.frame();
        return .{ .bytes = frame.len, .checksum = frame.len };
    }
};

fn frameText(gpa: std.mem.Allocator, cols: usize, unicode: bool, alternate: bool) ![]u8 {
    const seed: []const u8 = if (unicode)
        (if (alternate) "界" else "世")
    else
        (if (alternate) "b" else "a");
    const repetitions = if (unicode) cols / 2 else cols;
    const text = try gpa.alloc(u8, repetitions * seed.len);
    for (0..repetitions) |i| @memcpy(text[i * seed.len ..][0..seed.len], seed);
    return text;
}

const Wrap = struct {
    text: []const u8,
    mode: zooi.wrap.Mode,

    fn run(self: *const Wrap) !Counts {
        return self.collect(false);
    }

    fn collect(self: *const Wrap, comptime validate: bool) !Counts {
        // Keep the input opaque to the optimizer across repetitions.
        std.mem.doNotOptimizeAway(self.text);
        var iterator = try zooi.wrap.iterator(self.text, 80, self.mode);
        var counts: Counts = .{};
        var previous_end: usize = 0;
        while (iterator.next()) |fragment| {
            if (validate and (fragment.start < previous_end or fragment.end < fragment.start or
                fragment.end > self.text.len or fragment.columns > 80))
                return error.InvalidWrap;
            previous_end = fragment.end;
            counts.lines += 1;
            counts.checksum +%= fragment.start + fragment.end + fragment.columns + @backingInt(fragment.kind);
        }
        if (validate and (previous_end != self.text.len or counts.lines == 0)) return error.IncompleteWrap;
        return counts;
    }
};

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    const gpa = init.arena.allocator();
    const args = try init.minimal.args.toSlice(gpa);
    var smoke = false;
    for (args[1..]) |arg| {
        if (std.mem.eql(u8, arg, "--smoke")) {
            smoke = true;
        } else if (std.mem.eql(u8, arg, "--help")) {
            var buffer: [512]u8 = undefined;
            var writer = std.Io.File.stdout().writer(io, &buffer);
            try writer.interface.writeAll("Usage: zig build benchmark -Doptimize=ReleaseFast -- [--smoke]\n");
            try writer.interface.flush();
            return;
        } else return error.UnknownArgument;
    }
    const sample_count: usize = if (smoke) 3 else samples;
    const frame_iterations: usize = if (smoke) 10 else 1000;
    const wrap_iterations: usize = if (smoke) 2 else 100;
    var output_buffer: [4096]u8 = undefined;
    var writer = std.Io.File.stdout().writer(io, &output_buffer);
    const output = &writer.interface;
    try output.print("zooi-benchmark zig={s} mode={s} target={s}-{s} samples={d} smoke={}\n", .{
        builtin.zig_version_string, @tagName(builtin.mode), @tagName(builtin.cpu.arch), @tagName(builtin.os.tag), sample_count, smoke,
    });
    try output.print("Frames: {d} iterations/sample, warmed buffers, output=/dev/null\n", .{frame_iterations});
    try output.writeAll("case                  rows x cols    median us/frame    min us/frame    bytes/frame\n");
    const sink = try std.Io.Dir.openFileAbsolute(io, "/dev/null", .{ .mode = .write_only });
    defer sink.close(io);
    for ([_]zooi.Size{ .{ .rows = 24, .cols = 80 }, .{ .rows = 60, .cols = 200 } }) |size| {
        var full_bytes: f64 = 0;
        for (std.enums.values(FrameKind)) |kind| {
            const text_a = try frameText(gpa, size.cols, kind == .full_unicode, false);
            defer gpa.free(text_a);
            const text_b = try frameText(gpa, size.cols, kind == .full_unicode, true);
            defer gpa.free(text_b);
            var frames: Frames = .{
                .screen = zooi.Screen.init(gpa, sink.handle, size),
                .kind = kind,
                .text = .{ text_a, text_b },
            };
            defer frames.screen.deinit();
            const result = try measure(io, frame_iterations, sample_count, &frames);
            const bytes = @as(f64, @floatFromInt(result.counts.bytes)) /
                @as(f64, @floatFromInt(frame_iterations * sample_count));
            if (kind == .full_ascii) full_bytes = bytes;
            if ((kind == .unchanged or kind == .selection) and bytes >= full_bytes)
                return error.RetainedDiffNotSmaller;
            try output.print("{s: <21} {d: >3} x {d: <4} {d: >16.3} {d: >15.3} {d: >14.1}\n", .{
                @tagName(kind), size.rows, size.cols, result.median_ns / 1000, result.min_ns / 1000, bytes,
            });
        }
    }

    try output.print("\nWrapping: {d} iterations/sample, 80 columns, approximately 16 KiB/input\n", .{wrap_iterations});
    try output.writeAll("corpus / mode             input bytes    median us/input    min us/input    MiB/s    lines/input\n");
    const corpora = .{
        .{ "ascii", "The quick brown fox jumps over the lazy dog. " },
        .{ "cjk", "中文测试 日本語の文章 한국어 텍스트 " },
        .{ "emoji_combining", "cafe\u{301} 👩‍💻 🇬🇷 hello 👨‍👩‍👧‍👦 " },
    };
    inline for (corpora) |corpus| {
        const seed = corpus[1];
        const repetitions = (16 * 1024 + seed.len - 1) / seed.len;
        const text = try gpa.alloc(u8, repetitions * seed.len);
        defer gpa.free(text);
        for (0..repetitions) |i| @memcpy(text[i * seed.len ..][0..seed.len], seed);
        for ([_]zooi.wrap.Mode{ .cell, .word }) |mode| {
            const workload: Wrap = .{ .text = text, .mode = mode };
            // Check fragment bounds and completeness outside the timed loop.
            const reference = try workload.collect(true);
            const result = try measure(io, wrap_iterations, sample_count, &workload);
            const calls = wrap_iterations * sample_count;
            if (result.counts.lines != reference.lines * calls or
                result.counts.checksum != reference.checksum *% calls)
                return error.UnstableWrapResult;
            var name_buffer: [64]u8 = undefined;
            const name = try std.fmt.bufPrint(&name_buffer, "{s}/{s}", .{ corpus[0], @tagName(mode) });
            const mib_per_second = @as(f64, @floatFromInt(text.len)) * 1e9 / result.median_ns / (1024 * 1024);
            try output.print("{s: <25} {d: >11} {d: >18.3} {d: >15.3} {d: >8.1} {d: >14}\n", .{
                name, text.len, result.median_ns / 1000, result.min_ns / 1000, mib_per_second, reference.lines,
            });
        }
    }
    try output.flush();
}
