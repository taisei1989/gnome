"""Give every tracked file an mtime derived from its git blob id, so a restored SwiftPM `.build` stays valid.

SwiftPM decides that an input changed when its mtime differs from the one it recorded (to the nanosecond; inode, size
and content are not compared). A fresh checkout gives every file a new mtime, so a cached `.build` recompiled every
first-party module. With this mapping, unchanged content gets the mtime it had when the cache was built and a changed
file gets a different one (two contents share an mtime only on a 59-bit hash collision).

CI only, on a clean checkout: on a dirty tree it would give an edited file its committed mtime and SwiftPM would skip it.
"""

import os
import subprocess
import sys

BASE_NS = 978307200 * 10**9  # 2001-01-01: every mtime is in the past
RANGE_NS = 757382400 * 10**9  # 24 years


def git(*args):
    return subprocess.run(["git", "-c", "core.quotepath=false", *args], check=True, capture_output=True, text=True).stdout


if git("status", "--porcelain", "--untracked-files=no"):
    sys.exit("ci-source-mtimes: the tree has uncommitted changes; refusing to hide them from the build")

count = 0
for line in git("ls-files", "--stage", "-z").split("\0"):
    if not line:
        continue
    meta, path = line.split("\t", 1)
    mode, blob = meta.split()[:2]
    if mode == "160000":
        continue
    mtime = BASE_NS + int(blob[:15], 16) % RANGE_NS
    os.utime(path, ns=(mtime, mtime), follow_symlinks=False)
    count += 1
print(f"ci-source-mtimes: {count} files")
