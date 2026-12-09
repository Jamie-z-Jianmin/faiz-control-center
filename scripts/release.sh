#!/usr/bin/env bash
# One-command verify, commit, push, and optional tag-release helper for Faiz Control Center.
set -euo pipefail

REPO_DIR="$(cd -P "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_DIR"

usage() {
    cat <<'EOF'
Usage: ./scripts/release.sh [-m "commit message"] [-t vX.Y.Z] [--dry-run] [--include-untracked]

Options:
  -m, --message MSG     Commit message when working tree has changes
  -t, --tag TAG         Create annotated/lightweight tag (e.g. v0.1.1) and push to trigger GitHub Release
  --dry-run             Run privacy scan, syntax checks, and full unit tests without committing or pushing
  --include-untracked   Allow staging untracked files (git add -A) instead of tracked updates only
  -h, --help            Show this help
EOF
}

MSG=""
TAG=""
DRY_RUN=0
INCLUDE_UNTRACKED=0

while [ $# -gt 0 ]; do
    case "$1" in
        -m|--message)
            [ $# -ge 2 ] || { echo "Missing argument for $1" >&2; exit 1; }
            MSG="$2"
            shift 2
            ;;
        -t|--tag)
            [ $# -ge 2 ] || { echo "Missing argument for $1" >&2; exit 1; }
            TAG="$2"
            shift 2
            ;;
        --dry-run)
            DRY_RUN=1
            shift
            ;;
        --include-untracked)
            INCLUDE_UNTRACKED=1
            shift
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            if [ -z "$MSG" ]; then
                MSG="$1"
                shift
            else
                echo "Unknown argument: $1" >&2
                usage >&2
                exit 1
            fi
            ;;
    esac
done

_pick_python() {
    if [ -n "${FAIZ_DASH_PYTHON:-}" ] && [ -x "${FAIZ_DASH_PYTHON}" ]; then
        echo "${FAIZ_DASH_PYTHON}"
        return 0
    fi
    local cand
    for cand in "$REPO_DIR/.venv/bin/python" "$HOME/.venvs/faiz/bin/python" "$HOME/.venvs/faiz-dash/bin/python"; do
        if [ -x "$cand" ]; then
            echo "$cand"
            return 0
        fi
    done
    if command -v python3 >/dev/null 2>&1 && python3 -c "import textual" >/dev/null 2>&1; then
        command -v python3
        return 0
    fi
    for cand in "$HOME"/.venvs/*/bin/python; do
        if [ -x "$cand" ] && "$cand" -c "import textual" >/dev/null 2>&1; then
            echo "$cand"
            return 0
        fi
    done
    command -v python3
}

PY_BIN="$(_pick_python)"
echo "[release] Using Python: $PY_BIN"

echo "[release] 1/4 Privacy & personal-path scan..."
PRIVACY_RE="($HOME|/Users/[A-Za-z0-9._-]+/|/home/[A-Za-z0-9._-]+/|-----BEGIN (RSA |EC |OPENSSH |DSA )?PRIVATE KEY-----|ghp_[A-Za-z0-9]{20,}|AIza[0-9A-Za-z_-]{35}|ya29\.[A-Za-z0-9._-]{25,}|1//[A-Za-z0-9_-]{20,}|GOCSPX-[A-Za-z0-9_-]{12,}|[A-Za-z0-9-]+@[A-Za-z0-9-]+\.iam\.gserviceaccount\.com|gen-lang-client-[0-9]{6,}|projects/[0-9]{10,13})"
if grep -rnI --exclude-dir=__pycache__ --exclude-dir=.git --exclude-dir=.venv --exclude-dir=venv --exclude-dir=build --exclude-dir=dist --exclude-dir='*.egg-info' --exclude='.release-privacy-patterns*' -E "$PRIVACY_RE" . ; then
    echo "[release] ERROR: Sensitive or machine-specific pattern detected above!" >&2
    exit 1
fi
for pf in ".release-privacy-patterns" ".release-privacy-patterns.local" "${XDG_CONFIG_HOME:-$HOME/.config}/faiz-dash/privacy-patterns"; do
    if [ -f "$pf" ]; then
        if grep -rnI --exclude-dir=__pycache__ --exclude-dir=.git --exclude-dir=.venv --exclude-dir=venv --exclude-dir=build --exclude-dir=dist --exclude-dir='*.egg-info' --exclude='.release-privacy-patterns*' -i -f "$pf" . ; then
            echo "[release] ERROR: Local privacy pattern ($pf) matched above!" >&2
            exit 1
        fi
    fi
done

echo "[release] 2/4 Shell syntax checks..."
bash -n install.sh docs/site/install.sh scripts/statusline.sh scripts/release.sh bin/faiz-dash bin/_faiz_dash_hook.sh

echo "[release] 3/4 Running full unittest suite..."
PYTHONPATH=src "$PY_BIN" -m unittest discover -s tests -v

CUR_BRANCH="$(git rev-parse --abbrev-ref HEAD)"
if [ "$DRY_RUN" = "1" ]; then
    if [ "$CUR_BRANCH" != "main" ]; then
        echo "[release] WARNING: current branch is '$CUR_BRANCH' (non-dry-run requires 'main')." >&2
    fi
    echo "[release] DRY_RUN complete. All checks passed."
    exit 0
fi

if [ "$CUR_BRANCH" != "main" ]; then
    echo "[release] ERROR: Refusing to release from branch '$CUR_BRANCH'; switch to 'main' first." >&2
    exit 1
fi

UNTRACKED_FILES="$(git ls-files --others --exclude-standard)"
if [ -n "$UNTRACKED_FILES" ] && [ "$INCLUDE_UNTRACKED" != "1" ]; then
    echo "[release] ERROR: Untracked files detected (stage manually or pass --include-untracked):" >&2
    echo "$UNTRACKED_FILES" >&2
    exit 1
fi

echo "[release] 4/4 Staging, committing, and pushing..."
if [ -n "$(git status --porcelain)" ]; then
    [ -n "$MSG" ] || MSG="chore: update Faiz Control Center"
    if [ "$INCLUDE_UNTRACKED" = "1" ]; then
        git add -A
    else
        git add -u
    fi
    git commit -m "$MSG"
fi

git push origin main

if [ -n "$TAG" ]; then
    git tag "$TAG"
    git push origin "$TAG"
    echo "[release] Pushed tag $TAG -> GitHub Release workflow triggered."
fi

echo "[release] Done! GitHub & Cloudflare Pages will sync within ~10s."
