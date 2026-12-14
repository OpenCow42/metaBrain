#!/usr/bin/env python3
"""Resolve a machine's wiki binding without opening a store, token or network connection."""

import argparse
import json
from pathlib import Path
import re
import subprocess


def check_path(path):
    if (not isinstance(path, str) or not path.startswith("/") or "\\" in path
            or any(part in ("", ".", "..") for part in path.split("/")[1:])):
        raise ValueError("use a normalized virtual path below /")
    return path


def unique_object(pairs):
    result = dict(pairs)
    if len(result) != len(pairs):
        raise ValueError("duplicate key in remote.metabrain")
    return result


def remote_options(server, token_file):
    # mb checks the origin, TLS and token permissions. Never echo a URL with credentials.
    if not isinstance(server, str) or not re.fullmatch(
            r"https://(?:[a-zA-Z0-9.-]+|\[[0-9a-fA-F:]+\])(?::[0-9]+)?/?", server):
        raise ValueError("expected an HTTPS origin without credentials or a path")
    if not isinstance(token_file, str) or not (token_file.startswith("~/") or Path(token_file).is_absolute()):
        raise ValueError("expected an absolute token file path or ~/path")
    return ["--server", server, "--token-file", str(Path(token_file).expanduser())]


def resolve(project, target):
    if project is not None:
        check_path(project)
        if target == "local":
            return {"project": project, "target": "local"}
    path = Path.home() / ".metabrain" / "remote.metabrain"
    try:
        if path.is_symlink():
            raise ValueError("use a regular remote.metabrain file in your home directory")
        config = json.loads(path.read_text(encoding="utf-8"), object_pairs_hook=unique_object)
    except FileNotFoundError:
        config = {"version": 1, "remotes": {}, "projects": {}}
    if (not isinstance(config, dict) or set(config) - {"version", "personal", "projects", "remotes"}
            or type(config.get("version")) is not int or config["version"] != 1
            or not isinstance(config.get("projects"), dict) or not isinstance(config.get("remotes"), dict)):
        raise ValueError("expected version 1 with projects and remotes in remote.metabrain")

    profiles = {}
    for name, profile in config["remotes"].items():
        if (not re.fullmatch(r"[a-zA-Z0-9_-]+", name) or not isinstance(profile, dict)
                or set(profile) != {"server", "tokenFile"}):
            raise ValueError("expected a named remote with server and tokenFile")
        profiles[name] = remote_options(profile["server"], profile["tokenFile"])
    for root, binding in config["projects"].items():
        check_path(root)
        if (not isinstance(binding, dict) or set(binding) - {"remote", "default"}
                or not isinstance(binding.get("remote"), str) or binding["remote"] not in profiles
                or binding.get("default", "remote") not in ("local", "remote")):
            raise ValueError("each project needs a known remote and optional local or remote default")
    if "personal" in config:
        check_path(config["personal"])
    if project is None:
        project = config.get("personal")
        if not project:
            raise ValueError("no personal binding configured; select the owner's wiki explicitly")

    binding = config["projects"].get(project)
    if target is None:
        target = binding.get("default", "remote") if binding else "local"
    if target == "local":
        return {"project": project, "target": "local"}
    if not binding:
        raise ValueError("no remote configured for this exact wiki root")
    name = binding["remote"]
    return {"project": project, "target": "remote", "remote": name, "options": profiles[name]}


def add_connection(parser):
    """Helpers always receive an explicit pin, even when the working directory changes."""
    parser.add_argument("--mb", default="mb")
    parser.add_argument("--store")
    group = parser.add_mutually_exclusive_group(required=True)
    group.add_argument("--no-server", action="store_true")
    group.add_argument("--server")
    parser.add_argument("--token-file")
    parser.add_argument("--project", required=True)


def reader(args):
    check_path(args.project)
    return pinned_reader(args.mb, args.store, args.server, args.no_server, args.token_file)


def pinned_reader(mb, store=None, server=None, no_server=False, token_file=None):
    if (server is not None) == no_server:
        raise ValueError("choose a server or direct access")
    if token_file is not None:
        if store is not None or no_server:
            raise ValueError("omit --store and --no-server for an HTTPS remote")
        options = remote_options(server, token_file)
    else:
        if not store or not Path(store).is_dir():
            raise ValueError("select an existing local store or use --server with --token-file")
        if server is not None and (not server or server == "auto" or server.lower().startswith("https:")):
            raise ValueError("pin a local endpoint or use HTTPS with --token-file and without --store")
        options = ["--store", store] + (["--no-server"] if no_server else ["--server", server])

    def read(*arguments):
        result = subprocess.run([mb, *options, *arguments, "--format", "json"],
                                capture_output=True, text=True, encoding="utf-8")
        if result.returncode:
            raise ValueError(result.stderr.strip() or "mb command failed")
        return json.loads(result.stdout)

    return read


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    scope = parser.add_mutually_exclusive_group(required=True)
    scope.add_argument("--project", help="Exact virtual wiki root")
    scope.add_argument("--personal", action="store_true", help="Select the configured personal wiki")
    parser.add_argument("--target", choices=("local", "remote"), help="Override the configured default")
    args = parser.parse_args()
    try:
        print(json.dumps(resolve(args.project, args.target)))
    except (OSError, RuntimeError, ValueError) as error:
        parser.exit(1, f"Cannot resolve wiki connection: {error}\n")


if __name__ == "__main__":
    main()
