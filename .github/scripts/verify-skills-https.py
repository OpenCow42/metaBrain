"""Exercise the pinned release's helpers inside its disposable trusted HTTPS fixture."""
from pathlib import Path

fixture = Path("Scripts/test-remote-access.py").read_text()
marker = '                trusted.update(METABRAIN_REMOTE=origin, METABRAIN_TOKEN_FILE=str(token_file))'
assert fixture.count(marker) == 1
checks = r'''
                import shlex
                tools = Path.cwd() / "skills"
                client = work / "trusted-mb"
                client.write_text("#!/bin/sh\nexec " + shlex.join(list(map(str, mb))) + ' "$@"\n')
                client.chmod(0o700)
                machine = work / ".metabrain"
                machine.mkdir(exist_ok=True)
                (machine / "remote.metabrain").write_text(json.dumps({
                    "version": 1, "personal": "/notes", "projects": {"/notes": {"remote": "mine"}},
                    "remotes": {"mine": {"server": origin, "tokenFile": str(token_file)}}}))
                def helper(name, *args):
                    return json.loads(cli([sys.executable, tools / name, *args], environment=trusted).stdout)
                profile = helper("metabrain-wiki-cli/scripts/connection.py", "--personal")
                assert profile["options"] == list(map(str, options))
                pin = [*profile["options"], "--mb", client, "--project", profile["project"]]
                mirror = work / "mirror.leveldb"
                cli([binaries / "mb", "--no-server", "--store", mirror, "put", NOTE, "original"])
                def compare():
                    return helper("metabrain-reconcile/scripts/compare.py", *pin,
                                  "--local-direct", "--local-store", mirror)["rows"]
                assert compare()[0]["fields"] == ["tags"]
                assert "native" in helper("metabrain-wiki-lint/scripts/lint.py", *pin)
                assert helper("metabrain-wiki-fold/scripts/select-fold.py", *pin)["shortfall"] == 16
                print("Verified profile resolution, remote lint, fold and two-store comparison over trusted HTTPS")
                project = "/projects/SwiftDemo"
                catalog = {"version": 1, "projects": {project: ["demo"]}}
                cli([*mb, *options, "put", "/projects/_catalog.json", json.dumps(catalog)], environment=trusted)
                cli([*mb, *options, "put", project + "/_wiki/config.json",
                     json.dumps({"version": 1, "mode": "generic"})], environment=trusted)
                machine_config = machine / "remote.metabrain"
                settings = json.loads(machine_config.read_text())
                settings["sharedProjects"] = {"remote": "mine"}
                machine_config.write_text(json.dumps(settings))
                def resolve(root, *extra):
                    return helper("metabrain-wiki-cli/scripts/connection.py", "--mb", client, "--project", root, *extra)
                started = time.monotonic()
                discovered = resolve("/projects/DEMO")
                elapsed = time.monotonic() - started
                assert discovered == resolve(project)
                assert discovered["project"] == project and discovered["target"] == "remote"
                assert discovered["options"] == list(map(str, options))
                assert resolve("/projects/DEMO", "--target", "local", "--mb", work / "nonexistent") == {
                    "project": "/projects/DEMO", "target": "local"}
                assert resolve("/projects/Unregistered") == {
                    "project": "/projects/Unregistered", "target": "local", "registration": "unregistered"}
                assert helper("metabrain-wiki-cli/scripts/connection.py", "--personal") == profile
                print(f"Verified canonical project, alias, local override, unregistered and personal discovery over HTTPS ({elapsed:.3f}s).")
'''
fixture = fixture.replace(marker, checks + marker)
marker = '                print("Verified trusted CLI flags'
assert fixture.count(marker) == 1
fixture = fixture.replace(marker, '''                live = compare()[0]
                assert live["remote"]["version"] == 2 and live["local"]["version"] == 1
                assert live["fields"] == ["body", "tags"]
                print("Verified remote updates are visible without changing the local store")
''' + marker)
exec(compile(fixture, "Scripts/test-remote-access.py", "exec"))
