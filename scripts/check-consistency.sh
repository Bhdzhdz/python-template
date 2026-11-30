#!/usr/bin/env bash
# Enforce cross-file invariants to prevent drift and contradictions across root and template/.
set -euo pipefail

repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$repo"

python3 - <<'PY'
import os
import pathlib
import re
import sys
from collections import defaultdict

errors: list[str] = []


def read(path: str | pathlib.Path) -> str:
    return pathlib.Path(path).read_text(encoding="utf-8")


# 1. Auto-discovered GitHub Actions ref parity across root and template workflows
workflow_files = sorted(pathlib.Path(".github/workflows").glob("*.yml")) + [
    p for p in sorted(pathlib.Path("template/.github").rglob("*.yml")) if p.name != "dependabot.yml"
]
action_refs: dict[str, dict[str, set[str]]] = defaultdict(lambda: defaultdict(set))
for wf in workflow_files:
    for action, ref in re.findall(r"uses:\s*([A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+)@([^\s#]+)", read(wf)):
        action_refs[action][str(wf)].add(ref)
for action, per_wf in sorted(action_refs.items()):
    all_refs = {ref for refs in per_wf.values() for ref in refs}
    if len(all_refs) > 1:
        summary = {wf: sorted(refs) for wf, refs in per_wf.items()}
        errors.append(f"GitHub Action ref mismatch for {action}: {summary}")

# 2. Default python_version parity between copier.yml and root .gitlab-ci.yml
copier_text = read("copier.yml")
py_match = re.search(r"python_version:.*?default:\s*\"([0-9]+\.[0-9]+)\"", copier_text, re.S)
gitlab_match = re.search(r"uv:python([0-9]+\.[0-9]+)-", read(".gitlab-ci.yml"))
if not py_match or not gitlab_match or py_match.group(1) != gitlab_match.group(1):
    errors.append(
        f"Default python_version mismatch: copier.yml={py_match.group(1) if py_match else None}, "
        f".gitlab-ci.yml={gitlab_match.group(1) if gitlab_match else None}"
    )

# 3. Bidirectional _skip_if_exists parity + app_template smoke-test coverage
skip_block_match = re.search(r"_skip_if_exists:\n((?:\s+-\s+\"[^\"]+\"\n)+)", copier_text)
skip_entries = (
    re.findall(r'"([^"]+)"', skip_block_match.group(1)) if skip_block_match else []
)
skip_basenames = {pathlib.Path(entry).name for entry in skip_entries}
starter_basenames: set[str] = set()
for root_dir in (pathlib.Path("template/src"), pathlib.Path("template/tests")):
    for path in sorted(root_dir.rglob("*.py*.jinja")):
        m = re.search(r"([a-zA-Z0-9_]+\.py)", path.name)
        if m:
            starter_basenames.add(m.group(1))
for missing in sorted(starter_basenames - skip_basenames):
    errors.append(f"Starter file ({missing}) missing from copier.yml _skip_if_exists")
for stale in sorted(skip_basenames - starter_basenames):
    errors.append(f"Stale entry ({stale}) in copier.yml _skip_if_exists with no matching starter file")

app_tpl_match = re.search(r"app_template:.*?choices:\s*\[([^\]]+)\]", copier_text, re.S)
if not app_tpl_match:
    errors.append("Could not parse app_template choices in copier.yml")
else:
    smoke_text = read("scripts/smoke-test.sh")
    app_choices = [c.strip().strip('"').strip("'") for c in app_tpl_match.group(1).split(",")]
    for choice in app_choices:
        if choice != "none" and not re.search(rf"\b{re.escape(choice)}\b", smoke_text):
            errors.append(f"app_template choice {choice!r} is not tested in scripts/smoke-test.sh")

# 4. Shared pre-commit hook rev parity between root and template/.pre-commit-config.yaml
def parse_precommit_revs(path: str) -> dict[str, str]:
    return dict(re.findall(r"repo:\s*(https://[^\s]+)\s+rev:\s*([^\s]+)", read(path)))

root_revs = parse_precommit_revs(".pre-commit-config.yaml")
tpl_revs = parse_precommit_revs("template/.pre-commit-config.yaml")
for repo_url in sorted(set(root_revs) & set(tpl_revs)):
    if root_revs[repo_url] != tpl_revs[repo_url]:
        errors.append(
            f"Pre-commit rev mismatch for {repo_url}: "
            f"root={root_revs[repo_url]}, template={tpl_revs[repo_url]}"
        )

# 5. Full-repo quality gate count parity between check.sh and docs/justfile
check_text = read("template/scripts/check.sh")
full_repo_section = check_text.split("\nelse\n", maxsplit=1)[1]
actual_gates = len(re.findall(r"^\s+start_gate\s+", full_repo_section, re.M))
for doc_path in (
    "template/scripts/check.sh",
    "template/justfile.jinja",
    "template/.pre-commit-config.yaml",
    "template/AGENTS.md",
    "template/README.md.jinja",
):
    counts = {int(n) for n in re.findall(r"all (\d+) repo", read(doc_path))}
    if counts != {actual_gates}:
        errors.append(
            f"Gate count mismatch in {doc_path}: mentions {sorted(counts)}, "
            f"actual full-repo gates in check.sh = {actual_gates}"
        )

