// The terminal for kilo: termios and ANSI escape sequences on Linux, macOS,
// and the BSDs, the console API on Windows 10 and later. While the editor
// runs (start() .. restore()) it is in raw mode on the alternate screen.
const std = @import("std");
const builtin = @import("builtin");

const is_windows = builtin.os.tag == .windows;
const posix = std.posix;
const windows = std.os.windows;

pub const allocator = std.heap.smp_allocator;

// ---- Errors and files ----

pub const Error = anyerror;

pub const OpenMode = enum { read, write, update };

pub const File = struct {
    f: std.fs.File,

    pub fn read(self: File, buf: []u8) Error!usize {
        return self.f.read(buf);
    }

    pub fn writeAll(self: File, data: []const u8) Error!void {
        return self.f.writeAll(data);
    }

    pub fn setSize(self: File, size: u64) Error!void {
        return self.f.setEndPos(size);
    }

    pub fn close(self: File) void {
        self.f.close();
    }

    pub fn closeChecked(self: File) Error!void {
        self.f.close();
    }
};

// .read: an existing file; .write and .update: created if missing, an
// existing file keeps its contents and permissions (kilo cuts it to length)
pub fn open(path: []const u8, mode: OpenMode) Error!File {
    const cwd = std.fs.cwd();
    const f = switch (mode) {
        .read => cwd.openFile(path, .{}),
        .write, .update => cwd.createFile(path, .{ .truncate = false, .read = true }),
    } catch |err| return switch (err) {
        error.FileNotFound => error.NotFound,
        else => err,
    };
    return .{ .f = f };
}

pub fn message(err: Error) []const u8 {
    return switch (err) {
        error.NotFound => "not found",
        error.AccessDenied, error.PermissionDenied => "access denied",
        error.IsDir => "is a folder",
        error.NoSpaceLeft, error.DiskQuota => "disk full",
        error.FileTooBig => "file too big",
        error.OutOfMemory => "out of memory",
        error.NameTooLong, error.BadPathName, error.InvalidUtf8, error.InvalidWtf8 => "invalid name",
        error.ReadOnlyFileSystem => "read-only file system",
        error.FileBusy, error.SharingViolation => "file is in use",
        error.InputOutput => "I/O error",
        else => @errorName(err),
    };
}

// ---- Time ----

pub fn millis() u64 {
    return @intCast(std.time.milliTimestamp());
}

// ---- Screen ----

pub const Pos = struct { col: u32, row: u32 };

pub fn print(str: []const u8) void {
    std.io.getStdOut().writeAll(str) catch {};
}

// Also kept for exit(): kilo prints its last words (fatal) this way, and they
// would vanish with the alternate screen
var last_message: [256]u8 = undefined;
var last_message_len: usize = 0;

pub fn printf(comptime fmt: []const u8, args: anytype) void {
    const s = std.fmt.bufPrint(&last_message, fmt, args) catch last_message[0..];
    last_message_len = s.len;
    print(s);
}

pub fn clearScreen() void {
    print("\x1b[2J\x1b[H");
}

pub fn showCursor(visible: bool) void {
    print(if (visible) "\x1b[?25h" else "\x1b[?25l");
}

pub fn outputRedirected() bool {
    return !std.io.getStdOut().isTty() or !std.io.getStdIn().isTty();
}

pub fn screenSize() Pos {
    const fallback: Pos = .{ .col = 80, .row = 24 };
    if (is_windows) {
        var info: windows.CONSOLE_SCREEN_BUFFER_INFO = undefined;
        if (windows.kernel32.GetConsoleScreenBufferInfo(std.io.getStdOut().handle, &info) == 0) return fallback;
        const w = info.srWindow;
        return .{ .col = @intCast(w.Right - w.Left + 1), .row = @intCast(w.Bottom - w.Top + 1) };
    }
    var ws: posix.winsize = undefined;
    const fd = posix.STDOUT_FILENO;
    const ok = if (builtin.os.tag == .linux)
        std.os.linux.ioctl(fd, std.os.linux.T.IOCGWINSZ, @intFromPtr(&ws)) == 0
    else
        std.c.ioctl(fd, @bitCast(@as(c_uint, std.c.T.IOCGWINSZ)), &ws) == 0;
    if (!ok or ws.col == 0 or ws.row == 0) return fallback;
    return .{ .col = ws.col, .row = ws.row };
}

// ---- Raw mode ----

var active = false;
var saved_termios: if (is_windows) void else posix.termios = undefined;
var saved_in_mode: windows.DWORD = 0;
var saved_out_mode: windows.DWORD = 0;
var saved_out_cp: windows.UINT = 0;

