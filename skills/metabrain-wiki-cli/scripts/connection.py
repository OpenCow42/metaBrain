#!/usr/bin/env python3
"""Resolve a wiki binding and, when enabled, discover projects on a shared server."""

import argparse
import json
from pathlib import Path
import re
import subprocess
import unicodedata


PROJECTS = "/projects"
CATALOG_NAME = "_catalog.json"
CATALOG = PROJECTS + "/" + CATALOG_NAME


def check_path(path):
    if (not isinstance(path, str) or not path.startswith("/") or "\\" in path
            or any(part in ("", ".", "..") for part in path.split("/")[1:])):
        raise ValueError("use a normalized virtual path below /")
    return path


def unique_object(pairs):
    result = dict(pairs)
    if len(result) != len(pairs):
        raise ValueError("duplicate JSON object key")
    return result


def invalid_constant(constant):
    raise ValueError(f"invalid JSON constant {constant}")


def name_key(name):
    return unicodedata.normalize("NFC", unicodedata.normalize("NFC", name).casefold())


def project_name(path):
    prefix = PROJECTS + "/"
    if path.startswith(prefix):
        name = path[len(prefix):]
        if valid_project_name(name):
            return name
    return None


def valid_project_name(name):
    return (isinstance(name, str) and name not in ("", ".", "..")
            and name == name.strip() and "/" not in name and "\\" not in name
            and name_key(name) != CATALOG_NAME
            and not any(unicodedata.category(char) in ("Cc", "Cs") for char in name))


def overlaps_personal(project, personal):
    if personal is None:
        return False
    path, owner = name_key(project) + "/", name_key(personal) + "/"
    return path.startswith(owner) or owner.startswith(path)


def remote_options(server, token_file):
    # mb checks the origin, TLS and token permissions. Never echo a URL with credentials.
    if not isinstance(server, str) or not re.fullmatch(
            r"https://(?:[a-zA-Z0-9.-]+|\[[0-9a-fA-F:]+\])(?::[0-9]+)?/?", server):
        raise ValueError("expected an HTTPS origin without credentials or a path")
    if not isinstance(token_file, str) or not (token_file.startswith("~/") or Path(token_file).is_absolute()):
        raise ValueError("expected an absolute token file path or ~/path")
    return ["--server", server, "--token-file", str(Path(token_file).expanduser())]


