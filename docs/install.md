# Install metaBrain

Choose [macOS](#macos), [Ubuntu](#ubuntu), [Windows](#windows), or
[build from source](#build-from-source). The packages include the `mb` CLI
and the optional `mbd` local daemon.

## macOS

On macOS 15 or newer, install from the OpenCow42 Homebrew tap.

```sh
brew tap OpenCow42/tap
brew install mb
```

## Ubuntu

The APT package is available for Ubuntu 24.04 and 26.04 on amd64 and arm64.
Choose the command that matches your Ubuntu release.

Ubuntu 24.04

```sh
echo 'deb [trusted=yes] https://opencow42.github.io/apt-repo ubuntu24.04 main' | sudo tee /etc/apt/sources.list.d/opencow.list
```

Ubuntu 26.04

```sh
echo 'deb [trusted=yes] https://opencow42.github.io/apt-repo ubuntu26.04 main' | sudo tee /etc/apt/sources.list.d/opencow.list
```

Then install the package.

```sh
sudo apt update
sudo apt install metabrain
```

The repository uses `trusted=yes` because its APT metadata is unsigned. You can
also download the matching `.deb` and its SHA-256 checksum from
[GitHub Releases](https://github.com/OpenCow42/metaBrain/releases).

## Windows

1. Download the `metabrain-<version>-windows-x86_64.zip` asset and its
   `.sha256` file from [GitHub Releases](https://github.com/OpenCow42/metaBrain/releases).
   Compare the checksum with the output of `Get-FileHash -Algorithm SHA256`
   run on the downloaded ZIP.
2. Extract the archive and keep `mb.exe`, `mbd.exe`, and the bundled runtime
   DLLs in the same directory.
3. Add that directory to your user `PATH` and open a new PowerShell window.
   Run `mb --help` to verify the CLI is available.

## Build from source

Install Swift 6.3 or newer and run this from a checkout of the repository.

```sh
swift build
```

Add the build output directory to your `PATH` or run the binaries from that
directory. Use `swift build --show-bin-path` to find it. For the Windows
toolchain and Visual Studio setup, see [Windows builds](../RELEASING.md#windows-release).

## Next steps

Run `mb --help` to check your install, then try the
[quickstart](../README.md#quickstart) or
[set up the Codex or Claude Code skills](skills.md#install-into-a-project).

The packages install the daemon binary. To run it in the foreground or start
it at login, see [daemon usage](../SERVER.md#run-the-daemon) and
[daemon autostart](daemon-autostart.md).

For an existing installation, use the [metaBrain updater skill](skills.md#update-an-existing-installation) to check the release, upgrade `mb` and `mbd` together, restart the active daemon, and refresh the bundled skills.