# 6. Quality-gate numeric threshold parity (pyproject.toml.jinja vs AGENTS.md & constitution.md.jinja)
pyproject_text = read("template/pyproject.toml.jinja")
threshold_specs = [
    ("McCabe complexity", r"max-complexity\s*=\s*(\d+)", r"McCabe[^,\n]*<=\s*(\d+)"),
    ("Cognitive complexity", r"max-complexity-allowed\s*=\s*(\d+)", r"cognitive complexity\s*<=\s*(\d+)"),
    ("Max module lines", r"max-module-lines\s*=\s*(\d+)", r"(\d+)\s+lines per module"),
    ("Min duplicate lines", r"min-similarity-lines\s*=\s*(\d+)", r"duplicate(?:d)?\s+(?:code\s+)?blocks?\s*>=\s*(\d+)\s+lines"),
    ("Branch coverage", r"fail_under\s*=\s*(\d+)", r"(\d+)%\s+branch coverage"),
]
for label, cfg_pat, doc_pat in threshold_specs:
    cfg_match = re.search(cfg_pat, pyproject_text)
    if not cfg_match:
        errors.append(f"Could not parse {label} threshold in template/pyproject.toml.jinja")
        continue
    expected_val = cfg_match.group(1)
    for doc_path in ("template/AGENTS.md", "template/.specify/memory/constitution.md.jinja"):
        doc_match = re.search(doc_pat, read(doc_path), re.I)
        if not doc_match or doc_match.group(1) != expected_val:
            errors.append(
                f"{label} threshold mismatch in {doc_path}: "
                f"doc={doc_match.group(1) if doc_match else None}, pyproject.toml={expected_val}"
            )

# 7. uv image major.minor parity with uv_build lower/upper bound
uv_match = re.search(r"ghcr\.io/astral-sh/uv:(\d+)\.(\d+)\.\d+", read("template/Dockerfile.jinja"))
build_match = re.search(
    r"uv_build>=(\d+)\.(\d+)\.0,<(\d+)\.(\d+)\.0", pyproject_text
)
if not uv_match or not build_match:
    errors.append("Could not parse uv version in Dockerfile.jinja or uv_build bound in pyproject.toml.jinja")
else:
    maj, min_v = int(uv_match.group(1)), int(uv_match.group(2))
    expected = (maj, min_v, maj, min_v + 1)
    actual = tuple(int(g) for g in build_match.groups())
    if actual != expected:
        errors.append(f"uv/uv_build mismatch: Dockerfile={maj}.{min_v}.x, pyproject.toml={actual}")

# 8. Skill symlink integrity & shell script executable bits
for link_str in ("template/.claude/skills", "template/.github/skills"):
    link = pathlib.Path(link_str)
    if not link.is_symlink():
        errors.append(f"{link_str} must be a symlink to ../.agents/skills")
    elif os.readlink(link) != "../.agents/skills" or not link.resolve().is_dir():
        errors.append(f"{link_str} points to {os.readlink(link)!r} (expected '../.agents/skills')")

for script_dir in (pathlib.Path("scripts"), pathlib.Path("template/scripts")):
    for script in sorted(script_dir.glob("*.sh")):
        if (script.stat().st_mode & 0o111) == 0:
            errors.append(f"Shell script {script} is missing executable bit (+x)")

# 9. docker run command parity between template/justfile.jinja and template/README.md.jinja
just_docker = [line.strip() for line in read("template/justfile.jinja").splitlines() if "docker run " in line]
readme_docker = [line.strip() for line in read("template/README.md.jinja").splitlines() if "docker run " in line]
if not just_docker or just_docker != readme_docker:
    errors.append(f"docker run mismatch: justfile={just_docker}, README={readme_docker}")

# 10. No redundant default pytest addopts flags in template commands
addopts_match = re.search(r"addopts\s*=\s*\[([^\]]+)\]", pyproject_text)
default_flags = (
    [f.strip().strip('"').strip("'") for f in addopts_match.group(1).split(",")]
    if addopts_match
    else []
)
redundant_flags = [f for f in default_flags if f in {"-q", "--tb=short", "--no-cov-on-fail"}]
for cmd_path in (
    "template/scripts/check.sh",
    "template/justfile.jinja",
    "template/AGENTS.md",
    "template/README.md.jinja",
    "template/.specify/memory/constitution.md.jinja",
    "template/.agents/skills/quiet-commands/SKILL.md",
):
    for line_no, line in enumerate(read(cmd_path).splitlines(), start=1):
        for cmd in re.findall(r"uv run pytest[^`#\n]*", line):
            for flag in redundant_flags:
                if re.search(rf"(?:^|\s){re.escape(flag)}(?:\s|$)", cmd):
                    errors.append(
                        f"Redundant pytest flag {flag!r} in {cmd_path}:{line_no} (already in pyproject.toml addopts)"
                    )

if errors:
    for err in errors:
        print(f"FAIL [consistency]: {err}", file=sys.stderr)
    sys.exit(1)
PY
