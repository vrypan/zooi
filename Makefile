ZIG ?= zig

# Enumerate consumer sources so formatting never descends into fetched packages.
FMT_SOURCES := build.zig build.zig.zon src bench examples/*.zig \
	examples/minimal/build.zig examples/minimal/build.zig.zon examples/minimal/src test

.DEFAULT_GOAL := build
.PHONY: build test test-unit benchmark verify version-check fmt fmt-check check clean

build:
	$(ZIG) build

# Everything, PTY suite included. The PTY tests drive the installed example
# through a real terminal, so they need a system that can allocate one; they
# skip rather than fail where it cannot.
test:
	$(ZIG) build test-all

test-unit:
	$(ZIG) build test

benchmark:
	$(ZIG) build benchmark -Doptimize=ReleaseFast

# Standalone runtime check, for pasting back from an unusual terminal.
verify:
	$(ZIG) build verify && ./zig-out/bin/zooi-verify

# Check that a release tag matches build.zig.zon before pushing it:
# make version-check TAG=v0.4.0
version-check:
	@tools/check-version.sh $(TAG)

fmt:
	$(ZIG) fmt $(FMT_SOURCES)

fmt-check:
	$(ZIG) fmt --check $(FMT_SOURCES)

# The gates every change has to pass.
check: fmt-check test

clean:
	rm -rf zig-out .zig-cache
