# metaBrain

[![Swift Package Index](https://img.shields.io/endpoint?url=https://swiftpackageindex.com/api/packages/OpenCow42/metaBrain/badge?type=swift-versions)](https://swiftpackageindex.com/OpenCow42/metaBrain)
[![Swift Package Index](https://img.shields.io/endpoint?url=https://swiftpackageindex.com/api/packages/OpenCow42/metaBrain/badge?type=platforms)](https://swiftpackageindex.com/OpenCow42/metaBrain)

metaBrain gives AI agents and tools a local, searchable memory. Save a project
decision today and find the original note in a later session.

## Quickstart

Install `mb` for [macOS][macos], [Ubuntu][ubuntu], or [Windows][windows].
You can also [build from source][source].

In a new directory outside any existing metaBrain workspace, run these
commands to create a store, save a decision, and find it by its contents.

```sh
mb init
mb put /decisions/backups.md "Keep daily backups for seven days."
mb search "daily backups" --path-prefix /decisions --format text
```

Search returns `/decisions/backups.md`. Run `mb get /decisions/backups.md`
to read the note. The store lives in `.metabrain/` in that directory.

## Use metaBrain with Codex or Claude Code

Install the skills in your project to set up a wiki, save decisions, and
answer questions with citations to the original notes. You can also create a
personal profile wiki to consult across projects. On multiple machines,
[look up shared projects in one server catalog](docs/skills.md#use-the-same-wikis-on-several-machines),
compare local copies with the server, and consolidate their knowledge.

**[Set up the Codex and Claude Code skills][skills]**

## Documentation

- [Work with notes][cli] to choose a store, edit notes, and browse version history.
- [Find and cite evidence][evidence] to reopen an exact passage and check links.
- [Browse with MetaBrainExplorer][explorer] to view notes, links, and citations
  in the optional macOS app.
- [Work with project wikis from the CLI][wiki] to review multi-note changes and
  preserve original files.
- [Run the local daemon][daemon] to share a store across tools, or
  [start it at login][autostart].
- [Share one existing database over HTTPS](docs/remote-access.md) with
  `mbd share`, a reverse proxy, and the CLI or MetaBrainExplorer.
- [Develop metaBrain][development] or explore the [Swift library and store
  architecture][architecture]. See the [manifesto][manifesto] for the project goals.

## License

metaBrain is licensed under the BSD 3-Clause License. See [LICENSE](LICENSE)
for the license and third-party notices.

[macos]: https://github.com/OpenCow42/metaBrain/blob/main/docs/install.md#macos
[ubuntu]: https://github.com/OpenCow42/metaBrain/blob/main/docs/install.md#ubuntu
[windows]: https://github.com/OpenCow42/metaBrain/blob/main/docs/install.md#windows
[source]: https://github.com/OpenCow42/metaBrain/blob/main/docs/install.md#build-from-source
[skills]: https://github.com/OpenCow42/metaBrain/blob/main/docs/skills.md#install-into-a-project
[cli]: https://github.com/OpenCow42/metaBrain/blob/main/docs/cli.md
[evidence]: https://github.com/OpenCow42/metaBrain/blob/main/docs/evidence.md
[explorer]: https://apps.apple.com/app/id6773046596
[wiki]: https://github.com/OpenCow42/metaBrain/blob/main/docs/wiki-operations.md
[daemon]: https://github.com/OpenCow42/metaBrain/blob/main/SERVER.md#run-the-daemon
[autostart]: https://github.com/OpenCow42/metaBrain/blob/main/docs/daemon-autostart.md
[development]: https://github.com/OpenCow42/metaBrain/blob/main/docs/development.md
[architecture]: https://github.com/OpenCow42/metaBrain/blob/main/ARCHITECTURE.md
[manifesto]: https://github.com/OpenCow42/metaBrain/blob/main/MANIFESTO.md
