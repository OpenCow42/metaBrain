"""Review and undo a multi-page wiki edit over both supported connections."""
import json
from pathlib import Path
import subprocess
import sys
import uuid

store = Path(sys.argv[1])
store.parent.mkdir(parents=True)
command = [*sys.argv[2:], "--store", str(store)]
root = "/projects/review"
topic = root + "/topic.md"
source = root + "/source.md"
index = root + "/index.md"
recent = root + "/_wiki/recent.md"

def run(*args, error=None):
    result = subprocess.run([*command, *map(str, args)], capture_output=True, text=True)
    if error is not None:
        assert result.returncode and error in result.stderr, (args, result.stderr)
        return
    assert result.returncode == 0, (args, result.stderr)
    return json.loads(result.stdout)

def file(name, data):
    path = store.parent / (name + ".json")
    path.write_text(json.dumps(data))
    return path

def doc(path, body):
    return {"path": {"rawValue": path}, "body": body, "metadata": {}, "tags": [], "references": []}

def commit(operation_id, docs):
    draft = {"operationID": operation_id, "project": {"rawValue": root}, "documents": docs}
    preview = run("operation", "inspect", file("draft", draft), "--check-citations")
    return run("operation", "apply", file("preview", preview))

def get(path):
    return run("get", path)

def select(action, operation_id, **kwargs):
    return run("operation", action, operation_id, "--project", root, **kwargs)

run("init", "--empty")
run("put", topic, "Policy\nBroad rule\n")
run("put", recent, "# Activity\n")
run("put", index, f"# Index\n[[{topic}]]\n")
first = run("operation", "changes", root)
assert first["missingFromCatalog"] == []
checkpoint = file("checkpoint", first["checkpoint"])
op = str(uuid.uuid4())
log = f"{root}/_wiki/operations/{op}.md"
receipt = commit(op, [doc(topic, "Policy\nQualified rule\n"), doc(source, "New source"),
                      doc(index, f"# Index\n[[{topic}]]\n[[{source}]]\n"), doc(log, "# Ingest"),
                      doc(recent, f"# Activity\n[[{log}]]\n")])
assert receipt["project"]["rawValue"] == root
assert [r["operationID"] for r in run("operation", "history", "--project", root)] == [receipt["operationID"]]
review = select("review", op)
change = review["changes"][0]
assert change["beforeVersion"] == 1 and change["after"]["currentVersion"] == 2
assert change["edits"] == [{"start":1,"removed":["Broad rule\n"],"inserted":["Qualified rule\n"]}]
changes = run("operation", "changes", root, "--since", checkpoint)
assert {item["after"]["path"]["rawValue"] for item in changes["changes"]} == {topic, source}
assert not run("operation", "changes", root, "--since", checkpoint, "--completed", op)["changes"]

early = select("undo", op)
run("put", topic, "Policy\nQualified rule\nHuman footer\n", "--body-only")
run("operation", "apply", file("early", early), error="changed")
changes = run("operation", "changes", root, "--since", checkpoint, "--completed", op)
assert [c["after"]["path"]["rawValue"] for c in changes["changes"]] == [topic]
preview = select("undo", op)
undo_file = file("undo", preview)
undo = run("operation", "apply", undo_file)
assert run("operation", "apply", undo_file) == undo
assert get(topic)["body"] == "Policy\nBroad rule\nHuman footer\n"
assert get(source)["metadata"]["wiki-status"] == "retired"
assert get(log)["version"] == 1 and get(recent)["body"].find(str(op)) >= 0
assert select("review", op)["correctedBy"] == undo["operationID"]
select("undo", op, error="Already corrected")
run("operation", "review", op, "--project", "/elsewhere", error="project identity")
for action in ("review", "undo"):
    select(action, "invalid", error="UUID")
run("operation", "changes", root, "--completed", "invalid", error="UUID")
