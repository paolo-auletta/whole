"""Offline recovery probes for real tools. Only move caches inside a new temporary home."""
import os
from pathlib import Path
import re
import subprocess
from tempfile import TemporaryDirectory


def probe(tool, home, phase):
    root = Path(home)
    env = {"HOME": home, "PATH": os.environ["PATH"], "TMPDIR": home}

    def run(*args):
        return subprocess.check_output(args, cwd=root, env=env, stderr=subprocess.STDOUT, timeout=120).strip()

    if tool == "go":
        cache = root / "Library/Caches/go-build"
        env.update(GOCACHE=str(cache), GOPATH=str(root / "go"), GOENV="off",
                   GOTOOLCHAIN="local", GOPROXY="off", GOMAXPROCS="2", GOTELEMETRY="off")
        if phase != "after":
            (root / "main.go").write_text("package main\nfunc main(){println(42)}\n")
        sentinel = cache / "fuzz/example/seed"

        def exercise():
            run("go", "build", "-o", "sample", "main.go")
            assert run("./sample") == b"42"
            shards = [x for x in cache.iterdir() if re.fullmatch("[0-9a-f]{2}", x.name)]
            assert len(shards) == 256 and all(x.is_dir() for x in shards)
            assert any(x.is_file() for shard in shards for x in shard.iterdir())
            return shards
    else:
        cache = root / ".npm"
        env.update(npm_config_cache=str(cache), npm_config_offline="true", npm_config_audit="false",
                   npm_config_ignore_scripts="true", npm_config_update_notifier="false",
                   npm_config_userconfig=os.devnull, npm_config_globalconfig=str(root / "empty.npmrc"))
        if phase != "after":
            (root / "package.json").write_text('{"name":"whole-local-probe","version":"1.0.0"}')
            (root / "index.js").write_text("module.exports = 42;")
        sentinel = cache / "_npx/example/keep"
        if phase != "after":
            run("npm", "pack", "--silent")
            (root / "consumer").mkdir()
            (root / "consumer/package.json").write_text('{"private":true}')
            run("npm", "install", "--prefix", "consumer", "./whole-local-probe-1.0.0.tgz")

        def exercise():
            assert run("node", "-p", "require('./consumer/node_modules/whole-local-probe')") == b"42"
            run("npm", "cache", "add", "./whole-local-probe-1.0.0.tgz")
            run("npm", "cache", "verify")
            assert any(x.is_file() for x in (cache / "_cacache/content-v2").rglob("*"))
            return [cache / "_cacache"]

    version = run(tool, "version" if tool == "go" else "--version").decode()
    if phase == "after":
        assert sentinel.read_bytes() == b"keep"
        if tool == "go":
            assert not any(re.fullmatch("[0-9a-f]{2}", x.name) for x in cache.iterdir())
        else:
            assert not (cache / "_cacache").exists()
        exercise()
        assert sentinel.read_bytes() == b"keep"
        return
    targets = exercise()
    sentinel.parent.mkdir(parents=True, exist_ok=True)
    sentinel.write_bytes(b"keep")
    if phase == "before":
        return
    for target in targets:
        target.rename(root / target.name)
    assert set(exercise()) == set(targets)
    assert sentinel.read_bytes() == b"keep"
    print(version if tool == "go" else "npm " + version, "regenerated:", len(targets), "sentinel preserved")


if __name__ == "__main__":
    for name in ("go", "npm"):
        with TemporaryDirectory(prefix="whole-regeneration-") as home:
            probe(name, home, "standalone")
