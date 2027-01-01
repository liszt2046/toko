#!/bin/bash
# Works out Toko's version from the commit messages since the last release, so
# nobody types one in. Releases are the Git tags vX.Y.Z, which CI creates.
#
#   feat!: …  or a "BREAKING CHANGE:" line     major
#   feat: …                                    minor
#   fix: …    also perf, refactor and revert   patch
#   test: …   also docs, chore, ci, build and style: no release
set -euo pipefail
cd "$(dirname "$0")/.."
newline=$'\n'

usage() {
  cat >&2 <<'EOF'
usage: scripts/version.sh <command>
  next                 the version to release now; nothing if there is no need
  notes                release notes for it
  check [commit]       fail if a commit since that one (or ever) has an unclear message
  check-message FILE   the same for one message, for the commit-msg hook
  plist FILE           print that Info.plist with the version of this source
EOF
  exit 64
}

# Prints major, minor, patch, none or unclear for a commit message.
change() {
  local subject="${1%%"$newline"*}"
  local conventional='^([a-z]+)(\([^()]+\))?(!?): [^ ]'
  if [[ "$subject" == 'Revert "'* ]]; then echo patch; return; fi
  if ! [[ "$subject" =~ $conventional ]]; then echo unclear; return; fi
  local type="${BASH_REMATCH[1]}" breaking="${BASH_REMATCH[3]}" size
  case "$type" in
    feat) size=minor ;;
    fix|perf|refactor|revert) size=patch ;;
    test|docs|doc|chore|ci|build|style) size=none ;;
    *) echo unclear; return ;;
  esac
  if [ -n "$breaking" ] || [[ "$1" == *"${newline}BREAKING CHANGE: "* || "$1" == *"${newline}BREAKING-CHANGE: "* ]]; then
    size=major
  fi
  echo "$size"
}

explain() {
  echo "Start the message with what kind of change it is, such as:" >&2
  echo "  feat: new feature      feat!: change that people have to act on" >&2
  echo "  fix: bug fix           docs: / test: / chore: nothing that is released" >&2
}

# The project itself has to be the repository, not just a folder inside one.
is_repository() { [ -z "$(git rev-parse --show-cdup 2>/dev/null || echo no)" ]; }

need_history() {
  is_repository || { echo "This is not a Git repository." >&2; exit 1; }
  if [ "$(git rev-parse --is-shallow-repository)" = true ]; then
    echo "The whole history is needed. Run: git fetch --unshallow --tags" >&2
    exit 1
  fi
}

# The newest of the release tags that the given Git arguments select.
release() { git tag --sort=-version:refname "$@" | grep -E '^v[0-9]+\.[0-9]+\.[0-9]+$' | sed -n 1p || true; }

last_release() { release --merged HEAD; }

# Merges only bring in commits that are counted already.
commits() { git log --no-merges --format=%H "$1"; }

since_last_release() {
  local last
  last="$(last_release)"
  commits "${last:+$last..}HEAD"
}

next() {
  # An older commit, whose CI run took longer than that of a newer one.
  if [ -n "$(release --contains HEAD)" ]; then return; fi
  local last major minor patch size=none commit
  last="$(last_release)"
  IFS=. read -r major minor patch <<<"${last:-v0.0.0}"
  major="${major#v}"
  for commit in $(since_last_release); do
    case "$(change "$(git log -1 --format=%B "$commit")")" in
      major) size=major; break ;;
      minor) size=minor ;;
      patch) if [ "$size" = none ]; then size=patch; fi ;;
    esac
  done
  case "$size" in
    major) echo "$((major + 1)).0.0" ;;
    minor) echo "$major.$((minor + 1)).0" ;;
    patch) echo "$major.$minor.$((patch + 1))" ;;
  esac
}

notes() {
  local commit message subject breaking="" features="" fixes="" line
  for commit in $(since_last_release); do
    message="$(git log -1 --format=%B "$commit")"
    subject="${message%%"$newline"*}"
    line="- $(sed -E 's/^[a-z]+(\([^()]+\))?!?: //' <<<"$subject") ($(git rev-parse --short "$commit"))$newline"
    case "$(change "$message")" in
      major) breaking+="$line" ;;
      minor) features+="$line" ;;
      patch) fixes+="$line" ;;
    esac
  done
  if [ -n "$breaking" ]; then printf '## Breaking changes\n\n%s\n' "$breaking"; fi
  if [ -n "$features" ]; then printf '## New\n\n%s\n' "$features"; fi
  if [ -n "$fixes" ]; then printf '## Fixed and improved\n\n%s\n' "$fixes"; fi
}

check() {
  local before="${1:-}" range=HEAD commit failed=false
  # A new branch, or history that was replaced, has nothing to compare with.
  if [ -n "$before" ] && git cat-file -e "$before^{commit}" 2>/dev/null; then range="$before..HEAD"; fi
  for commit in $(commits "$range"); do
    if [ "$(change "$(git log -1 --format=%B "$commit")")" = unclear ]; then
      echo "Unclear message: $(git log -1 --format='%h %s' "$commit")" >&2
      failed=true
    fi
  done
  if $failed; then explain; exit 1; fi
}

check_message() {
  local message
  message="$(git stripspace --strip-comments <"$1")"
  if [[ "$message" == "Merge "* ]]; then return; fi
  if [ "$(change "$message")" = unclear ]; then explain; exit 1; fi
}

# Between releases: the last version, along with the commit it was built from.
plist() {
  local version=0.0.0 build=0 development=unknown last
  if is_repository && git rev-parse -q --verify HEAD >/dev/null; then
    last="$(last_release)"
    version="${last#v}"
    version="${version:-0.0.0}"
    build="$(git rev-list --count HEAD)"
    development="$(git rev-parse --short HEAD)"
    if [ -n "$(git status --porcelain)" ]; then development+="+"
    elif [ -n "$last" ] && [ "$(git rev-parse "$last^{commit}")" = "$(git rev-parse HEAD)" ]; then development=""
    fi
  fi
  sed -e "s|\(<key>CFBundleShortVersionString</key><string>\)[^<]*|\1$version|" \
    -e "s|\(<key>CFBundleVersion</key><string>\)[^<]*|\1$build|" \
    -e "s|\(<key>TokoDevelopment</key><string>\)[^<]*|\1$development|" "$1"
}

command="${1:-}"
if [ $# -gt 0 ]; then shift; fi
case "$command" in
  next) need_history; next ;;
  notes) need_history; notes ;;
  check) need_history; check "${1:-}" ;;
  check-message) [ $# -eq 1 ] || usage; check_message "$1" ;;
  plist) [ $# -eq 1 ] || usage; plist "$1" ;;
  *) usage ;;
esac
