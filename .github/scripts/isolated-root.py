"""Run trusted CLI calls with the test certificate under an empty per-test root.

The arm64 runner's proot exits with SIGSEGV when tracing Swift. This fixture
copies only the packaged executable, its runtime libraries and test inputs.
"""
from pathlib import Path
import re
import shutil
import subprocess


def isolated_client(work, exe, cert, token):
    root = work / "test-root"
    def copy(source, target):
        destination = root / str(target).lstrip("/")
        destination.parent.mkdir(exist_ok=True, parents=True)
        shutil.copyfile(source, destination)
        shutil.copymode(source, destination)
    copy(exe, exe)
    copy(token, token)
    copy(cert, cert)
    copy(cert, "/etc/ssl/certs/ca-certificates.crt")
    libraries = subprocess.check_output(["ldd", exe], text=True)
    for path in re.findall(r"(/\S+) \(0x", libraries):
        copy(path, path)
    for path in ["/etc/hosts", "/etc/nsswitch.conf", "/etc/passwd", "/etc/group"]:
        copy(path, path)
    return ["chroot", str(root), str(exe)]
