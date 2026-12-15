#!/usr/bin/env python3
"""Find all case-equivalent sibling paths in an mb list --format json response."""

import argparse
import json
import sys

sys.dont_write_bytecode = True
from connection import name_key


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("name", help="One child name to look for in the listed parent")
    args = parser.parse_args()
    if args.name in ("", ".", "..") or "/" in args.name or "\\" in args.name:
        parser.error("supply one child name")
    try:
        rows = json.load(sys.stdin)
        if not isinstance(rows, list):
            raise ValueError("expected an array from mb list --format json")
        folded = name_key(args.name)
        matches = [row["path"] for row in rows if name_key(row["name"]) == folded]
        print(json.dumps(matches, ensure_ascii=False))
    except (KeyError, TypeError, ValueError, AttributeError) as error:
        parser.exit(1, f"Unable to read directory listing: {error}\n")


if __name__ == "__main__":
    main()
