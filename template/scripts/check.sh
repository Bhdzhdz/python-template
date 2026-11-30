#!/usr/bin/env bash
# Unified quality gate runner. Prints output ONLY on failure to minimize token usage.
# Usage:
#   ./scripts/check.sh [--fix]                         # Run all 11 repo-wide gates + coverage
#   ./scripts/check.sh [--fix] --changed               # Fast check on git-changed Python files
#   ./scripts/check.sh [--fix] path/to/file.py [...]   # Fast check on specific file(s) + matching unit tests
set -uo pipefail

caller_pwd="$PWD"
repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$repo_root" || exit 1

usage() {
    cat <<'EOF'
Usage:
  ./scripts/check.sh [--fix]                         Run all 11 repo-wide gates + coverage
  ./scripts/check.sh [--fix] --changed               Fast check on git-changed Python files
  ./scripts/check.sh [--fix] path/to/file.py [...]   Fast check on specific file(s)/dir(s) + matching tests
EOF
}

fix=0
changed=0
raw_targets=()
for arg in "$@"; do
    case "$arg" in
        -h|--help)
            usage
            exit 0
            ;;
        --fix) fix=1 ;;
        --changed) changed=1 ;;
        -*)
            echo "Error: unknown option: $arg" >&2
            usage >&2
            exit 2
            ;;
        *) raw_targets+=("$arg") ;;
    esac
done

targets=()
full_repo=0
if [[ ${#raw_targets[@]} -gt 0 ]]; then
    while IFS= read -r rel; do
        [[ -z "$rel" ]] && continue
        if [[ "$rel" == "." ]]; then
            full_repo=1
        elif [[ ! -e "$rel" ]]; then
            echo "Error: path not found: $rel" >&2
            exit 2
        else
            targets+=("$rel")
        fi
    done < <(
        uv run --no-sync python - "$caller_pwd" "$repo_root" "${raw_targets[@]}" <<'PY'
import os
import pathlib
import sys

caller_pwd = pathlib.Path(sys.argv[1])
repo_root = pathlib.Path(sys.argv[2])
for raw_arg in sys.argv[3:]:
    raw_path = pathlib.Path(raw_arg)
    abs_path = raw_path if raw_path.is_absolute() else caller_pwd / raw_path
    print(os.path.relpath(abs_path, repo_root))
PY
    )
fi

if [[ "$full_repo" -eq 1 ]]; then
    targets=()
fi

if [[ "$changed" -eq 1 ]]; then
    while IFS= read -r f; do
        [[ -n "$f" && -f "$f" ]] && targets+=("$f")
    done < <(
        {
            git diff --name-only --diff-filter=ACMRTUXB -- '*.py' 2>/dev/null || true
            git diff --cached --name-only --diff-filter=ACMRTUXB -- '*.py' 2>/dev/null || true
            git ls-files --others --exclude-standard -- '*.py' 2>/dev/null || true
        } | sort -u
    )
    if [[ ${#targets[@]} -eq 0 ]]; then
        echo "ok: no changed python files"
        exit 0
    fi
fi

failed=0
tmp_dir="$(mktemp -d)"
trap 'rm -rf "$tmp_dir"' EXIT

gate_names=()
gate_pids=()
gate_logs=()
gate_idx=0

start_gate() {
    local name="$1"
    shift
    local log="$tmp_dir/gate_${gate_idx}.log"
    gate_names+=("$name")
    gate_logs+=("$log")
    gate_idx=$((gate_idx + 1))
    "$@" >"$log" 2>&1 &
    gate_pids+=("$!")
}

wait_gates() {
    local i pid name log total_lines
    for i in "${!gate_pids[@]}"; do
        pid="${gate_pids[$i]}"
        name="${gate_names[$i]}"
        log="${gate_logs[$i]}"
        if ! wait "$pid"; then
            echo "FAIL [$name]:"
            total_lines="$(awk 'END { print NR }' "$log")"
            if [[ "$total_lines" -gt 60 ]]; then
                head -n 30 "$log" || true
                echo "... ($((total_lines - 60)) lines truncated) ..."
                tail -n 30 "$log" || true
            else
                cat "$log"
            fi
            failed=1
        fi
    done
}

if [[ ${#targets[@]} -gt 0 ]]; then
    if [[ "$fix" -eq 1 ]]; then
        uv run ruff check --fix -q "${targets[@]}" || true
        uv run ruff format -q "${targets[@]}"
    fi
    start_gate "ruff-lint" uv run ruff check "${targets[@]}"
    start_gate "ruff-format" uv run ruff format --check -q "${targets[@]}"
    start_gate "ty" uv run ty check "${targets[@]}"
    start_gate "complexipy" uv run complexipy "${targets[@]}"

    pytest_targets=()
    has_src_target=0
    matched_unit_tests=0
    for target in "${targets[@]}"; do
        if [[ ("$target" == "src" || "$target" == src/*) && (-f "$target" || -d "$target") ]]; then
            has_src_target=1
            pytest_targets+=("$target")
            start_gate "codeaudit ($target)" uv run codeaudit cimode "$target"
            if [[ -f "$target" ]]; then
                base="$(basename "$target" .py)"
                while IFS= read -r tf; do
                    if [[ -n "$tf" ]]; then
                        pytest_targets+=("$tf")
                        matched_unit_tests=1
                    fi
                done < <(find tests -type f -name "test_${base}.py" 2>/dev/null || true)
            fi
        elif [[ ("$target" == "tests" || "$target" == tests/*) && (-f "$target" || -d "$target") ]]; then
            pytest_targets+=("$target")
            matched_unit_tests=1
        fi
    done

    if [[ "$has_src_target" -eq 1 && "$matched_unit_tests" -eq 0 ]]; then
        pytest_targets+=("tests")
    fi

    if [[ ${#pytest_targets[@]} -gt 0 ]]; then
        unique_tests=()
        while IFS= read -r ut; do
            [[ -n "$ut" ]] && unique_tests+=("$ut")
        done < <(printf '%s\n' "${pytest_targets[@]}" | sort -u)
        start_gate "pytest" uv run pytest "${unique_tests[@]}" -x
    fi
    wait_gates
else
    if [[ "$fix" -eq 1 ]]; then
        uv run ruff check --fix -q . || true
        uv run ruff format -q .
    fi
    start_gate "ruff-lint" uv run ruff check .
    start_gate "ruff-format" uv run ruff format --check -q .
    start_gate "ty" uv run ty check
    start_gate "deptry" uv run deptry .
    start_gate "vulture" uv run vulture
    start_gate "import-linter" uv run lint-imports
    start_gate "pylint" uv run pylint
    start_gate "codeaudit" uv run codeaudit cimode src
    start_gate "uv-audit" uv audit --preview-features audit-command --locked
    start_gate "complexipy" uv run complexipy
    start_gate "pytest" uv run pytest -x --cov
    wait_gates
fi

if [[ "$failed" -eq 0 ]]; then
    echo "ok: all checks passed"
fi
exit "$failed"
