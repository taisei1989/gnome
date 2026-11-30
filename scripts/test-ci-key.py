"""Exercise scripts/ci-key.sh in a throwaway Git repository. Nothing leaves the machine."""
import os
from pathlib import Path
import subprocess
import tempfile

script = Path(__file__).resolve().parent / "ci-key.sh"
jobs = ["lint", "swift", "conformance", "app"]
everything = set(jobs)
no_app = {"lint", "swift", "conformance"}
files = [
    "Package.swift", "Package.resolved", "Makefile", ".github/workflows/ci.yml", ".github/workflows/release.yml",
    "scripts/ci-key.sh", "scripts/other.sh", "tools/repo-checks/main.swift",
    "apps/macos/Gnome/App.swift", "apps/macos/Gnome.xcodeproj/project.pbxproj", "apps/macos/AGENTS.md",
    "apps/mcp/Sources/gnome-mcp/main.swift", "packages/X/Sources/s.swift", "packages/X/Tests/t.swift",
    "packages/X/AGENTS.md", "packages/X/CLAUDE.md", "packages/X/README.md",
    "docs/adr/x.md", "docs/ARCHITECTURE.md", "docs/GOOGLE.md", "docs/MIGRATION.md", "docs/DIVERGENCES.md",
    "docs/spec/a.md", "conformance/palette.json", "conformance/README.md", "conformance/goldens/g.txt",
    ".claude/settings.json", "README.md", "AGENTS.md",
]
# path edited -> the jobs whose key must change, with the reason the case exists
cases = [
    ("docs/adr/x.md", {"lint"}, "an ADR is prose no build or test reads"),
    ("docs/adr/new.md", {"lint"}, "a new ADR is prose too"),
    ("docs/ARCHITECTURE.md", {"lint"}, "excluded prose"),
    ("docs/GOOGLE.md", {"lint"}, "excluded prose"),
    ("AGENTS.md", {"lint"}, "the root AGENTS.md is excluded"),
    ("packages/X/AGENTS.md", {"lint"}, "a package AGENTS.md is excluded"),
    ("packages/X/CLAUDE.md", {"lint"}, "a package CLAUDE.md is excluded"),
    ("packages/X/README.md", {"lint"}, "a package README.md is excluded"),
    ("apps/macos/AGENTS.md", {"lint"}, "prose under apps/ is excluded from the app key too"),
    ("conformance/README.md", {"lint"}, "excluded prose"),
    (".claude/settings.json", {"lint"}, "agent settings are not read by any job but lint"),
    ("docs/MIGRATION.md", no_app, "tests read docs/MIGRATION.md"),
    ("docs/DIVERGENCES.md", no_app, "tests read docs/DIVERGENCES.md"),
    ("docs/spec/a.md", no_app, "tests read docs/spec"),
    ("conformance/palette.json", no_app, "tests read conformance/palette.json"),
    ("conformance/goldens/g.txt", no_app, "goldens are test inputs, not app inputs"),
    ("packages/X/Tests/t.swift", no_app, "package tests are not built by the app job"),
    ("tools/repo-checks/main.swift", no_app, "tooling is not built by the app job"),
    ("scripts/other.sh", no_app, "only scripts/ci-key.sh is an app input among the scripts"),
    (".github/workflows/release.yml", no_app, "only ci.yml is an app input among the workflows"),
    ("packages/X/Sources/s.swift", everything, "package sources are app inputs"),
    ("packages/X/Sources/new.swift", everything, "a new package source is an app input"),
    ("apps/macos/Gnome/App.swift", everything, "the app sources"),
    ("apps/macos/Gnome.xcodeproj/project.pbxproj", everything, "the Xcode project"),
    ("apps/mcp/Sources/gnome-mcp/main.swift", everything, "the embedded helper's source"),
    ("Package.swift", everything, "the manifest"),
    ("Package.resolved", everything, "the lock file"),
    ("Makefile", everything, "the Makefile carries the xcodebuild flags"),
    (".github/workflows/ci.yml", everything, "the workflow defines the checks"),
    ("scripts/ci-key.sh", everything, "the key rules define the keys"),
]

