#!/usr/bin/env bash
#
# sync-diagrams.sh — keep the Mermaid diagrams embedded in the documentation
# identical to the sources they come from.
#
# The .mmd files under docs/assets/diagrams/mermaid are the source of truth.
# Markdown files embed them between marker comments:
#
#   <!-- diagram:architecture-overview -->
#
#   ```mermaid
#   flowchart TB
#     ...
#   ```
#
#   <!-- /diagram:architecture-overview -->
#
# GitHub renders a fenced mermaid block directly, so a reader needs no
# toolchain, the diagram stays searchable and diffable as text, and the
# repository carries no generated images that can fall out of date with the
# source they were rendered from.
#
# Keeping a source file as well as the embedded copy buys one thing: a diagram
# can be edited, linted and reviewed on its own, and this script proves that
# every published copy still matches. Without the check, the two drift and the
# published one wins silently.
#
# Usage:
#   scripts/sync-diagrams.sh            # rewrite the embedded copies in place
#   scripts/sync-diagrams.sh --check    # fail if any copy is out of date
#   scripts/sync-diagrams.sh --help
#
# Exit codes:
#   0  every copy is in sync, or was written successfully
#   1  a copy is out of date, a source is missing, or a marker is unbalanced
#   2  usage or environment error

set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_ROOT" || exit 2

MERMAID_DIR="docs/assets/diagrams/mermaid"
CHECK_ONLY=0
DRIFTED=0
SYNCED=0
ERRORS=0

if [[ -t 1 && -z "${NO_COLOR:-}" ]]; then
  RED=$'\033[0;31m'; GRN=$'\033[0;32m'; YEL=$'\033[0;33m'
  DIM=$'\033[2m'; BLD=$'\033[1m'; RST=$'\033[0m'
else
  RED=''; GRN=''; YEL=''; DIM=''; BLD=''; RST=''
fi

usage() {
  sed -n '2,/^set -uo/p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//; $d'
  exit 0
}

for arg in "$@"; do
  case "$arg" in
    --check) CHECK_ONLY=1 ;;
    -h|--help) usage ;;
    *) echo "unknown option: $arg" >&2; exit 2 ;;
  esac
done

command -v git >/dev/null 2>&1 || { echo "git is required" >&2; exit 2; }
[[ -d "$MERMAID_DIR" ]] || { echo "no diagram sources at $MERMAID_DIR" >&2; exit 2; }

# Markdown files Git knows about, plus anything untracked and not ignored.
markdown_files() {
  {
    git ls-files -z '*.md' 2>/dev/null
    git ls-files -z --others --exclude-standard '*.md' 2>/dev/null
  } | tr '\0' '\n' | sort -u
}

