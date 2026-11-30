"""Exercise real outgoing Git refs in a temporary clone. Nothing leaves the machine."""
import os
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parent.parent
hook = root / ".githooks/pre-push"
common = Path(subprocess.check_output(
    ["git", "rev-parse", "--path-format=absolute", "--git-common-dir"], text=True).strip())
public = "bbd7b4306e1cb453dde62d629351ea650f9c9153"
zero = "0" * 40
safe = "tester@users.noreply.github.com"
private = "tester@example.org"
marker = "gh" + "p_" + "ab6G3ef824Djl49gHD8s62ABc53ls9FpQ1tw"

with tempfile.TemporaryDirectory() as directory:
    subprocess.run(["git", "clone", "-q", "--shared", "--no-checkout", str(root), directory], check=True)
    env = dict(os.environ, GIT_AUTHOR_NAME="Test", GIT_COMMITTER_NAME="Test",
               GIT_AUTHOR_EMAIL=safe, GIT_COMMITTER_EMAIL=safe)

    def git(*args, data=None, **identity):
        return subprocess.check_output(["git", *args], cwd=directory, input=data,
                                       text=True, env={**env, **identity}).strip()

    def commit(tree, parent, message="test", **identity):
        args = ["-p", parent] if parent else []
        return git("commit-tree", tree, *args, "-m", message, **identity)

    def check(*objects, error=None):
        refs = "".join(f"refs/heads/test{i} {oid} refs/heads/test{i} {zero}\n"
                       for i, oid in enumerate(objects))
        run = subprocess.run([hook, "origin", "local"], cwd=directory, input=refs,
                             capture_output=True, text=True)
        assert marker not in run.stdout + run.stderr
        assert (run.returncode == 0) == (error is None), run.stderr
        if error:
            assert error in run.stderr, run.stderr

    scanner = Path(directory, ".git/gnome-tools")
    scanner.symlink_to(common / "gnome-tools", target_is_directory=True)
    tree = git("rev-parse", public + "^{tree}")
    clean = commit(tree, public)
    check(clean, public)
    check(zero)
    check(clean, commit(tree, public, GIT_AUTHOR_EMAIL=private), error="every author")
    check(commit(tree, public, GIT_COMMITTER_EMAIL=private), error="every author")
    check(commit(tree, public, "test\n\nCo-authored-by: Test <" + private + ">"), error="trailers")
    check(commit(tree, None), error="audited public root")
    git("tag", "-a", "test-tag", clean, "-m", "test", GIT_COMMITTER_EMAIL=private)
    check(git("rev-parse", "test-tag"), error="annotated tag")
    git("tag", "-a", "ok-tag", clean, "-m", "test")
    check(git("rev-parse", "ok-tag"))

    for name, contents, error in [
        (".env", "", "private data"),
        ("notes.txt", marker, "history inspection failed"),
    ]:
        blob = git("hash-object", "-w", "--stdin", data=contents)
        fixture = git("mktree", data=f"100644 blob {blob}\t{name}\n")
        check(commit(tree, commit(fixture, public)), error=error)
    check(commit(tree, public, marker), error="history inspection failed")
    scanner.unlink()
    check(clean, error="install the verified scanner")
print("Push policy regression checks passed.")
