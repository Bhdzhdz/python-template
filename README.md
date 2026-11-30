# Python project template (Copier)

Includes: uv (`uv_build` backend, `uv audit` dependency CVE check, PEP 735 `lint`/`test`/`dev` dependency groups), ruff (strict lint + format + McCabe complexity/size/annotations/security/print/commented-code/naming/logging gates), ty (strict type checking with `error-on-warning`), complexipy (Rust cognitive complexity gate), deptry (dependency hygiene), vulture (dead code), import-linter (acyclic module boundaries), pylint (`duplicate-code` & `max-module-lines`), codeaudit (SAST security scan), pytest 9 + coverage (native `[tool.pytest]` TOML with `strict = true`, `-q --tb=short --doctest-modules --no-cov-on-fail`), `justfile` (`rust-just` task runner), `./scripts/map.sh` (1-call AST signature/line-range/field map), `./scripts/check.sh` (single-file, `--changed`, & full-repo quiet gate runner for AI & CI), `.ignore` (token-lean `rg`/`fd` search defaults), `.gitattributes`, `.editorconfig`, `CLAUDE.md` + `AGENTS.md` + `.github/copilot-instructions.md` + `.agents/skills/` (with `.claude/skills` and `.github/skills` symlinks for Antigravity CLI, Codex, Claude Code, and GitHub Copilot), `prek` (Rust drop-in pre-commit hook runner: hygiene/ruff on commit; `./scripts/check.sh` on push), GitHub Actions + Dependabot & GitLab CI (`ci_provider`), multi-stage Dockerfile (uv), optional application boilerplate (`app_template`: `none`, `fastapi`, `slack-bolt`, `fastapi-slack-bolt`), `.gitignore`, `.dockerignore`, src/ layout with `py.typed`, [Spec Kit](https://github.com/github/spec-kit) (`.specify/` with pre-configured `constitution.md` + `speckit-*` skills in `.agents/skills`, codex integration).

## Use

```bash
uvx copier copy --trust /path/to/this/repo ~/Projects/my-new-project
# or from git: uvx copier copy --trust gh:<you>/<repo> ./my-project
```

`--trust` is needed because the template runs tasks (`git init`, `uv sync`, `prek install`).

## Update an existing project when the template changes

```bash
uvx copier update --trust
```

## Maintaining this template

```bash
./scripts/smoke-test.sh                # render template + run all gates, prek, copier update, ci_provider & app_template checks
./scripts/update-template.sh           # update pre-commit configs (prek), uv/uv_build (PyPI), GitHub Actions refs + run prek & smoke test
./scripts/update-template.sh --speckit # also refresh vendored Spec Kit (.specify/ & speckit-* skills)
./scripts/check-consistency.sh         # verify cross-file template consistency invariants (also runs via prek)
```

## Commits

Conventional Commits are enforced via [commitizen](https://commitizen-tools.github.io/commitizen/) (`commit-msg` hook; use `cz commit` for a guided prompt, `cz bump` to release) in this repo and in generated projects. In this repo run `uvx prek install` once.
