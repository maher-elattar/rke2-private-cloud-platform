#!/usr/bin/env bash
#
# check-public-safety.sh — publication safety check for this repository.
#
# Two independent jobs:
#
#   1. Generic checks. Look for credentials, key material, kubeconfigs,
#      Terraform state, .env files and similar, using patterns that are safe
#      to commit. These always run.
#
#   2. Private identifier checks. Look for identifiers from the environment
#      this architecture was originally built in — organisation names,
#      domains, hostnames, public addresses, VLAN IDs, the old repository
#      name. Those identifiers are exactly what must not be published, so the
#      list lives in a local file that is NOT committed. Committing a list of
#      secrets in order to scan for them defeats the purpose.
#
# Usage:
#   scripts/check-public-safety.sh            # scan the working tree
#   scripts/check-public-safety.sh --history  # also scan all Git history
#   scripts/check-public-safety.sh --help
#
# Set up the private identifier list once:
#   cp .public-safety-identifiers.example .public-safety-identifiers
#   $EDITOR .public-safety-identifiers        # one identifier per line
#
# .public-safety-identifiers is listed in .gitignore.
#
# Exit codes:
#   0  clean
#   1  findings — do not publish
#   2  usage or environment error

set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_ROOT" || exit 2

IDENTIFIER_FILE="${PUBLIC_SAFETY_IDENTIFIERS:-$REPO_ROOT/.public-safety-identifiers}"
SCAN_HISTORY=0
FINDINGS=0
CHECKS_RUN=0

if [[ -t 1 && -z "${NO_COLOR:-}" ]]; then
  RED=$'\033[0;31m'; YEL=$'\033[0;33m'; GRN=$'\033[0;32m'
  DIM=$'\033[2m'; BLD=$'\033[1m'; RST=$'\033[0m'
else
  RED=''; YEL=''; GRN=''; DIM=''; BLD=''; RST=''
fi

usage() {
  sed -n '2,/^set -uo/p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//; $d'
  exit 0
}

for arg in "$@"; do
  case "$arg" in
    --history) SCAN_HISTORY=1 ;;
    -h|--help) usage ;;
    *) echo "unknown option: $arg" >&2; exit 2 ;;
  esac
done

command -v git >/dev/null 2>&1 || { echo "git is required" >&2; exit 2; }

# Files to scan: everything Git tracks, plus anything untracked and not
# ignored. Never .git internals, and never the identifier file itself.
scan_files() {
  {
    git ls-files -z 2>/dev/null
    git ls-files -z --others --exclude-standard 2>/dev/null
  } | tr '\0' '\n' | sort -u | grep -v -E '^\.public-safety-identifiers' || true
}

mapfile -t FILES < <(scan_files)

