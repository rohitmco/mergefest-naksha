#!/usr/bin/env bash
# Update gh-pages with an optimistic fetch/rebase/push loop. Every publisher
# uses this script so simultaneous updates cannot silently discard each other.
set -euo pipefail

mode=${1:?usage: publish-pages.sh production|preview|delete-preview SOURCE [PR_NUMBER]}
source_dir=${2:-}
number=${3:-}
build_sha=${4:-}

if [[ "$mode" == preview || "$mode" == delete-preview ]]; then
  [[ "$number" =~ ^[1-9][0-9]*$ ]] || { echo 'invalid PR number' >&2; exit 2; }
fi
if [[ "$mode" != production && "$mode" != preview && "$mode" != delete-preview ]]; then
  echo 'invalid publish mode' >&2; exit 2
fi
if [[ -n "$build_sha" && ! "$build_sha" =~ ^[0-9a-fA-F]{40}$ ]]; then
  echo 'invalid preview build SHA' >&2; exit 2
fi

if [[ "$mode" != delete-preview && ! -d "$source_dir" ]]; then
  echo 'source directory does not exist' >&2; exit 2
fi
repo=$(mktemp -d)
trap 'rm -rf "$repo"' EXIT
git -C "$repo" init -q
git -C "$repo" config user.name 'github-actions[bot]'
git -C "$repo" config user.email '41898282+github-actions[bot]@users.noreply.github.com'
if [[ -n ${PUBLISH_REMOTE:-} ]]; then remote=$PUBLISH_REMOTE
else remote="https://x-access-token:${GH_TOKEN:?GH_TOKEN required}@github.com/${GITHUB_REPOSITORY:?GITHUB_REPOSITORY required}.git"; fi
git -C "$repo" remote add origin "$remote"

for attempt in {1..12}; do
  if git -C "$repo" fetch --depth=1 origin gh-pages; then
    git -C "$repo" checkout -q -B gh-pages FETCH_HEAD
  else
    # Only initialize an empty branch when the remote ref genuinely does not exist.
    if git ls-remote --exit-code origin refs/heads/gh-pages >/dev/null 2>&1; then
      echo 'Unable to fetch existing gh-pages branch' >&2; exit 1
    fi
    git -C "$repo" checkout -q --orphan gh-pages
  fi

  case "$mode" in
    production)
      # Replace the production tree, while retaining every exact pr-N folder.
      for path in "$repo"/* "$repo"/.[!.]*; do
        [[ -e "$path" ]] || continue
        base=${path##*/}
        [[ "$base" == .git || "$base" =~ ^pr-[0-9]+$ ]] && continue
        rm -rf -- "$path"
      done
      cp -a "$source_dir/." "$repo/"
      # GitHub Pages must bypass Jekyll processing for static assets.
      : > "$repo/.nojekyll"
      ;;
    preview)
      target="$repo/pr-$number"
      rm -rf -- "$target"
      mkdir -p "$target"
      cp -a "$source_dir/." "$target/"
      if [[ -n "$build_sha" ]]; then printf '%s\n' "$build_sha" > "$target/.naksha-build-sha"; fi
      ;;
    delete-preview)
      # A stale deployment may only roll back its own publish, never a newer run.
      if [[ -n "$build_sha" ]]; then
        [[ -f "$repo/pr-$number/.naksha-build-sha" ]] || exit 0
        [[ "$(cat "$repo/pr-$number/.naksha-build-sha")" == "$build_sha" ]] || exit 0
      fi
      rm -rf -- "$repo/pr-$number"
      ;;
  esac

  git -C "$repo" add -A
  git -C "$repo" diff --cached --quiet && exit 0
  git -C "$repo" commit -qm "Publish Pages ($mode)"
  # If another publisher wins, rebase our independent tree update and retry.
  if git -C "$repo" push origin HEAD:gh-pages; then exit 0; fi
  # A rejected non-fast-forward push means the remote advanced. On the next
  # iteration we reapply this operation to the latest tree instead of replaying
  # a possibly conflicting whole-tree snapshot. No force push is ever used.
  sleep "$attempt"
done
echo 'Could not publish after 12 concurrent update attempts' >&2
exit 1
