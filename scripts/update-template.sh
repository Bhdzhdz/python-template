#!/usr/bin/env bash
# Update pinned versions across the template repository:
# 1. Pre-commit hook revisions in root and template/.pre-commit-config.yaml (via prek)
# 2. Pinned uv image tag in template/Dockerfile.jinja and uv_build version bound in template/pyproject.toml.jinja (from PyPI)
# 3. GitHub Actions refs in template CI workflow (synced from root .github/workflows/ci.yml)
# 4. Vendored Spec Kit files in template/.specify/ and template/.agents/skills/speckit-* (when --speckit is passed)
set -euo pipefail

repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$repo"

usage() {
    cat <<'EOF'
Usage: ./scripts/update-template.sh [--speckit] [--no-test]
  --speckit   Also refresh vendored Spec Kit files (preserving constitution.md.jinja)
  --no-test   Skip running prek and smoke-test.sh after updating
  -h, --help  Show this help message
EOF
}

sync_speckit=0
run_tests=1
for arg in "$@"; do
    case "$arg" in
        -h|--help)
            usage
            exit 0
            ;;
        --speckit) sync_speckit=1 ;;
        --no-test) run_tests=0 ;;
        *)
            echo "Error: unknown option: $arg" >&2
            usage >&2
            exit 2
            ;;
    esac
done

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

sed_in_place() {
    local expr="$1"
    local file="$2"
    sed -E "$expr" "$file" > "$tmp/sed.out"
    mv "$tmp/sed.out" "$file"
}

echo "==> Updating pre-commit hooks (root & template)..."
uvx prek update -c .pre-commit-config.yaml
uvx prek update -c template/.pre-commit-config.yaml

echo "==> Syncing uv version in template/Dockerfile.jinja and template/pyproject.toml.jinja..."
uv_ver="$(python3 -c 'import json, urllib.request; print(json.loads(urllib.request.urlopen("https://pypi.org/pypi/uv/json", timeout=10).read())["info"]["version"])' 2>/dev/null || uv --version | awk '{print $2}')"
if [[ "$uv_ver" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    sed_in_place "s|(ghcr\.io/astral-sh/uv:)[0-9]+\.[0-9]+\.[0-9]+|\1${uv_ver}|g" template/Dockerfile.jinja
    IFS='.' read -r uv_maj uv_min _ <<< "$uv_ver"
    uv_next_min=$((uv_min + 1))
    sed_in_place "s|uv_build>=[0-9]+\.[0-9]+\.[0-9]+,<[0-9]+\.[0-9]+\.[0-9]+|uv_build>=${uv_maj}.${uv_min}.0,<${uv_maj}.${uv_next_min}.0|g" template/pyproject.toml.jinja
else
    echo "Warning: skipping uv sync (non-semver version: ${uv_ver:-empty})" >&2
fi

echo "==> Syncing GitHub Actions versions from root CI to update & template workflows..."
template_ci="template/.github/{% if ci_provider in ['github', 'both'] %}workflows{% endif %}/ci.yml"
for action in "actions/checkout" "astral-sh/setup-uv"; do
    ref="$(grep -Eo "${action}@[^[:space:]]+" .github/workflows/ci.yml | head -n 1 || true)"
    if [[ -n "$ref" ]]; then
        for wf in ".github/workflows/update.yml" "$template_ci"; do
            sed_in_place "s|${action}@[^[:space:]]+|${ref}|g" "$wf"
        done
    fi
done

if [[ "$sync_speckit" -eq 1 ]]; then
    echo "==> Updating vendored Spec Kit files..."
    cp template/.specify/memory/constitution.md.jinja "$tmp/constitution.md.jinja"
    rm -rf template/.specify template/.agents/skills/speckit-*
    (
        cd template
        uvx --from git+https://github.com/github/spec-kit.git specify init --here --ai codex --ai-skills --script sh --no-git --force
    )
    mv "$tmp/constitution.md.jinja" template/.specify/memory/constitution.md.jinja
    rm -f template/.specify/memory/constitution.md
fi

if [[ "$run_tests" -eq 1 ]]; then
    echo "==> Running root pre-commit checks..."
    uvx prek run --all-files

    echo "==> Running template smoke test..."
    ./scripts/smoke-test.sh
fi

echo "==> Summary of changes:"
git diff --stat
