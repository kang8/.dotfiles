"""Check the live installation without changing any links."""

import os
from pathlib import Path
import subprocess
import sys


home = Path.home()
# Linked worktrees share the installation from the main checkout.
excluded = set(Path(".stow-exclude").read_text().splitlines())
if Path(".git").is_file():
    common = subprocess.check_output(["git", "rev-parse", "--git-common-dir"], text=True)
    os.chdir(Path(common.strip()).resolve().parent)
repo = Path.cwd()
# init.sh installs GnuPG separately after creating its home directory.
excluded.discard("gnupg")
packages = sorted(
    p.name for p in repo.iterdir()
    if p.is_dir() and not p.name.startswith(".") and p.name not in excluded
)
errors = []

# Stow exits successfully even when it would create missing links.
plan = subprocess.run(
    ["stow", "--simulate", "--verbose", "--target", str(home), *packages],
    stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True,
)
if plan.returncode or any(
    line.startswith(("LINK:", "UNLINK:", "MKDIR:", "RMDIR:"))
    for line in plan.stdout.splitlines()
):
    errors.append(plan.stdout.strip())

skills = home / ".agents/skills"
harnesses = [home / ".claude/skills", home / ".codex/skills"]
for skill in skills.glob("*"):
    if skill.name.startswith(".") or not skill.is_dir():
        continue
    for harness in harnesses:
        link = harness / skill.name
        # init.sh preserves local skill directories.
        if link.is_dir() and (not link.is_symlink() or link.samefile(skill)):
            continue
        errors.append(f"Expected {link} -> {skill}")

# Stow cannot see links left behind when a source file disappears.
# Only inspect directories shared with packages, skipping folded subtrees.
directories = {home, skills, *harnesses}
for package in packages:
    for root, children, _ in os.walk(package):
        target = home / Path(root).relative_to(package)
        if target.is_symlink() or not target.is_dir():
            children.clear()
            continue
        directories.add(target)

for directory in sorted(directories):
    if not directory.is_dir():
        continue
    for link in directory.iterdir():
        if link.is_symlink() and not link.exists():
            dest = Path(os.path.realpath(link))
            if repo in dest.parents or skills in dest.parents:
                errors.append(f"Broken link: {link} -> {os.readlink(link)}")

if errors:
    sys.exit("\n".join(errors))
