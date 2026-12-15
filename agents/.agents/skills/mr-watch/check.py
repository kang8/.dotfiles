#!/usr/bin/env python3
"""Read the live state of watched GitLab MRs and print what changed since the last saved round.

Usage:
  check.py [<mr>...]          # GET only; prints a JSON array, stages <state>.pending.json
  check.py --save [<mr>...]   # after the round acted: promote each pending file to the saved state
Each MR's pace.next_delay_s is the wait before the next round: 270 s after a change, doubling while
quiet, null once an hour has passed without a change.
<mr> is an MR URL or group/repo!iid; none means the MR of the branch checked out in the
current directory. State lives in $TMPDIR/mr-watch/.
"""

import json
import os
import re
import subprocess
import sys
import time
import urllib.parse
from pathlib import Path

STATE_DIR = Path(os.environ.get("TMPDIR", "/tmp")) / "mr-watch"
BOT = re.compile(r"bot|renovate", re.I)
# 270 s answers a change within 5 minutes and stays inside even a 5-minute prompt cache
BASE_DELAY_S, GIVE_UP_S = 270, 3600


def parse(ref):
    m = re.match(r"https?://([^/]+)/(.+?)/-/merge_requests/(\d+)", ref)
    if m:
        return m.group(1), m.group(2), int(m.group(3))
    m = re.match(r"(.+)!(\d+)$", ref)
    if m:
        return None, m.group(1), int(m.group(2))
    sys.exit(f"cannot parse MR reference: {ref}")


def api(host, path):
    cmd = ["glab", "api", "--paginate", path] + (["--hostname", host] if host else [])
    out = subprocess.run(cmd, capture_output=True, text=True, check=True).stdout
    # --paginate concatenates one JSON array per page
    items, dec, i = [], json.JSONDecoder(), 0
    while i < len(out):
        if out[i].isspace():
            i += 1
            continue
        obj, i = dec.raw_decode(out, i)
        items.append(obj)
    if len(items) == 1:
        return items[0]
    return [x for page in items for x in page]


def current_mr():
    git = lambda *a: subprocess.run(["git", *a], capture_output=True, text=True).stdout.strip()
    branch = git("branch", "--show-current")
    m = re.match(r"(?:\w+://)?(?:[^@/]+@)?([^:/]+)[:/](.+?)(?:\.git)?$", git("remote", "get-url", "origin"))
    if not branch or not m:
        sys.exit("no argument: run from a worktree whose branch has an MR, or pass the MR")
    host, project = m.groups()
    mrs = api(host, f"projects/{urllib.parse.quote(project, safe='')}/merge_requests"
                    f"?source_branch={urllib.parse.quote(branch, safe='')}&state=all&order_by=created_at")
    if not mrs:
        sys.exit(f"no MR has source branch {branch} in {project}")
    return mrs[0]["web_url"]


def state_path(project, iid, suffix=""):
    return STATE_DIR / f"{project.replace('/', '-')}-{iid}{suffix}.json"


def load(path):
    return json.loads(path.read_text()) if path.exists() else None