// Raw mode: Ctrl-C, Ctrl-Z, Ctrl-S, Ctrl-Q, Ctrl-V are ordinary keys
pub fn start() void {
    if (active) return;
    if (is_windows) {
        const in = std.io.getStdIn().handle;
        const out = std.io.getStdOut().handle;
        _ = windows.kernel32.GetConsoleMode(in, &saved_in_mode);
        _ = windows.kernel32.GetConsoleMode(out, &saved_out_mode);
        saved_out_cp = windows.kernel32.GetConsoleOutputCP();
        const window_input = 0x0008;
        const extended_flags = 0x0080; // with quick edit off: the mouse doesn't select
        _ = windows.kernel32.SetConsoleMode(in, window_input | extended_flags);
        const processed_output = 0x0001;
        _ = windows.kernel32.SetConsoleMode(out, processed_output | windows.ENABLE_VIRTUAL_TERMINAL_PROCESSING);
        _ = windows.kernel32.SetConsoleOutputCP(65001); // UTF-8
    } else {
        saved_termios = posix.tcgetattr(posix.STDIN_FILENO) catch return;
        var t = saved_termios;
        t.iflag.BRKINT = false;
        t.iflag.ICRNL = false;
        t.iflag.INPCK = false;
        t.iflag.ISTRIP = false;
        t.iflag.IXON = false;
        t.oflag.OPOST = false;
        t.cflag.CSIZE = .CS8;
        t.lflag.ECHO = false;
        t.lflag.ICANON = false;
        t.lflag.IEXTEN = false;
        t.lflag.ISIG = false;
        t.cc[@intFromEnum(posix.V.MIN)] = 1;
        t.cc[@intFromEnum(posix.V.TIME)] = 0;
        posix.tcsetattr(posix.STDIN_FILENO, .FLUSH, t) catch return;
    }
    active = true;
    print("\x1b[?1049h"); // the alternate screen
}

// Back to the terminal as it was; also for exit() and a panic, safe to repeat
pub fn restore() void {
    if (!active) return;
    active = false;
    print("\x1b[0m\x1b[?25h\x1b[?1049l");
    if (is_windows) {
        _ = windows.kernel32.SetConsoleMode(std.io.getStdIn().handle, saved_in_mode);
        _ = windows.kernel32.SetConsoleMode(std.io.getStdOut().handle, saved_out_mode);
        if (saved_out_cp != 0) _ = windows.kernel32.SetConsoleOutputCP(saved_out_cp);
    } else {
        posix.tcsetattr(posix.STDIN_FILENO, .FLUSH, saved_termios) catch {};
    }
}

pub fn exit(code: u8) noreturn {
    const was_active = active;
    restore();
    if (was_active and last_message_len != 0) print(last_message[0..last_message_len]);
    std.process.exit(code);
}

// ---- Keys ----

// char: the character (0 for keys without one); special: a key without one.
// An empty Key means "nothing" (readKey returns one when the window changed
// size, so kilo redraws).
pub const Key = struct {
    special: Special = .none,
    char: u32 = 0,
    mods: Mods = .{},
};

pub const Special = enum { none, up, down, right, left, home, end, insert, delete, page_up, page_down, esc };

pub const Mods = struct {
    shift: bool = false,
    ctrl: bool = false,
    alt: bool = false,
};

var last_size: Pos = .{ .col = 0, .row = 0 };

// Waits for a key; an empty Key when the window changed size
pub fn readKey() Key {
    while (true) {
        if (nextKeyWithin(100)) |k| return k;
        const size = screenSize();
        if (size.col != last_size.col or size.row != last_size.row) {
            const first = last_size.col == 0;
            last_size = size;
            if (!first) return .{};
        }
    }
}

// The next key if one is waiting
pub fn pollKey() ?Key {
    return nextKeyWithin(0);
}

fn nextKeyWithin(ms: i32) ?Key {
    return if (is_windows) win.nextKey(ms) else term.nextKey(ms);
}

// Terminal input: bytes, escape sequences for the special keys
const term = struct {
    var buf: [64]u8 = undefined;
    var pos: usize = 0;
    var len: usize = 0;

    // A byte, waiting up to ms milliseconds (-1: for ever)
    fn byte(ms: i32) ?u8 {
        if (pos == len) {
            var fds = [_]posix.pollfd{.{ .fd = posix.STDIN_FILENO, .events = posix.POLL.IN, .revents = 0 }};
            const ready = posix.poll(&fds, ms) catch return null;
            if (ready == 0) return null;
            const n = posix.read(posix.STDIN_FILENO, &buf) catch return null;
            if (n == 0) return null;
            pos = 0;
            len = n;
        }
        pos += 1;
        return buf[pos - 1];
    }

    fn nextKey(ms: i32) ?Key {
        const c = byte(ms) orelse return null;
        if (c == 0x1b) return escape();
        if (c < 0x80) return .{ .char = c };
        // UTF-8: the bytes that follow
        const n = std.unicode.utf8ByteSequenceLength(c) catch return .{ .char = '?' };
        var seq: [4]u8 = .{ c, 0, 0, 0 };
        for (1..n) |i| seq[i] = byte(50) orelse return .{ .char = '?' };
        const cp = std.unicode.utf8Decode(seq[0..n]) catch return .{ .char = '?' };
        return .{ .char = cp };
    }

    // After ESC: a key sequence (ESC [ ... or ESC O ...), or Esc itself
    fn escape() Key {
        const esc: Key = .{ .special = .esc };
        const intro = byte(30) orelse return esc;
        if (intro != '[' and intro != 'O') {
            pos -= 1; // Alt+key: Esc, then the key
            return esc;
        }
        var params: [2]u32 = .{ 0, 0 };
        var count: usize = 0;
        var final: u8 = 0;
        while (byte(30)) |b| {
            if (b >= '0' and b <= '9') {
                if (count == 0) count = 1;
                if (count <= 2) params[count - 1] = params[count - 1] *% 10 +% (b - '0');
            } else if (b == ';') {
                count += 1;
                if (count == 1) count = 2; // ";5A": empty first parameter
            } else {
                final = b;
                break;
            }
        }
        // xterm modifiers: 1 + (shift 1, alt 2, ctrl 4)
        var mods: Mods = .{};
        if (params[1] > 1) {
            const m = params[1] - 1;
            mods = .{ .shift = m & 1 != 0, .alt = m & 2 != 0, .ctrl = m & 4 != 0 };
        }
        const special: Special = switch (final) {
            'A' => .up,
            'B' => .down,
            'C' => .right,
            'D' => .left,
            'H' => .home,
            'F' => .end,
            '~' => switch (params[0]) {
                1, 7 => .home,
                2 => .insert,
                3 => .delete,
                4, 8 => .end,
                5 => .page_up,
                6 => .page_down,
                else => .none,
            },
            else => .none,
        };
        return .{ .special = special, .mods = mods };
    }
};

