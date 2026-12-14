#!/usr/bin/env python3
"""Compare current notes across two pinned wikis. Print a worklist without note bodies."""

import argparse
from collections import defaultdict
import hashlib
import json
from pathlib import Path
import sys

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "metabrain-wiki-cli/scripts"))
from connection import check_path, pinned_reader


def inventory(read, root, paths):
    # dump omits claims, sourceProfile and sourceCapture. Read complete selected notes.
    notes = {}
    for entry in read("list", root, "--recursive"):
        if "documentID" not in entry:
            continue
        path = check_path(entry["path"])
        if not path.startswith(root + "/"):
            raise ValueError("listing escaped the selected project")
        relative = path[len(root) + 1:].casefold().split("/")
        if relative == ["index.md"] or "_wiki" in relative or relative[-1] == "agents.md":
            continue
        if paths and not any(path == p or path.startswith(p + "/") for p in paths):
            continue
        note = read("get", path)
        if note["path"] != path or note["documentID"] != entry["documentID"] or path in notes:
            raise ValueError("wiki changed during comparison; repeat the inventory")
        notes[path] = note
    return notes


def match_keys(path, note):
    yield "case", path.casefold()
    yield "documentID", note["documentID"]
    if note["body"].strip():
        yield "body", hashlib.sha256(note["body"].encode("utf-8")).hexdigest()
    if note.get("title"):
        yield "title", note["title"].casefold()
    if note.get("sourceCapture"):
        capture = note["sourceCapture"]
        yield "capture", (capture["origin"], capture["blob"]["sha256"])


def compare(local, remote):
    rows = []
    matches = defaultdict(lambda: {"local": [], "remote": []})
    for path in sorted(local.keys() | remote.keys()):
        row = {"path": path}
        for side, wiki in (("local", local), ("remote", remote)):
            if path in wiki:
                note = wiki[path]
                row[side] = {"documentID": note["documentID"], "version": note["version"]}
                for key in match_keys(path, note):
                    matches[key][side].append(path)
        if path not in remote:
            row["state"] = "localOnly"
        elif path not in local:
            row["state"] = "remoteOnly"
        else:
            left, right = local[path], remote[path]
            fields = (left.keys() | right.keys()) - {"documentID", "path", "version", "createdAt", "updatedAt"}
            changed = sorted(k for k in fields if left.get(k) != right.get(k))
            row["state"] = "different" if changed else "same"
            if changed:
                row["fields"] = changed
        rows.append(row)
    hints = [{"reason": reason, **paths} for (reason, _), paths in matches.items()
             if paths["local"] and paths["remote"] and len(set(paths["local"] + paths["remote"])) > 1]
    return {"rows": rows, "possibleMatches": hints}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--mb", default="mb")
    parser.add_argument("--project", required=True)
    parser.add_argument("--path", action="append", default=[], help="Limit both sides to this note or subtree")
    parser.add_argument("--local-store", required=True)
    local = parser.add_mutually_exclusive_group(required=True)
    local.add_argument("--local-direct", action="store_true")
    local.add_argument("--local-server")
    parser.add_argument("--server", required=True, help="Pinned shared HTTPS origin")
    parser.add_argument("--token-file", required=True)
    args = parser.parse_args()
    try:
        root = check_path(args.project)
        if any(not check_path(path).startswith(root + "/") for path in args.path):
            raise ValueError("each --path must be inside the project")
        here = pinned_reader(args.mb, args.local_store, args.local_server, args.local_direct)
        there = pinned_reader(args.mb, server=args.server, token_file=args.token_file)
        result = compare(inventory(here, root, args.path), inventory(there, root, args.path))
        print(json.dumps({"project": root, "paths": args.path, **result}, ensure_ascii=False))
    except (KeyError, OSError, RuntimeError, TypeError, ValueError) as error:
        parser.exit(1, f"Comparison incomplete: {error}\n")


if __name__ == "__main__":
    main()