base_env = {k: v for k, v in os.environ.items() if not k.startswith("GIT_")}
env = dict(base_env, GIT_CONFIG_GLOBAL=os.devnull, GIT_CONFIG_NOSYSTEM="1",
           GIT_AUTHOR_NAME="Test", GIT_AUTHOR_EMAIL="tester@users.noreply.github.com",
           GIT_COMMITTER_NAME="Test", GIT_COMMITTER_EMAIL="tester@users.noreply.github.com")

with tempfile.TemporaryDirectory() as directory:
    root = Path(directory)

    def git(*args):
        return subprocess.check_output(["git", *args], cwd=root, env=env, text=True).strip()

    def key(job, cwd=None, extra=None, environ=None):
        run = subprocess.run(["sh", str(script), job], cwd=cwd or root, text=True, capture_output=True,
                             env=environ or dict(env, CI_KEY_EXTRA=extra or ""))
        return run

    def keys(**options):
        out = {}
        for job in jobs:
            run = key(job, **options)
            assert run.returncode == 0, f"{job}: {run.stderr}"
            out[job] = run.stdout.strip()
            assert len(out[job]) in (40, 64) and out[job].isalnum(), f"{job}: not a single hash: {run.stdout!r}"
        return out

    def write(path, text):
        (root / path).parent.mkdir(parents=True, exist_ok=True)
        (root / path).write_text(text)

    git("init", "-q")
    for path in files:
        write(path, f"{path}\n")
    git("add", "-A")
    git("commit", "-q", "-m", "base")
    base = keys()
    assert len(set(base.values())) == 4, f"each job has its own key even over the same inputs: {base}"
    assert keys() == base, "a key is deterministic"

    for path, changed, why in cases:
        write(path, f"{path}\nedited\n")
        git("add", "-A")
        git("commit", "-q", "-m", path)
        after = keys()
        git("reset", "-q", "--hard", "HEAD~1")
        moved = {job for job in jobs if after[job] != base[job]}
        assert moved == changed, f"editing {path} ({why}): keys changed for {sorted(moved)}, expected {sorted(changed)}"

    # the key is the content of the tree: neither the commit nor the working tree matter
    git("commit", "-q", "--allow-empty", "-m", "same tree, new commit")
    assert keys() == base, "a new commit over the same tree keeps every key"
    write("docs/adr/x.md", "uncommitted\n")
    write("Makefile", "uncommitted\n")
    write("untracked.swift", "uncommitted\n")
    assert keys() == base, "uncommitted edits and untracked files are not inputs: the key reads HEAD"
    git("checkout", "-q", "--", ".")
    (root / "untracked.swift").unlink()
    assert keys(cwd=root / "packages/X") == base, "the keys do not depend on the directory the script runs from"

    # CI_KEY_EXTRA (the PR base and the xcodeproj label) belongs to lint alone
    moved = {job for job, value in keys(extra="base=1 xcodeproj=0").items() if value != base[job]}
    assert moved == {"lint"}, f"CI_KEY_EXTRA changed {sorted(moved)}, expected only lint"
    assert keys(extra="base=1 xcodeproj=0") != keys(extra="base=1 xcodeproj=1"), "lint sees the label"
    assert keys(extra="base=1 xcodeproj=0") == keys(extra="base=1 xcodeproj=0"), "lint with an extra is deterministic"

    # a failure must never print something that looks like a key
    run = key("nope")
    assert run.returncode != 0 and not run.stdout, f"an unknown job fails without a key: {run}"
    run = key("")
    assert run.returncode != 0 and not run.stdout, f"a missing job fails without a key: {run}"
    with tempfile.TemporaryDirectory() as outside:
        for job in jobs:
            run = key(job, cwd=outside, environ=dict(base_env, GIT_CEILING_DIRECTORIES=str(Path(outside).parent)))
            assert run.returncode != 0 and not run.stdout, f"{job} outside a repository fails without a key: {run}"
    git("checkout", "-q", "--orphan", "empty")
    git("rm", "-q", "-rf", "--cached", ".")
    git("commit", "-q", "--allow-empty", "-m", "empty tree")
    for job in jobs:
        run = key(job)
        assert run.returncode != 0 and not run.stdout, f"{job} over an empty tree fails without a key: {run}"

print(f"ok: {len(cases)} edit cases, determinism, CI_KEY_EXTRA, failure modes")
