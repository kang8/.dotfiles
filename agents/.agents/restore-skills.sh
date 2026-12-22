#!/usr/bin/env bash
# Reinstall every third-party skill listed in the Skillfile and .private-skills.
#
# Only skills written here are versioned; third-party ones are a cache that this
# script rebuilds, so a fresh machine needs `stow agents` and then this.
set -Eeuo pipefail

SKILLFILE="${HOME}/.agents/Skillfile"
# Same format as the Skillfile, for private repos; gitignored, so it is optional.
# Read from the repo: a file created after the last `stow agents` has no link.
PRIVATE_SKILLS="$(dirname "$(readlink -f "$SKILLFILE")")/.private-skills"
SKILLS="${HOME}/.agents/skills"

[[ -f $SKILLFILE ]] || { echo "no Skillfile at $SKILLFILE - run \`stow agents\` first" >&2; exit 1; }
lists=("$SKILLFILE")
[[ -f $PRIVATE_SKILLS ]] && lists+=("$PRIVATE_SKILLS")

# Strip comments and blanks once; "*" means every skill from that source.
entries=$(awk 'NF && $1 !~ /^#/ { print $1, $2 }' "${lists[@]}")

# No trailing Z: as a strict prefix it sorts before any lock timestamp from the
# same second, where "…26Z" would sort after "…26.386Z".
started=$(date -u +%Y-%m-%dT%H:%M:%S)

# One npx call per source repo rather than per skill. A failed source (cron has
# no SSH key for private repos) is recorded and skipped, so the relink and
# frontmatter steps below still undo what the earlier installs overwrote.
failed=""
while read -r source; do
    echo "restoring ${source}"
    # -s takes one skill per flag; the CLI treats "*" as all skills from the
    # source. A comma- or space-joined list is read as one name and matches none.
    args=()
    while read -r name; do args+=(-s "$name"); done \
        < <(awk -v s="$source" '$1 == s { print $2 }' <<<"$entries" | LC_ALL=C sort)
    # -a claude-code only: init.sh fans ~/.agents/skills out to every harness.
    # --full-depth keeps the CLI matching the one-skill-per-line model this file
    # is written in: without it a repo that grows a root SKILL.md collapses into
    # a single bundle and every name here stops resolving. A no-op for repos
    # that have no root SKILL.md, so it is safe to pass unconditionally.
    if ! npx -y skills@latest add "$source" -g "${args[@]}" -a claude-code --full-depth -y </dev/null; then
        echo "FAILED to restore ${source}; continuing with the rest" >&2
        failed+="${source}"$'\n'
    fi
done < <(awk '{ print $1 }' <<<"$entries" | LC_ALL=C sort -u)

# The CLI copies into the agent directory and replaces any symlink there, so
# without this the harnesses drift apart: Claude Code reads its fresh copy while
# Codex still reads the older one under ~/.agents. Move each locked copy back to
# ~/.agents and re-link. A real directory that is *not* locked is a deliberate
# harness-local skill, so leave it. Expand wildcard sources from the lock file
# the successful install just refreshed, so newly added upstream skills count.
# The CLI stamps updatedAt on every skill it installs, changed or not, so an
# older stamp means upstream no longer has that skill.
locked=$(
    awk '$2 != "*" { print $2 }' <<<"$entries"
    while read -r source; do
        # A failed source refreshed no stamps; keep all its entries, or the orphan
        # step below would delete every skill it still provides.
        since=$started
        grep -qxF "$source" <<<"$failed" && since=""
        # A well-known source is written here with its scheme, locked without it.
        # Unmatched, it expands to nothing and the orphan step below deletes the lot.
        jq -r --arg source "$source" --arg started "$since" \
            '.skills | to_entries[]
             | select(.value.source == ($source | ltrimstr("https://")))
             | select(.value.updatedAt >= $started) | .key' \
            "${HOME}/.agents/.skill-lock.json"
    done < <(awk '$2 == "*" { print $1 }' <<<"$entries")
)
locked=$(LC_ALL=C sort -u <<<"$locked")

# The lock file only grows: installing never drops the entry for a skill the
# Skillfile stopped asking for, so an upstream rename or regroup leaves a stale
# copy behind forever. Whatever the lock knows and $locked does not is exactly
# that. Safe to delete unprompted: only CLI installs reach the lock, so a
# hand-written or scratch skill can never land in here.
orphans=$(comm -23 \
    <(jq -r '.skills | keys[]' "${HOME}/.agents/.skill-lock.json" | LC_ALL=C sort -u) \
    <(cat <<<"$locked"))