# Rewrite one Markdown file to stdout, replacing the body of every marker pair
# with the current content of the matching source.
render() {
  awk -v dir="$MERMAID_DIR" '
    # Fence tracking. A marker inside a fenced code block is documentation
    # showing how markers work, not a place to embed a diagram. Fences nest by
    # length, per CommonMark: a fence is closed only by one of the same
    # character that is at least as long, so a ````markdown block can contain
    # ```mermaid without the inner fence closing the outer one.
    # While replacing a marker body, discard old lines without interpreting
    # them. The body is regenerated wholesale, so its previous contents cannot
    # affect anything.
    skipping == 1 {
      if ($0 == closer) { print $0; skipping = 0 }
      next
    }

    # Outside a marker body, keep track of whether we are inside a fence.
    {
      if (match($0, /^(`{3,}|~{3,})/)) {
        fence = substr($0, RSTART, RLENGTH)
        if (!in_fence) {
          in_fence = 1
          fence_char = substr(fence, 1, 1)
          fence_len = length(fence)
        } else if (substr(fence, 1, 1) == fence_char && length(fence) >= fence_len) {
          in_fence = 0
        }
        print
        next
      }
      if (in_fence) { print; next }
    }

    /^<!-- diagram:[A-Za-z0-9._-]+ -->$/ {
      name = $0
      sub(/^<!-- diagram:/, "", name)
      sub(/ -->$/, "", name)
      path = dir "/" name ".mmd"

      lines = 0
      while ((getline l < path) > 0) { body[++lines] = l }
      close(path)
      if (lines == 0) {
        printf "missing or empty source: %s\n", path > "/dev/stderr"
        exit 3
      }

      print $0
      print ""
      print "```mermaid"
      for (i = 1; i <= lines; i++) print body[i]
      print "```"
      print ""

      delete body
      skipping = 1
      closer = "<!-- /diagram:" name " -->"
      next
    }
    { print }
    END {
      if (skipping == 1) {
        printf "unclosed marker, expected: %s\n", closer > "/dev/stderr"
        exit 4
      }
    }
  ' "$1"
}

printf '%smermaid diagram sync%s  —  %s\n' "$BLD" "$RST" \
  "$([[ $CHECK_ONLY -eq 1 ]] && echo 'check' || echo 'write')"

# ---------------------------------------------------------------------------
# Every embedded copy matches its source
# ---------------------------------------------------------------------------

while IFS= read -r f; do
  [[ -n "$f" && -f "$f" ]] || continue
  grep -q '^<!-- diagram:' "$f" || continue

  tmp="$(mktemp)"
  if ! render "$f" >"$tmp" 2>"$tmp.err"; then
    printf '  %sERROR%s  %s\n' "$RED" "$RST" "$f"
    sed 's/^/         /' "$tmp.err"
    ERRORS=$((ERRORS + 1))
    rm -f "$tmp" "$tmp.err"
    continue
  fi
  rm -f "$tmp.err"

  if cmp -s "$f" "$tmp"; then
    printf '  %sok%s     %s\n' "$GRN" "$RST" "$f"
    rm -f "$tmp"
    continue
  fi

  if [[ $CHECK_ONLY -eq 1 ]]; then
    printf '  %sDRIFT%s  %s %s\n' "$RED" "$RST" "$f" \
      "${DIM}embedded copy differs from source${RST}"
    DRIFTED=$((DRIFTED + 1))
    rm -f "$tmp"
  else
    cat "$tmp" >"$f"
    rm -f "$tmp"
    printf '  %ssynced%s %s\n' "$YEL" "$RST" "$f"
    SYNCED=$((SYNCED + 1))
  fi
done < <(markdown_files)

# ---------------------------------------------------------------------------
# Every source is actually published somewhere
# ---------------------------------------------------------------------------
#
# An unreferenced source is a diagram nobody sees, which is the same failure
# as a stale one: the repository claims a figure it does not show.

ORPHANS=0
for src in "$MERMAID_DIR"/*.mmd; do
  [[ -f "$src" ]] || continue
  name="$(basename "$src" .mmd)"
  if ! grep -rqF "<!-- diagram:${name} -->" --include='*.md' . 2>/dev/null; then
    printf '  %sORPHAN%s %s %s\n' "$RED" "$RST" "$src" \
      "${DIM}no Markdown file embeds it${RST}"
    ORPHANS=$((ORPHANS + 1))
  fi
done

# ---------------------------------------------------------------------------
# Result
# ---------------------------------------------------------------------------

printf '\n'
if [[ $ERRORS -gt 0 || $ORPHANS -gt 0 ]]; then
  printf '%s%sFAIL%s  %d error(s), %d orphaned source(s).\n' \
    "$BLD" "$RED" "$RST" "$ERRORS" "$ORPHANS"
  exit 1
fi

if [[ $DRIFTED -gt 0 ]]; then
  printf '%s%sFAIL%s  %d file(s) out of date. Run: make diagrams\n' \
    "$BLD" "$RED" "$RST" "$DRIFTED"
  exit 1
fi

if [[ $SYNCED -gt 0 ]]; then
  printf '%s%sWROTE%s %d file(s) updated from source.\n' \
    "$BLD" "$GRN" "$RST" "$SYNCED"
else
  printf '%s%sPASS%s  every embedded diagram matches its source.\n' \
    "$BLD" "$GRN" "$RST"
fi
exit 0
