# Changelog

Changes are grouped by version, newest first. Each section summarizes changes
since the previous version. Within each release, changes are listed in the
order they were added.

## Unreleased

## v0.4.0

- **Breaking:** require Zig 0.17.0; update the library, examples, tests and
  CI, and upgrade zunic to 0.6.0
- Keep formatting checks limited to project sources after the minimal example
  fetches its dependencies
- Preserve the scalar width helper's two-column treatment of pictographs and
  regional indicators while using zunic's current grapheme policy for text
- Replace direct `std.c` usage with POSIX APIs, retaining low-level backend
  calls where Zig has no higher-level wrapper
- Add a versioned changelog
- Remove the GitHub release workflow; publish the library with Git tags and
  keep the local version check
- Add benchmarks for full frames, unchanged frames, selection changes and
  Unicode wrapping, reporting timing, output size and wrapping throughput

## v0.3.3

- Upgrade zunic to 0.4.0

## v0.3.2

- Adopt zunic 0.3.1's text API for width measurement, screen rendering and
  grapheme iteration; use measured spans for wrapping and replacement cells

## v0.3.1

- Remove the remaining local Unicode implementation in favor of zunic
- Upgrade zunic to 0.2.1

## v0.3.0

- Add grapheme-safe cell and word wrapping, `RowIndex` and
  `VariableViewport` for lists with variable row heights
- Add a wrapped-list example and Unicode wrapping tests
- Use zunic for Unicode wrapping and segmentation

## v0.2.1

- Add shifted navigation keys
- Derive release tags from the declared package version and create releases
  through the release workflow

## v0.2.0

- Add `Viewport` and styled row-fill primitives
- Add stable, read-only screen inspection for application tests
- Expand the browser example to demonstrate viewport behavior
- Keep each frame bound to its starting geometry across terminal resizes and
  cap retained cell text at 32 bytes
- Reject zero-byte writes that make no progress, preserve styles after clipped
  writes, and restore displaced terminal state on deinitialization
- Keep runtime verifier reports complete and retry interrupted PTY writes

## v0.1.3

- Correct the declared package version and add a check that release tags match it

## v0.1.2

- Wait for writability when a non-blocking terminal fills up
- Repaint in full after a failed presentation and handle wake-pipe errors
  without spinning the event loop
- Add Tab and Shift-Tab input and make terminal REP sequences opt-in
- Run the libc-free runtime verifier in CI
- Add PTY tests for raw mode, alternate-screen handling, keyboard input,
  resizing and restoration after signals and panics

## v0.1.1

- Improve terminal rendering performance
- Expand the consumer integration guide

## v0.1.0

- Add a small terminal library with display-width measurement, incremental
  keyboard decoding, styles and clipped screen writes
- Add raw terminal mode, alternate-screen handling, resize notifications and
  a blocking event loop
- Add retained rendering that repaints changed cells
- Add a keyboard-driven browser example and consumer documentation
- Add a runtime verifier for libc-free Linux builds and an MIT license
