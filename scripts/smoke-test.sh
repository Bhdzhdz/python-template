#!/usr/bin/env bash
# Render the template into a temp dir and run the generated project's checks.
# --vcs-ref=HEAD: use the current tree (incl. uncommitted changes) instead of the latest tag.
set -euo pipefail

repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

run_copier() {
    local out
    if ! out="$(uvx copier "$@" 2>&1)"; then
        printf '%s\n' "$out" >&2
        return 1
    fi
}

out="$tmp/smoke-project"
run_copier copy --trust --defaults --vcs-ref=HEAD \
    --data project_name="Smoke Test" \
    --data description='A "quoted" test project' \
    --data author_name='Jane "Dev" Doe' \
    --data ci_provider="both" \
    "$repo" "$out"
cd "$out"
test -f .copier-answers.yml
test -f .specify/memory/constitution.md
test -f .ignore
test -f .gitattributes
test -f .editorconfig
test -f justfile
test -f CLAUDE.md
test -f .github/copilot-instructions.md
test -L .claude/skills
test -L .github/skills
test -f .claude/skills/quiet-commands/SKILL.md
test -f .github/skills/quiet-commands/SKILL.md
test -f .github/workflows/ci.yml
test -f .github/dependabot.yml
test -f .gitlab-ci.yml
test -f src/smoke_test/py.typed
assert_fails() {
    if "$@" >/dev/null 2>&1; then
        echo "Expected failure but succeeded: $*" >&2
        return 1
    fi
}

./scripts/map.sh
./scripts/map.sh . | grep -qv '\.venv'
(cd src && ../scripts/map.sh smoke_test)
assert_fails ./scripts/map.sh nonexistent_path.py
./scripts/check.sh --help >/dev/null
assert_fails ./scripts/check.sh --unknown-flag
assert_fails ./scripts/check.sh nonexistent_path.py
./scripts/check.sh --fix src/smoke_test/__init__.py tests/test_smoke.py
(cd src && ../scripts/check.sh --fix smoke_test/__init__.py)
./scripts/check.sh src/smoke_test
./scripts/check.sh tests
./scripts/check.sh .
./scripts/check.sh --fix --changed
./scripts/check.sh --fix
git add -A
uv run prek run --all-files
uv run just check
uv run pytest tests/test_smoke.py::test_version
uv build -q

# Verify copier update from latest tag -> HEAD preserves downstream-owned files (_skip_if_exists)
if latest_tag="$(git -C "$repo" describe --tags --abbrev=0 2>/dev/null)"; then
    out_update="$tmp/smoke-update"
    run_copier copy --trust --defaults --vcs-ref="$latest_tag" \
        --data project_name="Smoke Update" \
        "$repo" "$out_update"
    (
        cd "$out_update"
        git add -A
        git -c user.name="Smoke Test" -c user.email="smoke@example.com" commit -q --no-verify -m "chore: initial commit"
        echo '# custom' >> src/smoke_update/__init__.py
        git -c user.name="Smoke Test" -c user.email="smoke@example.com" commit -q --no-verify -am "feat: custom change"
        run_copier update --trust --defaults --vcs-ref=HEAD
        grep -q '# custom' src/smoke_update/__init__.py
        ./scripts/check.sh
    )
fi

# Verify ci_provider=none excludes CI configs while keeping agent shims
out_no_ci="$tmp/smoke-no-ci"
run_copier copy --trust --defaults --vcs-ref=HEAD \
    --data project_name="No CI" \
    --data ci_provider="none" \
    "$repo" "$out_no_ci"
test ! -e "$out_no_ci/.github/workflows"
test ! -e "$out_no_ci/.github/dependabot.yml"
test ! -e "$out_no_ci/.gitlab-ci.yml"
test -f "$out_no_ci/.github/copilot-instructions.md"
test -L "$out_no_ci/.github/skills"
test -L "$out_no_ci/.claude/skills"

# Verify optional app_template boilerplates pass all quality gates
for tpl in fastapi slack-bolt fastapi-slack-bolt; do
    out_tpl="$tmp/smoke-${tpl}"
    run_copier copy --trust --defaults --vcs-ref=HEAD \
        --data project_name="Smoke ${tpl}" \
        --data ci_provider="none" \
        --data app_template="$tpl" \
        "$repo" "$out_tpl"
    (
        cd "$out_tpl"
        ./scripts/check.sh
        uv build -q
    )
done