// Windows console input: key records
const win = struct {
    const KEY_EVENT_RECORD = extern struct {
        bKeyDown: windows.BOOL,
        wRepeatCount: windows.WORD,
        wVirtualKeyCode: windows.WORD,
        wVirtualScanCode: windows.WORD,
        UnicodeChar: windows.WCHAR,
        dwControlKeyState: windows.DWORD,
    };
    const INPUT_RECORD = extern struct {
        EventType: windows.WORD,
        Event: KEY_EVENT_RECORD, // the largest of the event kinds (16 bytes)
    };
    const key_event = 0x0001;
    const resize_event = 0x0004;

    extern "kernel32" fn ReadConsoleInputW(in: windows.HANDLE, buf: [*]INPUT_RECORD, len: windows.DWORD, read: *windows.DWORD) callconv(.winapi) windows.BOOL;
    extern "kernel32" fn GetNumberOfConsoleInputEvents(in: windows.HANDLE, count: *windows.DWORD) callconv(.winapi) windows.BOOL;

    var high_surrogate: u16 = 0;
    var repeat_key: Key = .{};
    var repeat_left: u16 = 0;

    fn nextKey(ms: i32) ?Key {
        if (repeat_left != 0) {
            repeat_left -= 1;
            return repeat_key;
        }
        const in = std.io.getStdIn().handle;
        while (true) {
            if (ms >= 0) {
                windows.WaitForSingleObject(in, @intCast(ms)) catch return null;
                var count: windows.DWORD = 0;
                if (GetNumberOfConsoleInputEvents(in, &count) == 0 or count == 0) return null;
            }
            var rec: INPUT_RECORD = undefined;
            var got: windows.DWORD = 0;
            if (ReadConsoleInputW(in, @ptrCast(&rec), 1, &got) == 0 or got == 0) return null;
            if (rec.EventType == resize_event) return .{};
            if (rec.EventType != key_event) continue;
            const e = rec.Event;
            if (e.bKeyDown == 0) continue;
            const k = translate(e) orelse continue;
            if (e.wRepeatCount > 1) {
                repeat_key = k;
                repeat_left = e.wRepeatCount - 1;
            }
            return k;
        }
    }

    fn translate(e: KEY_EVENT_RECORD) ?Key {
        const state = e.dwControlKeyState;
        var mods: Mods = .{
            .shift = state & 0x0010 != 0,
            .ctrl = state & (0x0004 | 0x0008) != 0,
            .alt = state & (0x0001 | 0x0002) != 0,
        };
        // AltGr arrives as right Alt + left Ctrl: a character, not Ctrl
        if (state & 0x0001 != 0 and state & 0x0008 != 0) mods.ctrl = false;
        const special: Special = switch (e.wVirtualKeyCode) {
            0x26 => .up,
            0x28 => .down,
            0x27 => .right,
            0x25 => .left,
            0x24 => .home,
            0x23 => .end,
            0x2D => .insert,
            0x2E => .delete,
            0x21 => .page_up,
            0x22 => .page_down,
            0x1B => .esc,
            else => .none,
        };
        if (special != .none) return .{ .special = special, .mods = mods };
        const u = e.UnicodeChar;
        if (u == 0) return null; // Shift, Ctrl ... on their own
        if (u >= 0xD800 and u < 0xDC00) {
            high_surrogate = u;
            return null;
        }
        if (u >= 0xDC00 and u < 0xE000) {
            const hi = high_surrogate;
            high_surrogate = 0;
            if (hi == 0) return null;
            return .{ .char = 0x10000 + ((@as(u32, hi) - 0xD800) << 10) + (u - 0xDC00), .mods = mods };
        }
        return .{ .char = u, .mods = mods };
    }
};
