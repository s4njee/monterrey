#!/usr/bin/env bash
# Publishes main from s4njee/monterrey, where Cafe is developed, to s4njee/cafe, and optionally
# tags a release there:
#   tools/release/publish.sh                 # publish main
#   tools/release/publish.sh v1.0.0-rc.1     # publish main and tag it (the tag starts release.yml)
#   tools/release/publish.sh --dry-run [vX]  # do everything but push
#
# Both repositories are public, so this hides nothing that monterrey already shows. The rewrite
# stays because cafe's history was made with it: without it, the push would not fast-forward.
#
# Local branches never go to cafe directly. This script clones main, rewrites
# its whole history to replace private text (tools/release/publish.private: file, text and
# replacement, tab-separated; not committed), checks that none of that text is left, scans the
# new commits for secrets with gitleaks, and pushes only if the public main fast-forwards.
# The rewrite is deterministic, so commits published before keep their hashes.
# A tag is also pushed to origin, on the commit it was made from. Only cafe builds the release.
set -euo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd)
public=${CAFE_PUBLIC_REPO:-git@github.com:s4njee/cafe.git}
private=$root/tools/release/publish.private

dry_run=false tag=
for arg in "$@"; do
    case $arg in
    --dry-run) dry_run=true ;;
    v*) tag=$arg ;;
    *) echo "usage: publish.sh [--dry-run] [vX.Y.Z[-rc.N]]" >&2; exit 2 ;;
    esac
done
say() { printf '== %s\n' "$*"; }
die() { printf 'publish: %s\n' "$*" >&2; exit 1; }

[[ -f $private ]] || die "no $private (file, text and replacement per line, tab-separated)"
mapfile -t rules < <(grep -v '^\s*\(#\|$\)' "$private")
((${#rules[@]})) || die "$private has no rules"

cd "$root"
head=$(git rev-parse main)
git fetch -q origin main
[[ $(git rev-parse origin/main) == "$head" ]] || die "main isn't what origin has: push main to origin first"
if [[ -n $tag ]]; then
    git show "main:tools/release/version.sh" >/dev/null 2>&1 || die "main has no tools/release/version.sh"
    tools/release/version.sh check "$tag" >/dev/null
    git rev-parse -q --verify "refs/tags/$tag" >/dev/null && die "$tag already exists here"
fi

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
say "cloning main"
git clone -q --single-branch --branch main --no-local "$root" "$work/repo"
cd "$work/repo"

# The tree filter: one sed per file, every rule for that file at once.
filter=$work/filter.sh
{
    echo 'set -e'
    declare -A seen=()
    for rule in "${rules[@]}"; do
        IFS=$'\t' read -r file text replacement <<<"$rule"
        [[ -n $file && -n $text ]] || die "bad rule (expected file, text and replacement, tab-separated): $rule"
        [[ $file != *"'"* && $replacement != *"|"* ]] || die "unsupported character in rule: $rule"
        quoted=$(printf '%s' "$text" | sed 's/[][\.*^$/|]/\\&/g')
        seen[$file]+=" -e 's|$quoted|$replacement|g'"
    done
    for file in "${!seen[@]}"; do
        echo "if [ -f '$file' ]; then sed -i${seen[$file]} '$file'; fi"
    done
} >"$filter"
say "rewriting history"
FILTER_BRANCH_SQUELCH_WARNING=1 git filter-branch -f --tree-filter "sh $filter" -- main >/dev/null 2>&1 ||
    die "git filter-branch failed"
# Only the rewritten main stays: not filter-branch's backup of the original, nor the clone's
# references to the development repository.
git update-ref -d refs/original/refs/heads/main
git remote remove origin

say "checking that no private text is left"
for rule in "${rules[@]}"; do
    IFS=$'\t' read -r _ text _ <<<"$rule"
    # Not a pipe: under pipefail, grep -q stopping early would fail the pipeline and pass the check.
    if grep -qF -- "$text" < <(git log -p main); then die "private text is still in the history: rule '$rule'"; fi
    if git grep -qF -- "$text" main; then die "private text is still in main: rule '$rule'"; fi
done

say "fetching the public main"
public_main=$(git ls-remote "$public" refs/heads/main | cut -f1)
if [[ -n $public_main ]]; then
    git fetch -q "$public" main
    git merge-base --is-ancestor "$public_main" main ||
        die "the public main ($public_main) isn't an ancestor of the rewritten main: it would not fast-forward"
    range=$public_main..main
else
    range=main
fi
new=$(git rev-list --count "$range")
say "$new new commit(s)"

if ((new)); then
    say "scanning the new commits for secrets"
    docker run --rm -v "$work/repo:/repo:ro" ghcr.io/gitleaks/gitleaks:latest \
        git /repo --no-banner --redact --log-opts="$range" ||
        die "gitleaks found something; fix it, or mark a false alarm with a 'gitleaks:allow' comment"
fi

rewritten=$(git rev-parse main)
if $dry_run; then
    say "dry run: would push main ($rewritten)${tag:+ and tag $tag}"
    git --no-pager log --oneline "$range"
    exit 0
fi

if ((new)); then
    say "pushing main"
    git push "$public" main:main
fi
if [[ -n $tag ]]; then
    say "tagging $tag"
    git tag -a "$tag" -m "Cafe ${tag#v}" "$rewritten"
    git push "$public" "refs/tags/$tag"
    cd "$root"
    git tag -a "$tag" -m "Cafe ${tag#v}" "$head"
    git push -q origin "refs/tags/$tag"
    repo=${public#git@github.com:}
    say "the release workflow is starting: https://github.com/${repo%.git}/actions/workflows/release.yml"
fi
