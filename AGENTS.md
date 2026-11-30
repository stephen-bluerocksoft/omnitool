# AGENTS.md - Omnitool

This file guides AI coding agents working on the Omnitool repository. For human-facing documentation, see [README.md](README.md).

## Project Overview

Omnitool is a personal collection of AI coding tools, skills, agents, and workflows. It is built for Claude Code, and installs skills, agents, and rules globally for use across all projects.

This is a **content-only repository** -- it contains Markdown files, shell scripts, and a Makefile. There is no application code and no package manager. Some skills bundle a shell script, and one, `omni-timetrack`, two standard-library-only Python scripts. `scripts/collect.py` converts timestamps across timezones, removes duplicate commits left by rebases, and streams large session transcripts, which bash would spread across hard-to-read `date` and `jq` workarounds; `scripts/allocate.py` splits a day's hours across billing rates with exact decimal rounding, reading the rates from `~/.config/omni-timetrack/billing.toml`, which stays out of this public repository because it names clients and billing codes; `billing.example.toml` shows its shape.

Skills follow the open [Agent Skills](https://agentskills.io/) standard. This repository follows the [AGENTS.md](https://agents.md/) open format for agent guidance.

Root `CLAUDE.md` is a one-line shim containing `@AGENTS.md`. Claude Code's built-in AGENTS.md support loads this file by default only when a repository has no `CLAUDE.md`, and a person can switch it off, so the import is what guarantees it loads in Claude Code; the built-in never loads an imported file twice. Do not delete it, and do not copy content into it -- this file stays the single source.

## Setup Commands

- Check skill frontmatter (description length, no angle brackets) and the always-loaded rules' size ceiling: `make check`. The rules load into every session, so `RULES_MAX_LINES` and `RULES_MAX_WORDS` in `scripts/check-skills.sh` only move down; a PR that grows the rules raises them with its reason
- Run the tests of the skills' scripts: `make test`
- Lint every Markdown file: `make lint`
- Install globally: `make install`
- Pull latest and reinstall: `make update`
- View all targets: `make help`

## Directory Structure

```text
omnitool/
  agents/     # Subagent definitions (installed to ~/.claude/agents/)
  skills/     # Skill directories ({name}/SKILL.md, installed to ~/.claude/skills/)
  rules/      # Global rules (injected into ~/.claude/CLAUDE.md by install.sh)
  scripts/    # Installation scripts
  tests/      # Tests run by make test, mirroring the path of the script they test
  templates/  # Template for new agents (repo-only; not installed by install.sh)
```

## Code Style

- All content files are Markdown (`.md`)
- Shell scripts use `bash` with `set -e` and `set -o pipefail`; one a skill runs is in that skill's `scripts/`, runs under bash 3.2, and has a test at the mirrored path under `tests/`
- Python scripts use only the standard library, need Python 3.11 or newer, and pass Ruff with the BRS Codex `templates/python/ruff.toml`
- No emojis in any Markdown file
- Follow markdownlint standards -- `make lint` enforces them, and the rules the repo turns off are documented with their reasons in `.markdownlint.jsonc`
- Conventional commits: `feat:`, `fix:`, `docs:`, `refactor:`, `chore:`
- Commit subject line must be 50 characters or less, body wraps at 72

## Naming Conventions

| Content Type | Pattern | Example |
| ------------ | ------- | ------- |
| Skills | `{name}/SKILL.md` within `skills/` | `omni-commit/SKILL.md` |
| Agents | `{purpose}.md` | `repo-test-auditor.md` |

## Creating New Skills

1. Create `skills/{name}/SKILL.md`
2. Include YAML frontmatter with `name` and a trigger-rich `description`. Add `disable-model-invocation: true` only for heavy, side-effecting workflows that should stay slash-command-only; omit it for reference/lightweight skills so the model auto-invokes them by `description`
3. Add skill instructions targeting Claude Code. Where a workflow is heavy and side-effecting, open the skill with a mandatory confirmation gate rather than setting `disable-model-invocation: true` (see `omni-spec-create`)
4. Update `README.md` to list the new skill
5. Run `make install` to deploy

## Creating New Agents

1. Copy `templates/agent-template.md` to `agents/{purpose}.md`, remove the introductory lines and the outer fenced block so the file begins with YAML frontmatter (`---`), then replace placeholders. Use lowercase hyphenated filenames; the stem should match `name` in frontmatter
2. Include YAML frontmatter with `name`, `description`, `model`, and `readonly` set explicitly when intent matters
3. Set `model: inherit` (default, uses parent model) or a specific model ID
4. Set `readonly: true` for agents that only read and report (auditors, validators); set `readonly: false` explicitly for agents that create or update files
5. Prefer delegation hints in `description`: use **"Use proactively when..."** when the agent should often be delegated; add scope (tools, branch, layout) when triggers depend on them
6. Update `README.md` to list the new agent
7. Run `make install` to deploy

### Agent configuration fields

| Field | Type | Default | Description |
| ----- | ---- | ------- | ----------- |
| `name` | string | from filename | Display name and identifier (lowercase, hyphens) |
| `description` | string | -- | Short description; parent agents use this to choose delegation |
| `model` | string | `inherit` | `inherit` (parent model) or a specific model ID |
| `readonly` | boolean | `false` | Restricts write permissions (no file edits, no state-changing shell) |
| `is_background` | boolean | `false` | Runs in background without blocking the parent agent |

Claude Code honors `readonly` in subagent frontmatter. If you later reuse the same Markdown in another product, check that product's subagent docs for equivalent controls.

## Installation

`scripts/install.sh` copies skills to `~/.claude/skills/`, agents to `~/.claude/agents/`, and injects the `rules/` files into `~/.claude/CLAUDE.md` between OMNITOOL markers. The install is idempotent and safe to run alongside the BRS Codex installer (which owns a separate marker block). `omni-pr-create` depends on that installer: it runs `~/.claude/skills/brs-review/scripts/detect-base.sh`.

## Key concepts

- Open formats: [AGENTS.md](https://agents.md/) (this file) and [Agent Skills](https://agentskills.io/) for all `skills/*/SKILL.md` content.
- **Progressive disclosure** (skills): discovery loads `name`/`description`; keep each `SKILL.md` focused and add `references/` when instructions grow long.

## Do NOT

- Add emojis to any Markdown file
- Place persistent files in `temp/` -- it is gitignored
- Skip updating `README.md` when adding new skills or agents