if [[ ${#FILES[@]} -eq 0 ]]; then
  echo "no files to scan (is this a Git repository with files?)" >&2
  exit 2
fi

section() { printf '\n%s%s%s\n' "$BLD" "$1" "$RST"; }

report() {
  # report <severity> <description> <matches...>
  #
  # Match lines are truncated. Generated SVGs are a single very long line, and
  # an untruncated match buries the finding in a screenful of path data.
  local severity="$1" description="$2"; shift 2
  local colour="$RED"
  [[ "$severity" == "WARN" ]] && colour="$YEL"
  printf '  %s%s%s  %s\n' "$colour" "$severity" "$RST" "$description"
  while IFS= read -r line; do
    [[ -n "$line" ]] || continue
    if [[ ${#line} -gt 160 ]]; then
      line="${line:0:160}… (${#line} chars, truncated)"
    fi
    printf '        %s%s%s\n' "$DIM" "$line" "$RST"
  done <<< "$*"
  [[ "$severity" == "FAIL" ]] && FINDINGS=$((FINDINGS + 1))
  return 0
}

ok() { printf '  %sok%s    %s\n' "$GRN" "$RST" "$1"; }

# grep_content <extended-regex> <label> [severity]
# Scans file contents. Case-insensitive. Excludes this script, so its own
# pattern definitions are not findings.
grep_content() {
  local pattern="$1" label="$2" severity="${3:-FAIL}"
  CHECKS_RUN=$((CHECKS_RUN + 1))
  local hits
  hits=$(printf '%s\n' "${FILES[@]}" \
    | grep -v '^scripts/check-public-safety\.sh$' \
    | grep -v '^\.gitleaks\.toml$' \
    | while IFS= read -r f; do
        [[ -f "$f" ]] || continue
        grep -InEi -- "$pattern" "$f" 2>/dev/null | sed "s|^|$f:|" | head -5
      done | head -25)
  if [[ -n "$hits" ]]; then
    report "$severity" "$label" "$hits"
  else
    ok "$label"
  fi
}

# grep_path <extended-regex> <label>
# Scans file paths rather than contents.
grep_path() {
  local pattern="$1" label="$2"
  CHECKS_RUN=$((CHECKS_RUN + 1))
  local hits
  hits=$(printf '%s\n' "${FILES[@]}" | grep -Ei -- "$pattern" | head -25)
  if [[ -n "$hits" ]]; then
    report FAIL "$label" "$hits"
  else
    ok "$label"
  fi
}

printf '%spublication safety check%s  —  %s\n' "$BLD" "$RST" "$REPO_ROOT"
printf '%s%d files in scope%s\n' "$DIM" "${#FILES[@]}" "$RST"

# ---------------------------------------------------------------------------
# 1. Private identifiers from the original environment
# ---------------------------------------------------------------------------

section "1. Original-environment identifiers"

if [[ ! -f "$IDENTIFIER_FILE" ]]; then
  printf '  %sSKIP%s  no identifier file at %s\n' "$YEL" "$RST" "$IDENTIFIER_FILE"
  printf '        %scp .public-safety-identifiers.example .public-safety-identifiers%s\n' "$DIM" "$RST"
  printf '        %sthen add the real identifiers. The file is gitignored.%s\n' "$DIM" "$RST"
  printf '        %sWithout it, this section proves nothing.%s\n' "$DIM" "$RST"
else
  # One identifier per line. Blank lines and # comments ignored.
  # Lines are treated as fixed strings, matched case-insensitively.
  mapfile -t IDENTIFIERS < <(grep -vE '^\s*(#|$)' "$IDENTIFIER_FILE" | sed 's/[[:space:]]*$//')

  if [[ ${#IDENTIFIERS[@]} -eq 0 ]]; then
    printf '  %sSKIP%s  identifier file is empty\n' "$YEL" "$RST"
  else
    printf '  %sscanning for %d identifier(s)%s\n' "$DIM" "${#IDENTIFIERS[@]}" "$RST"
    ident_hits=0
    for ident in "${IDENTIFIERS[@]}"; do
      CHECKS_RUN=$((CHECKS_RUN + 1))

      # Purely numeric identifiers — VLAN IDs, account numbers — are short
      # enough that a substring search hits generated content: hashes in SVG
      # class names, colour values, coordinates. Match those on a word
      # boundary. Everything else stays a fixed-string substring search, so
      # that an organisation name still matches its domain and its object
      # names in one entry.
      if [[ "$ident" =~ ^[0-9]+$ ]]; then
        hits=$(printf '%s\n' "${FILES[@]}" | while IFS= read -r f; do
          [[ -f "$f" ]] || continue
          grep -InE "(^|[^0-9])${ident}([^0-9]|$)" -- "$f" 2>/dev/null \
            | sed "s|^|$f:|" | head -3
        done | head -10)
      else
        hits=$(printf '%s\n' "${FILES[@]}" | while IFS= read -r f; do
          [[ -f "$f" ]] || continue
          grep -Inif <(printf '%s\n' "$ident") -- "$f" 2>/dev/null \
            | sed "s|^|$f:|" | head -3
        done | head -10)
      fi

      if [[ -n "$hits" ]]; then
        report FAIL "identifier present: ${ident}" "$hits"
        ident_hits=$((ident_hits + 1))
      fi
    done
    [[ $ident_hits -eq 0 ]] && ok "no original-environment identifiers found"

    # Git history, if requested.
    if [[ $SCAN_HISTORY -eq 1 ]]; then
      printf '  %sscanning full Git history%s\n' "$DIM" "$RST"
      hist_hits=0
      # One pass over history; the log is large and re-reading it per
      # identifier is slow.
      HISTORY_DUMP="$(mktemp)"
      trap 'rm -f "$HISTORY_DUMP"' EXIT
      git log --all -p --no-color >"$HISTORY_DUMP" 2>/dev/null || true

      for ident in "${IDENTIFIERS[@]}"; do
        CHECKS_RUN=$((CHECKS_RUN + 1))
        # Same word-boundary rule as the working-tree scan: a bare number is
        # otherwise found inside generated identifiers and coordinates.
        if [[ "$ident" =~ ^[0-9]+$ ]]; then
          hits=$(grep -inE "(^|[^0-9])${ident}([^0-9]|$)" "$HISTORY_DUMP" | head -5)
        else
          hits=$(grep -Fin -- "$ident" "$HISTORY_DUMP" | head -5)
        fi
        if [[ -n "$hits" ]]; then
          report FAIL "identifier present in Git history: ${ident}" "$hits"
          hist_hits=$((hist_hits + 1))
        fi
      done
      rm -f "$HISTORY_DUMP"; trap - EXIT
      [[ $hist_hits -eq 0 ]] && ok "no original-environment identifiers in Git history"
    fi
  fi
fi

# ---------------------------------------------------------------------------
# 2. Credentials and key material
# ---------------------------------------------------------------------------

section "2. Credentials and key material"

grep_content '-----BEGIN ([A-Z ]+ )?PRIVATE KEY-----' \
  'no private keys (SSH, TLS, PGP)'

grep_content '-----BEGIN (CERTIFICATE|OPENSSH PRIVATE KEY)' \
  'no certificate or OpenSSH key material'

grep_content '\b(AKIA|ASIA)[0-9A-Z]{16}\b' \
  'no AWS access key IDs'

grep_content '\b(ghp|gho|ghu|ghs|ghr|github_pat)_[A-Za-z0-9_]{20,}' \
  'no GitHub tokens'

grep_content '\bxox[abposr]-[A-Za-z0-9-]{10,}' \
  'no Slack tokens'

grep_content '\bsk-[A-Za-z0-9]{20,}' \
  'no API keys of the sk- form'

grep_content 'eyJ[A-Za-z0-9_-]{10,}\.eyJ[A-Za-z0-9_-]{10,}\.' \
  'no JWTs'

# Assignments with a real-looking value. Placeholders in angle brackets,
# ${...}, and obvious dummies are excluded on purpose — the repository is
# expected to contain those.
grep_content \
  '\b(password|passwd|secret|token|api[_-]?key|setup[_-]?key|access[_-]?key)\b[[:space:]]*[:=][[:space:]]*["'"'"']?[A-Za-z0-9/+_.-]{12,}' \
  'no hard-coded credential assignments'

# RKE2 / K3s tokens have a recognisable shape.
grep_content '\bK10[a-f0-9]{60,}' \
  'no RKE2/K3s cluster tokens'

# A 64-hex-character string is what `openssl rand -hex 32` produces, which is
# how the cluster token was generated. Warn rather than fail: legitimate
# hashes and digests have the same shape.
grep_content '\b[a-f0-9]{64}\b' \
  'no bare 64-hex secrets (may be digests — review)' WARN

# ---------------------------------------------------------------------------
# 3. Sensitive files
# ---------------------------------------------------------------------------

section "3. Sensitive files"

grep_path '(^|/)\.env($|\.)' \
  'no .env files'

grep_path '(^|/)(kubeconfig|admin\.conf|rke2\.yaml|k3s\.yaml)$' \
  'no kubeconfigs'

grep_path '\.(pem|key|p12|pfx|jks|keystore|crt|cer)$' \
  'no certificate or key files'

grep_path '(^|/)id_(rsa|dsa|ecdsa|ed25519)($|\.)' \
  'no SSH private keys'

grep_path '\.tfstate(\.backup)?$' \
  'no Terraform state'

grep_path '(^|/)terraform\.tfvars$' \
  'no terraform.tfvars'

grep_path '(^|/)\.netrc$|(^|/)\.npmrc$|(^|/)\.docker/config\.json$' \
  'no credential config files'

grep_path '(^|/)secrets?\.(ya?ml|json)$' \
  'no files named secret(s)'

# Kubernetes Secrets carrying actual data rather than a reference.
CHECKS_RUN=$((CHECKS_RUN + 1))
secret_hits=$(printf '%s\n' "${FILES[@]}" | while IFS= read -r f; do
  [[ -f "$f" && "$f" =~ \.ya?ml$ ]] || continue
  if grep -qE '^kind:[[:space:]]*Secret' "$f" 2>/dev/null; then
    grep -nE '^[[:space:]]+[A-Za-z0-9_.-]+:[[:space:]]*["'"'"']?[A-Za-z0-9+/=]{16,}' "$f" \
      | grep -vE '<[^>]+>|\$\{|CHANGE|EXAMPLE|PLACEHOLDER|REPLACE' \
      | sed "s|^|$f:|" | head -3
  fi
done | head -10)
if [[ -n "$secret_hits" ]]; then
  report FAIL 'no Kubernetes Secrets with inline data' "$secret_hits"
else
  ok 'no Kubernetes Secrets with inline data'
fi

# ---------------------------------------------------------------------------
# 4. Non-synthetic network values
# ---------------------------------------------------------------------------
#
# Everything published here must use documentation or private ranges. This
# catches values that are neither — an address that escaped sanitization.

section "4. Network values outside the documentation ranges"

CHECKS_RUN=$((CHECKS_RUN + 1))
# Allowed: RFC 1918, RFC 5737 documentation ranges, loopback, link-local,
# 0.0.0.0, and the Kubernetes CIDRs used throughout (10.x is RFC 1918 anyway).
ip_hits=$(printf '%s\n' "${FILES[@]}" | while IFS= read -r f; do
  [[ -f "$f" ]] || continue
  # Upstream vendor logos are path data. Long coordinate runs in them
  # can match the dotted-quad pattern without being addresses.
  case "$f" in docs/assets/logos/*) continue ;; esac
  case "$f" in
    *.svg|*.d2|*.md|*.yaml|*.yml|*.sh|*.toml|Makefile) ;;
    *) continue ;;
  esac
  grep -oEn '\b((25[0-5]|2[0-4][0-9]|1[0-9]{2}|[1-9]?[0-9])\.){3}(25[0-5]|2[0-4][0-9]|1[0-9]{2}|[1-9]?[0-9])\b' "$f" 2>/dev/null \
    | grep -vE ':(10|172|192)\.' \
    | grep -vE ':(127|169\.254|0\.0\.0\.0|255\.)' \
    | grep -vE ':(192\.0\.2|198\.51\.100|203\.0\.113)\.' \
    | grep -vE ':(1\.1\.1\.1|8\.8\.8\.8|8\.8\.4\.4)$' \
    | sed "s|^|$f:|" | head -3
done | head -20)
if [[ -n "$ip_hits" ]]; then
  report FAIL 'no IPv4 addresses outside RFC 1918 / RFC 5737 ranges' "$ip_hits"
else
  ok 'no IPv4 addresses outside RFC 1918 / RFC 5737 ranges'
fi

CHECKS_RUN=$((CHECKS_RUN + 1))
# Any domain that is not example.{com,net,org} and not a well-known project,
# vendor or standards domain the documentation legitimately cites.
#
# Allowed suffixes are matched as suffixes, so Kubernetes API groups
# (gateway.networking.k8s.io, driver.longhorn.io, ...) are covered by their
# base domain rather than needing an entry each.
ALLOWED_DOMAIN_SUFFIXES='example\.(com|net|org)|k8s\.io|kubernetes\.io|cilium\.io|traefik\.io|longhorn\.io|cert-manager\.io|rke2\.io|netbird\.io|jetstack\.io|quay\.io|docker\.io|ghcr\.io|github\.com|githubusercontent\.com|github\.io|medium\.com|d2lang\.com|terrastruct\.com|letsencrypt\.org|debian\.org|proxmox\.com|w3\.org|ebpf\.io|etcd\.io|docs\.rke2\.io|shields\.io|creativecommons\.org|opensource\.org|spdx\.org|mozilla\.org|semver\.org|keepachangelog\.com|editorconfig\.org|nginx\.com'

domain_hits=$(printf '%s\n' "${FILES[@]}" | while IFS= read -r f; do
  [[ -f "$f" ]] || continue
  case "$f" in docs/assets/logos/*) continue ;; esac
  case "$f" in
    *.svg|*.d2|*.md|*.yaml|*.yml|*.toml) ;;
    *) continue ;;
  esac
  # Require at least one dot-separated label before the TLD, and exclude
  # filename-looking TLDs (.sh, .md) that would otherwise match paths.
  grep -oEn '\b[a-z0-9][a-z0-9-]*(\.[a-z0-9][a-z0-9-]*)*\.(com|net|org|io|dev|co|ai|cloud|app|xyz|me|info|biz)\b' "$f" 2>/dev/null \
    | grep -viE ":([a-z0-9-]+\.)*(${ALLOWED_DOMAIN_SUFFIXES})\$" \
    | sed "s|^|$f:|" | head -3
done | head -20)
if [[ -n "$domain_hits" ]]; then
  report WARN 'domains outside example.* and known project domains (review each)' "$domain_hits"
else
  ok 'no unexpected domains'
fi

# ---------------------------------------------------------------------------
# 5. Repository hygiene
# ---------------------------------------------------------------------------

section "5. Repository hygiene"

CHECKS_RUN=$((CHECKS_RUN + 1))
nested=$(find . -mindepth 2 -name .git -maxdepth 6 2>/dev/null | head -5)
if [[ -n "$nested" ]]; then
  report FAIL 'no nested Git repositories' "$nested"
else
  ok 'no nested Git repositories'
fi

CHECKS_RUN=$((CHECKS_RUN + 1))
remotes=$(git remote -v 2>/dev/null | head -5)
if [[ -n "$remotes" ]]; then
  printf '  %sinfo%s  Git remotes configured — confirm these are intended:\n' "$YEL" "$RST"
  while IFS= read -r line; do
    printf '        %s%s%s\n' "$DIM" "$line" "$RST"
  done <<< "$remotes"
else
  ok 'no Git remotes configured'
fi

# SVGs are published artefacts. Their text content and any embedded metadata
# is scanned by the checks above, but base64-embedded images could hide
# anything, so flag them explicitly.
grep_content 'data:image/(png|jpe?g|gif|webp);base64' \
  'no embedded raster images in SVG or Markdown'

# ---------------------------------------------------------------------------
# Result
# ---------------------------------------------------------------------------

printf '\n'
if [[ $FINDINGS -gt 0 ]]; then
  printf '%s%sFAIL%s  %d finding(s) across %d checks. Do not publish.\n' \
    "$BLD" "$RED" "$RST" "$FINDINGS" "$CHECKS_RUN"
  printf '%sReview each finding above. Warnings are advisory; FAIL entries are not.%s\n' \
    "$DIM" "$RST"
  exit 1
fi

printf '%s%sPASS%s  %d checks, no findings.\n' "$BLD" "$GRN" "$RST" "$CHECKS_RUN"
if [[ ! -f "$IDENTIFIER_FILE" ]]; then
  printf '%sNote: the original-environment identifier check was skipped.%s\n' "$YEL" "$RST"
  printf '%sThat is the check that matters most before a first publication.%s\n' "$DIM" "$RST"
fi
if [[ $SCAN_HISTORY -eq 0 ]]; then
  printf '%sNote: Git history was not scanned. Use --history before publishing.%s\n' "$DIM" "$RST"
fi
exit 0
