#!/usr/bin/env bash
# Print a compact AST symbol map (files, line ranges, typed signatures, class fields) to save discovery tokens.
# Usage: ./scripts/map.sh [path ...]
set -euo pipefail

caller_pwd="$PWD"
repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$repo_root"

if [[ $# -eq 1 && ("$1" == "-h" || "$1" == "--help") ]]; then
    echo "Usage: ./scripts/map.sh [path ...]"
    exit 0
fi

for arg in "$@"; do
    case "$arg" in
        -*)
            echo "Error: unknown option: $arg" >&2
            echo "Usage: ./scripts/map.sh [path ...]" >&2
            exit 2
            ;;
    esac
done

if [[ $# -eq 0 ]]; then
    caller_pwd="$repo_root"
    set -- src tests
fi

uv run --no-sync python - "$caller_pwd" "$repo_root" "$@" <<'PY'
import ast
import os
import pathlib
import sys

EXCLUDED_DIRS = {
    ".agents",
    ".git",
    ".import_linter_cache",
    ".mypy_cache",
    ".pytest_cache",
    ".ruff_cache",
    ".specify",
    ".venv",
    "__pycache__",
    "build",
    "dist",
    "htmlcov",
    "node_modules",
    "venv",
}


def fmt_decorators(decorators: list[ast.expr]) -> str:
    if not decorators:
        return ""
    names = [f"@{ast.unparse(d)}" for d in decorators]
    return " ".join(names) + " "


def fmt_sig(node: ast.FunctionDef | ast.AsyncFunctionDef) -> str:
    decs = fmt_decorators(node.decorator_list)
    prefix = "async def" if isinstance(node, ast.AsyncFunctionDef) else "def"
    ret = f" -> {ast.unparse(node.returns)}" if node.returns else ""
    return f"{decs}{prefix} {node.name}({ast.unparse(node.args)}){ret}"


def iter_py_files(root: pathlib.Path) -> list[pathlib.Path]:
    found: list[pathlib.Path] = []
    for dirpath, dirnames, filenames in os.walk(root):
        dirnames[:] = sorted(
            d for d in dirnames if d not in EXCLUDED_DIRS and not d.endswith((".egg-info", "_cache"))
        )
        for name in sorted(filenames):
            if name.endswith(".py"):
                found.append(pathlib.Path(dirpath) / name)
    return found


caller_pwd = pathlib.Path(sys.argv[1])
repo_root = pathlib.Path(sys.argv[2])
seen: set[pathlib.Path] = set()
files: list[pathlib.Path] = []
for raw_arg in sys.argv[3:]:
    raw_path = pathlib.Path(raw_arg)
    abs_path = raw_path if raw_path.is_absolute() else caller_pwd / raw_path
    p = pathlib.Path(os.path.relpath(abs_path, repo_root))
    if not p.exists():
        print(f"Error: path not found: {raw_arg}", file=sys.stderr)
        sys.exit(2)
    candidates = [p] if p.is_file() else iter_py_files(p)
    for c in candidates:
        if c not in seen:
            seen.add(c)
            files.append(c)

for path in files:
    src = path.read_text(encoding="utf-8")
    total_lines = len(src.splitlines())
    try:
        tree = ast.parse(src, filename=str(path))
    except SyntaxError as exc:
        print(f"{path} ({total_lines}L) [SyntaxError L{exc.lineno}: {exc.msg}]")
        continue

    print(f"{path} ({total_lines}L)")
    for node in tree.body:
        if isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef)):
            print(f"  L{node.lineno}-L{node.end_lineno}: {fmt_sig(node)}")
        elif isinstance(node, ast.TypeAlias):
            print(f"  L{node.lineno}: {ast.unparse(node)}")
        elif isinstance(node, ast.AnnAssign) and isinstance(node.target, ast.Name):
            ann = ast.unparse(node.annotation)
            print(f"  L{node.lineno}: {node.target.id}: {ann}")
        elif isinstance(node, ast.ClassDef):
            decs = fmt_decorators(node.decorator_list)
            bases = f"({', '.join(ast.unparse(b) for b in node.bases)})" if node.bases else ""
            print(f"  L{node.lineno}-L{node.end_lineno}: {decs}class {node.name}{bases}")
            for item in node.body:
                if isinstance(item, ast.AnnAssign) and isinstance(item.target, ast.Name):
                    ann = ast.unparse(item.annotation)
                    print(f"    L{item.lineno}: {item.target.id}: {ann}")
                elif isinstance(item, (ast.FunctionDef, ast.AsyncFunctionDef)):
                    print(f"    L{item.lineno}-L{item.end_lineno}: {fmt_sig(item)}")
PY