def load_config():
    path = Path.home() / ".metabrain" / "remote.metabrain"
    try:
        if path.is_symlink():
            raise ValueError("use a regular remote.metabrain file in your home directory")
        config = json.loads(path.read_text(encoding="utf-8"), object_pairs_hook=unique_object)
    except FileNotFoundError:
        config = {"version": 1, "remotes": {}, "projects": {}}
    if (not isinstance(config, dict)
            or set(config) - {"version", "personal", "projects", "remotes", "sharedProjects"}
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
    if "sharedProjects" in config:
        shared = config["sharedProjects"]
        if (not isinstance(shared, dict) or set(shared) != {"remote"}
                or not isinstance(shared["remote"], str) or shared["remote"] not in profiles):
            raise ValueError("sharedProjects needs a known remote")
    return config, profiles


def binding_result(project, target, binding, profiles):
    if target is None:
        target = binding.get("default", "remote") if binding else "local"
    if target == "local":
        return {"project": project, "target": "local"}
    if not binding:
        raise ValueError("no remote configured for this exact wiki root")
    name = binding["remote"]
    return {"project": project, "target": "remote", "remote": name, "options": profiles[name]}


def read_document_json(read, path):
    try:
        document = read("get", path)
        if (not isinstance(document, dict) or document.get("path") != path
                or not isinstance(document.get("body"), str)):
            raise ValueError("expected the exact document and a JSON body")
        return json.loads(document["body"], object_pairs_hook=unique_object, parse_constant=invalid_constant)
    except ValueError as error:
        raise ValueError(f"{path}: {error}") from error


def catalog_root(read, requested):
    catalog = read_document_json(read, CATALOG)
    if (not isinstance(catalog, dict) or set(catalog) != {"version", "projects"}
            or type(catalog["version"]) is not int or catalog["version"] != 1
            or not isinstance(catalog["projects"], dict)):
        raise ValueError(f"{CATALOG}: expected version 1 with a projects object")
    names = {}
    for root, aliases in catalog["projects"].items():
        name = project_name(root)
        if (name is None or not isinstance(aliases, list)
                or not all(valid_project_name(alias) for alias in aliases)):
            raise ValueError(f"{CATALOG}: expected exact /projects roots and single-component aliases")
        for label in (name, *aliases):
            key = name_key(label)
            other = names.setdefault(key, root)
            if other != root:
                raise ValueError(f"{CATALOG}: ambiguous project names for {other} and {root}")
    return names.get(name_key(requested))


def verify_registered_wiki(read, root):
    listing = read("list", PROJECTS)
    if not isinstance(listing, list) or not all(
            isinstance(row, dict) and isinstance(row.get("path"), str) for row in listing):
        raise ValueError(f"{PROJECTS}: expected a directory listing")
    matches = [row for row in listing if name_key(row["path"]) == name_key(root)]
    if len(matches) > 1:
        paths = ", ".join(sorted(row["path"] for row in matches))
        raise ValueError(f"{root}: ambiguous shared project folders: {paths}")
    if (not matches or matches[0]["path"] != root or matches[0].get("hasChildren") is not True
            or matches[0].get("documentID") is not None):
        raise ValueError(f"{root}: registered project has no exact wiki folder on the shared server")
    path = root + "/_wiki/config.json"
    config = read_document_json(read, path)
    if (not isinstance(config, dict) or type(config.get("version")) is not int or config["version"] != 1
            or config.get("mode") not in ("generic", "lyt", "para", "zettelkasten")):
        raise ValueError(f"{path}: expected wiki configuration version 1 with a recognized mode")


def resolve(project, target, mb="mb"):
    if project is not None:
        check_path(project)
        if target == "local":
            return {"project": project, "target": "local"}

    config, profiles = load_config()
    personal = config.get("personal")
    if project is None:
        if personal is None:
            raise ValueError("no personal binding configured; select the owner's wiki explicitly")
        return binding_result(personal, target, config["projects"].get(personal), profiles)

    binding = config["projects"].get(project)
    shared = config.get("sharedProjects")
    name = project_name(project)
    if binding or shared is None or name is None or overlaps_personal(project, personal):
        return binding_result(project, target, binding, profiles)

    read = command_reader(mb, profiles[shared["remote"]])
    canonical = catalog_root(read, name)
    if canonical is None:
        if target == "remote":
            raise ValueError(f"{project}: project is unregistered in the shared catalog")
        return {"project": project, "target": "local", "registration": "unregistered"}
    if overlaps_personal(canonical, personal):
        raise ValueError("shared project name overlaps the configured personal wiki; select it explicitly")

    binding = config["projects"].get(canonical)
    if binding:
        return binding_result(canonical, target, binding, profiles)
    verify_registered_wiki(read, canonical)
    return binding_result(canonical, target, shared, profiles)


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
    return command_reader(mb, options)


def command_reader(mb, options):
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
    scope.add_argument("--project", help="Virtual wiki root or /projects/<shared project alias>")
    scope.add_argument("--personal", action="store_true", help="Select the configured personal wiki")
    parser.add_argument("--target", choices=("local", "remote"), help="Override the configured default")
    parser.add_argument("--mb", default="mb", help="mb executable for shared project discovery")
    args = parser.parse_args()
    try:
        print(json.dumps(resolve(args.project, args.target, args.mb)))
    except (OSError, RuntimeError, ValueError) as error:
        parser.exit(1, f"Cannot resolve wiki connection: {error}\n")


if __name__ == "__main__":
    main()
