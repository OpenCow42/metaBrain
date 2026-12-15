"""Use the published fixture with a disposable Docker client in place of proot."""
from pathlib import Path
import runpy

fixture = Path("fixture.py").read_text()
start = fixture.index('                if read.returncode and shutil.which("proot"):')
end = fixture.index('                if read.returncode or json.loads', start)
docker = '''                if read.returncode:
                    exe = str(mb[0])
                    mb = ["docker", "run", "--rm", "--network", "host",
                          "-e", "METABRAIN_REMOTE", "-e", "METABRAIN_TOKEN_FILE",
                          "-v", f"{exe}:/usr/local/bin/mb:ro",
                          "-v", f"{token_file}:{token_file}:ro",
                          "-v", f"{cert}:/etc/ssl/certs/ca-certificates.crt:ro",
                          "swift:6.3.2-noble", "/usr/local/bin/mb"]
                    read = cli([*mb, *options, "get", NOTE], environment=trusted)
'''
Path("docker-fixture.py").write_text(fixture[:start] + docker + fixture[end:])
runpy.run_path("docker-fixture.py", run_name="__main__")