if [[ -n $orphans ]]; then
    echo "removing skill(s) dropped from the Skillfile or upstream:"
    while read -r name; do echo "  ${name}"; done <<<"$orphans"
    # Unquoted: one argument per name. remove clears the lock entry, the copy
    # under ~/.agents and every harness link, so nothing is left to relink below.
    # shellcheck disable=SC2086
    npx -y skills@latest remove $orphans -g -y </dev/null
fi

for harness in "${HOME}/.claude/skills" "${HOME}/.codex/skills"; do
    [[ -d $harness ]] || continue
    for dir in "$harness"/*/; do
        name=$(basename "$dir")
        if [[ -L ${dir%/} ]]; then
            :
        elif grep -qxF "$name" <<<"$locked"; then
            rm -rf "${SKILLS:?}/${name}"
            mv "${dir%/}" "${SKILLS}/${name}"
        fi
    done
done

# Claude Code loads a skill folder holding .claude-plugin/plugin.json as a
# plugin: its commands/ become extra skills, and plugin skills ignore
# skillOverrides, so disabling the extras disables the main skill too. Without
# the manifest the folder loads as a plain skill and commands/ is not read.
while read -r name; do
    rm -rf "${SKILLS:?}/${name}/.claude-plugin"
done <<<"$locked"

# Fan back out. if/else, not `[[ … ]] && continue`: on a real directory ln -sfn
# puts the link *inside* it, silently nesting <name>/<name>. Link target is
# absolute because a relative one hardcodes the harness's depth below $HOME.
for harness in "${HOME}/.claude/skills" "${HOME}/.codex/skills"; do
    mkdir -p "$harness"
    for dir in "$SKILLS"/*/; do
        name=$(basename "$dir")
        if [[ -d "$harness/$name" && ! -L "$harness/$name" ]]; then
            :
        else
            ln -sfn "${SKILLS}/${name}" "$harness/$name"
        fi
    done
done

# Third-party copies are replaced on every run, so a hand-added
# disable-model-invocation would not survive; re-apply it from the tracked list.
USER_INVOCABLE_ONLY="$(dirname "$(readlink -f "$SKILLFILE")")/user-invocable-only"
if [[ -f $USER_INVOCABLE_ONLY ]]; then
    while read -r name; do
        skill="${SKILLS}/${name}/SKILL.md"
        [[ -f $skill ]] || { echo "  user-invocable-only: no skill ${name}"; continue; }
        # Insert after the opening --- only when the frontmatter lacks the key.
        awk 'NR == 1 && $0 == "---" { print; fm = 1; next }
             fm && /^disable-model-invocation:/ { found = 1 }
             fm && $0 == "---" && !found { print "disable-model-invocation: true"; fm = 0 }
             fm && $0 == "---" { fm = 0 }
             { print }' "$skill" >"${skill}.tmp" && mv "${skill}.tmp" "$skill"
        # Codex ignores that key and reads policy.allow_implicit_invocation from agents/openai.yaml.
        yaml="${SKILLS}/${name}/agents/openai.yaml"
        mkdir -p "$(dirname "$yaml")"
        if grep -q 'allow_implicit_invocation:' "$yaml" 2>/dev/null; then
            :
        elif grep -q '^policy:' "$yaml" 2>/dev/null; then
            awk '{ print } /^policy:/ { print "  allow_implicit_invocation: false" }' "$yaml" >"${yaml}.tmp" && mv "${yaml}.tmp" "$yaml"
        else
            printf 'policy:\n  allow_implicit_invocation: false\n' >>"$yaml"
        fi
    done < <(awk 'NF && $1 !~ /^#/ { print $1 }' "$USER_INVOCABLE_ONLY")
fi

# A skill in neither the Skillfile nor git exists on this machine only. That
# is fine for a scratch skill and a silent loss for one meant to be versioned.
echo
for dir in "$SKILLS"/*/; do
    name=$(basename "$dir")
    grep -qxF "$name" <<<"$locked" && continue
    git -C "${HOME}/.dotfiles" ls-files --error-unmatch \
        "agents/.agents/skills/${name}" >/dev/null 2>&1 && continue
    echo "  untracked: ${name} - not in the Skillfile and not committed"
done

# Exit non-zero only after every other step has run, so cron still reports it.
if [[ -n $failed ]]; then
    echo >&2
    echo "failed source(s), skills left at their previous version:" >&2
    while read -r source; do echo "  ${source}" >&2; done <<<"${failed%$'\n'}"
    exit 1
fi
