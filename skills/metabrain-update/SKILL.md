---
name: metabrain-update
description: Check or update an existing metaBrain installation, upgrade mb and mbd together, restart its daemon, or refresh bundled metaBrain skills for selected projects or agent hosts.
---

# Check the installation

- For an update check, report the installed CLI and daemon versions, the latest stable release, and the proposed changes. Apply the parts the user requested when they ask to update.
- Identify the target machine's OS, architecture, and install channel. Check every executable on `PATH` with `type -a mb mbd` on Unix or `Get-Command mb.exe,mbd.exe -All` in PowerShell. Identify the running daemon's executable, manager, config, and endpoint separately. Record whether it was running so you can restore that state.
- Check the [official latest release](https://github.com/OpenCow42/metaBrain/releases/latest) or run `gh release view --repo OpenCow42/metaBrain --json tagName,isDraft,isPrerelease,assets`. Select a published stable tag unless the user specifies another release. Pin downloads to that tag. Compare versions before installing and surface a missing compatible asset or a package channel that is behind GitHub.

# Download and update both binaries

Keep the existing installation channel. Homebrew and APT update both executables in one package. For portable installs, stage the full release before stopping the daemon. Read release notes for migration or rollback constraints and retain the prior package or portable directory until verification passes.

| Existing installation | Update |
| --- | --- |
| macOS 15+ with Homebrew | Run `brew update`, check the candidate for `OpenCow42/tap/mb` with `brew info OpenCow42/tap/mb`, then run `brew upgrade OpenCow42/tap/mb` when it offers the selected release. |
| macOS 15+ portable on Apple silicon or Intel | Download `mb-<version>-macos-universal.zip`. Verify the SHA-256, extract, and run `codesign --verify --strict` on each executable in `bin/`. Replace the `mb` and `mbd` pair together. |
| Ubuntu 24.04 or 26.04 with APT on amd64 or arm64 | Run `sudo apt update` and check `apt-cache policy metabrain`. If the configured official candidate matches, run `sudo apt install --only-upgrade metabrain=<candidate-version>` with the exact APT version. For a manual Debian package upgrade, verify the matching `metabrain_<version>_amd64.deb` or `metabrain_<version>_arm64.deb` and install the verified local file with `sudo apt install ./<file>.deb`. |
| Ubuntu portable | Download `mb-<version>-linux-x86_64.tar.gz` on amd64 or `mb-<version>-linux-aarch64.tar.gz` on arm64. Verify the SHA-256, extract, and replace the `bin/mb` and `bin/mbd` pair together. |
| Windows x64 portable | Download `metabrain-<version>-windows-x86_64.zip`, verify the SHA-256, and extract to a staging directory. Stop the running daemon before swapping the portable files. Keep `mb.exe`, `mbd.exe`, and the bundled runtime DLLs together at the existing executable location. |

For source installations, build the selected tag in a separate checkout and use the same install location and service binding. For a different or unsupported channel, identify its product-specific update mechanism or report the gap before switching channels.

If Homebrew refuses to write its trust store, use a private temporary directory as `XDG_CONFIG_HOME` for `brew trust --formula OpenCow42/tap/mb` and the upgrade command. This grants trust only to the metaBrain formula for that run and keeps the existing Homebrew settings in place. [Homebrew tap trust](https://docs.brew.sh/Tap-Trust)

For direct downloads, select the exact asset name from the release. Set `tag` and `asset` to the verified tag and filename, then run this in an empty staging directory. In PowerShell, use the same `gh` arguments with PowerShell variables for the tag and asset.

```sh
gh release download "$tag" --repo OpenCow42/metaBrain --pattern "$asset" --pattern "$asset.sha256"
```

Verify from that directory with `shasum -a 256 -c "$asset.sha256"` on macOS or `sha256sum -c "$asset.sha256"` on Linux. On Windows, compare `(Get-FileHash -LiteralPath $asset -Algorithm SHA256).Hash` with the first whitespace-delimited field in `Get-Content -LiteralPath "$asset.sha256"`. Stop on a missing checksum or mismatch. Check both staged executables with `mb version --no-server --no-release-check` and `mbd version` using their staged paths. For package-managed installs, check both immediately after the upgrade.

# Restart the existing daemon

Use the manager that owned the active daemon. For a portable swap, stop it before replacing the files, then use the start step. Preserve the service account, working directory, arguments, config, store path, and endpoint. Check the service's executable path after the upgrade. If it names an old versioned directory, back up the definition and retarget only the executable to the current stable path. Leave an inactive or CLI-only install in its existing state.

| Existing manager | Restart |
| --- | --- |
| macOS user LaunchAgent created by `mbd` | Inspect with `launchctl print "gui/$(id -u)/org.metabrain.mbd"`. Before unloading, validate the plist with `plutil -lint` and check its ownership and permissions. If the regular, user-owned plist is writable by group or others, remove those bits with `chmod go-w "$HOME/Library/LaunchAgents/org.metabrain.mbd.plist"`. Run `launchctl bootout "gui/$(id -u)/org.metabrain.mbd"`, then `launchctl bootstrap "gui/$(id -u)" "$HOME/Library/LaunchAgents/org.metabrain.mbd.plist"`. The plist starts the service at load. For a versioned Homebrew Cellar path, point the existing plist to the stable `opt/mb/bin/mbd` under that Homebrew prefix. |
| Linux systemd user unit created by `mbd` | Inspect with `systemctl --user cat mbd.service` and restart with `systemctl --user restart mbd.service`. For a portable swap, use `systemctl --user stop mbd.service` and `systemctl --user start mbd.service`. Run `systemctl --user daemon-reload` if the unit file changed. These commands preserve its enablement. |
| Windows Task Scheduler | Inspect the action for the existing task, named `metaBrain mbd` in the [autostart guide](https://github.com/OpenCow42/metaBrain/blob/main/docs/daemon-autostart.md#windows). Use `Stop-ScheduledTask -TaskName 'metaBrain mbd'`, wait for the prior process to exit, then use `Start-ScheduledTask -TaskName 'metaBrain mbd'` once the files are in place. Use the actual task name and path if customized. |
| Foreground or custom service | Stop and start through the original supervisor or terminal, reusing the original `mbd serve` arguments and working directory. |

Verify `mb version --no-server --no-release-check` and `mbd version` resolve to the intended installation. If the daemon was running, check manager status and run `mb version --server <existing-endpoint> --no-release-check --format json`. Allow a short startup window, then require `server.reachable` and the selected `server.currentTag`. Use the recorded socket or loopback URL. If startup fails, inspect the manager's error, then restore the previous package or portable directory and service binding when the release permits rollback. Verify the recovered endpoint before reporting the failure.

# Refresh only bundled metaBrain skills

Download `metabrain-skills-<version>.tar.gz` and its `.sha256` from the selected release. Verify it as above, including with PowerShell on Windows, then extract in staging. Use the extracted `skills/` directory as the canonical source. If an older release has no standalone bundle, use `skills/` from the matching official Git tag if available.

1. Select the project's `.agents/skills/` for Codex and `.claude/skills/` for Claude Code according to the existing installation or the user's selection. Use a user-wide skills directory only when that scope is requested. Use the canonical package names from the bundle as the allowlist. Preserve custom packages and unrelated host settings. Skip symlinked destination paths and report them.
2. Compare each selected skill directory recursively with the new package. Skip identical copies. Add missing packages in the selected scope. For a differing copy, compare it with its known previous upstream package. Replace it if it matches that baseline. For a local edit or an unknown baseline, show the diff and preserve the copy until the user chooses how to reconcile it.
3. Back up each copy you replace and stage the full new package with its scripts and references. Compare the destination with the inspected copy again before replacing it. Verify the resulting directories against the release. Retain installed skills absent from the new bundle unless the user requests removal.

The bundled `Scripts/install-skills.py --project <path>` previews additions for both project hosts. Its `--apply` adds missing packages and stops on a differing copy. Use it when both project hosts are in scope and the preview is clean, or use the per-package comparison for upgrades or single-host installs. See the [skill installation guide](https://github.com/OpenCow42/metaBrain/blob/main/docs/skills.md#install-into-a-project).

Report the installed tag, daemon endpoint and health when applicable, the skill destinations and packages refreshed, and any local copies awaiting reconciliation.
