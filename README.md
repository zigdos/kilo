# Kilo

A small terminal text editor, based on [kilo](https://github.com/antirez/kilo)
by Salvatore Sanfilippo and rewritten in Zig. It first served as the ZDOS
editor; this standalone version builds for Linux, macOS, Windows, and the BSDs.

`kilo [file]`

## Features

- Syntax highlighting: C/C++, Zig, Python, shell, batch files, Lua, Java,
  JavaScript, Rust
- Two modes, as in vi: NORMAL (`i`, `a`, `o` start typing; `h j k l`, `w b`,
  `{ }` move) and INSERT (Esc goes back)
- Copy and paste with its own clipboard, undo, incremental search
- UTF-8 text; CRLF files are saved back as CRLF
- Draws only what changed on the screen, so it stays fast over slow
  connections

## Keys

| Key | Action |
|---|---|
| Ctrl-S | save |
| Ctrl-Q | quit; with unsaved changes it warns, three more presses quit anyway |
| Ctrl-F | find (arrows: next / previous match, Enter keeps, Esc goes back) |
| Shift + arrows, Home, End, PgUp, PgDn | select |
| Ctrl-A | select all |
| Ctrl-C / Ctrl-X | copy / cut the selection, or the line without one |
| Ctrl-V (or Ctrl-P) | paste |
| Ctrl-Z | undo |

## Download

Get the latest release from [releases](../../releases) of this repo.

## Building

Needs Zig 0.14.

For this machine, into zig-out/bin/kilo:  
`zig build -Doptimize=ReleaseSmall`

For another system, such as 64-bit ARM Linux:  
`zig build -Dtarget=aarch64-linux-musl -Doptimize=ReleaseSmall`

All release packages (Linux, macOS, Windows on x86-64 and ARM64, plus Linux
on RISC-V), into zig-out/dist with SHA256SUMS:  
`zig build dist`

Packing uses the tools on your system: `tar`, `zip`, and `sha256sum` (on macOS,
BSD `tar` and `shasum`). The version comes from `build.zig.zon`.

Static musl binaries cover every Linux distribution. Windows 10 is the minimum,
for escape sequences in the console. On the BSDs Kilo needs the system C
library, which Zig 0.14 doesn't cross-compile, so build it there with
`zig build -Doptimize=ReleaseSmall`.