def check(ref, me):
    host, project, iid = parse(ref)
    base = f"projects/{urllib.parse.quote(project, safe='')}/merge_requests/{iid}"
    mr = api(host, f"{base}?include_diverged_commits_count=true")
    saved = load(state_path(project, iid))
    prev = saved or {"seen": {}}
    sha = mr["sha"]
    out = {"mr": f"{project}!{iid}", "url": mr["web_url"], "first_round": saved is None,
           "state": mr["state"], "draft": mr["draft"], "author_is_me": mr["author"]["username"] == me["username"],
           "source_branch": mr["source_branch"], "target_branch": mr["target_branch"]}
    pending = {"seen": {}, "head_sha": sha, "done": mr["state"] in ("merged", "closed")}

    out["done_new"] = pending["done"] and not prev.get("done")
    if pending["done"]:
        out["quiet"] = not out["done_new"]
        out["pace"] = {"next_delay_s": None, "quiet_for_s": 0}
        return out, pending

    commit = api(host, f"projects/{urllib.parse.quote(project, safe='')}/repository/commits/{sha}")
    moved = prev.get("head_sha") not in (None, sha)
    out["head"] = {"sha": sha[:8], "title": commit["title"],
                   "moved_from": prev["head_sha"][:8] if moved else None,
                   "moved_by_me": commit["author_name"] == me["name"]}

    status = mr["detailed_merge_status"]
    conflict = status in ("conflict", "need_rebase")
    out["target"] = {"merge_status": status, "behind": mr.get("diverged_commits_count"),
                     "conflict_new": conflict and prev.get("conflict_sha") != sha}
    pending["conflict_sha"] = sha if conflict else prev.get("conflict_sha")

    pl = mr.get("head_pipeline") or {}
    pending["pipeline"] = [pl.get("id"), pl.get("status")]
    out["pipeline"] = {"id": pl.get("id"), "status": pl.get("status"), "url": pl.get("web_url"),
                       "for_head": pl.get("sha") == sha,
                       "changed": pending["pipeline"] != prev.get("pipeline")}

    appr = api(host, f"{base}/approvals")
    by = sorted(a["user"]["username"] for a in appr.get("approved_by", []) if a["user"]["username"] != me["username"])
    pending["approved_by"] = by
    out["approvals"] = {"by": by, "new": [u for u in by if u not in prev.get("approved_by", [])],
                        "approvals_left": appr.get("approvals_left")}

    drafted = {d.get("discussion_id") for d in api(host, f"{base}/draft_notes")}
    actionable, waiting, held, blocking = [], 0, 0, 0
    for d in api(host, f"{base}/discussions?per_page=100"):
        notes = [n for n in d["notes"] if not n["system"]]
        if not notes or notes[0].get("resolved"):
            continue
        # plain comments are not resolvable: they never block a merge
        resolvable = bool(notes[0].get("resolvable"))
        blocking += resolvable
        last = notes[-1]
        if last["author"]["username"] == me["username"]:
            waiting += resolvable
            continue
        if d["id"] in drafted:
            held += 1
            continue
        if prev["seen"].get(d["id"]) == last["id"]:
            continue
        pending["seen"][d["id"]] = last["id"]
        pos = notes[0].get("position") or {}
        actionable.append({"id": d["id"], "url": f"{mr['web_url']}#note_{notes[0]['id']}", "resolvable": resolvable,
                           "path": pos.get("new_path"), "line": pos.get("new_line"), "head_sha": pos.get("head_sha"),
                           "bot": bool(BOT.search(last["author"]["username"])),
                           "notes": [{"author": n["author"]["username"], "created_at": n["created_at"], "body": n["body"]}
                                     for n in notes]})
    out["threads"] = {"actionable": actionable, "unresolved": blocking, "waiting_on_reviewer": waiting,
                      "drafted_unpublished": held}

    ready = bool(by) and pl.get("status") == "success" and out["pipeline"]["for_head"] and not blocking \
        and status == "mergeable" and not mr["draft"]
    out["ready"] = ready
    out["ready_new"] = ready and prev.get("ready_sha") != sha
    pending["ready_sha"] = sha if ready else prev.get("ready_sha")

    failed_new = out["pipeline"]["changed"] and pl.get("status") == "failed"
    out["quiet"] = not (actionable or out["approvals"]["new"] or out["target"]["conflict_new"] or failed_new
                        or out["ready_new"] or (moved and not out["head"]["moved_by_me"]))
    out["pace"] = pace(out["first_round"] or not out["quiet"], prev, pending)
    return out, pending


def pace(changed, prev, pending):
    now = time.time()
    if changed or "last_change_at" not in prev:
        pending["last_change_at"], pending["delay_s"] = now, BASE_DELAY_S
    else:
        pending["last_change_at"], pending["delay_s"] = prev["last_change_at"], 2 * prev["delay_s"]
    quiet_for = now - pending["last_change_at"]
    left = GIVE_UP_S - quiet_for
    return {"next_delay_s": round(min(pending["delay_s"], left)) if left > 0 else None,
            "quiet_for_s": round(quiet_for)}


def save(ref):
    _, project, iid = parse(ref)
    pending, path = load(state_path(project, iid, ".pending")), state_path(project, iid)
    if pending is None:
        return
    merged = load(path) or {"seen": {}}
    merged["seen"].update(pending.pop("seen"))
    merged.update(pending)
    path.write_text(json.dumps(merged, indent=2))
    state_path(project, iid, ".pending").unlink()


def main(argv):
    saving = argv[:1] == ["--save"]
    refs = argv[1:] if saving else argv
    refs = refs or [current_mr()]
    if saving:
        for ref in refs:
            save(ref)
        return
    STATE_DIR.mkdir(parents=True, exist_ok=True)
    me = api(None, "user")
    results = []
    for ref in refs:
        out, pending = check(ref, me)
        _, project, iid = parse(ref)
        state_path(project, iid, ".pending").write_text(json.dumps(pending, indent=2))
        results.append(out)
    print(json.dumps(results, ensure_ascii=False, indent=1))


if __name__ == "__main__":
    main(sys.argv[1:])
