# Develop metaBrain

The Swift package exposes the `MetaBrainCore` library, the `mb` CLI, and
the `mbd` daemon. Shared behavior belongs in `MetaBrainCore`. The CLI and
daemon share transport types through the internal `MetaBrainServerSupport`
target. See [architecture](../ARCHITECTURE.md) for the store and process model
and [complexity](../COMPLEXITY.md) for command costs.

## Build and test

Run the normal checks before handing off implementation work:

```bash
swift build
swift test
git diff --check
```

Run `bash Scripts/check-coverage.sh` to verify line coverage in each of the four Swift targets. The default target is 100%. For an explicitly agreed exception, `--minimum 95` sets a per-target floor for that run. The report includes every missed line count.

The project also has deeper coverage, smoke-test, fuzzing, benchmark, and
release workflows for maintainers. Maintainer smoke tests use `ripgrep`. See
[the release guide](../RELEASING.md) and [repository guidelines](../AGENTS.md).

To measure Markdown citation performance, build the release binaries and save a
report. The default run measures latency and response bytes at 1, 32, and 256
links in both direct and daemon mode.

```bash
swift build -c release
python3 Benchmarks/citation-performance.py > citation-report.json
```

The [citation benchmark guide](citation-performance.md) describes the four
workloads and records a baseline for comparison.

## Check daemon performance and concurrency

For a local serial CLI comparison between direct LevelDB command execution and
daemon-backed command execution, build release binaries and run:

```bash
swift build -c release
Tests/MetaBrainCLITests/cli-server-performance.sh
```

For daemon-backed concurrent CLI read/write coverage, build the debug binaries
and run:

```bash
swift build
Tests/MetaBrainCLITests/cli-server-concurrency.sh
```
