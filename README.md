# Omnitool

Personal AI coding toolkit -- skills, workflows, and tools that augment agentic development. Built for Claude Code.

Named after the [omni-tool](https://masseffect.fandom.com/wiki/Omni-tool) from Mass Effect: a universal device that does everything.

## Quick Start

```bash
make install
```

This copies skills and agents into `~/.claude/` and injects the global rules into `~/.claude/CLAUDE.md`, so they are available in every Claude Code session. Skills follow the open [Agent Skills](https://agentskills.io/) standard.

`omni-pr-create` finds the base branch with `detect-base.sh`, which BRS Codex installs into its `brs-review` skill, so install BRS Codex too. Without it, the skill stops instead of guessing a base.

## Skills

| Skill | Description |
| ----- | ----------- |
| `omni-spec-create` | Create spec artifacts for a feature using the spec-first workflow, including a new spec that supersedes a merged one |
| `omni-spec-modify` | Change an in-flight (unmerged) feature's spec before implementation, cascading edits through the artifacts -- or any feature's, when the project constitution records Living Spec |
| `omni-spec-implement` | Implement a feature from its spec with post-implementation verification, then run `brs-preflight` on the finished branch |
| `omni-plan-implement` | Execute an approved plan-mode plan with verification and proactive test creation |
| `omni-prd-review` | Adversarial review of a PRD for its design review -- finds the domain gaps, ambiguities, contradictions, and asks beyond the product's stage that the product owner can settle, and turns them into questions; leaves engineering and dependencies to planning |
| `omni-design-review` | Adversarial engineering review of a design proposal against the code it changes -- checks its claims on the default branch and reports only what the spec must settle or fix |
| `omni-prd-program` | Turn a PRD into a program of devbot epics -- program.md, design.md, and per-epic seeds |
| `omni-spec-align` | Audit and sync an in-flight feature's spec artifacts with the implementation on its branch (any feature's, when the project constitution records Living Spec) |
| `omni-commit` | Group changes into conventional commits, propose them for approval, and commit what is approved |
| `omni-pr-create` | Create a pull request from the current branch using gh CLI, with a body checked for commit hashes, commit lists, and check numbers |
| `omni-stack-land` | Land changes across a stack of branches: build every new head in a throwaway clone, run the gates on each, show exactly what would be pushed, and push it atomically on approval |
| `omni-stack-merge` | Merge a finished stack of pull requests top down: fold each into the one below, merge the result into a landing branch, and open one pull request that describes everything going into the default branch, merged once its checks pass |
| `omni-pr-address` | Evaluate review feedback on a pull request, implement what holds up, and report back |
| `omni-release` | Review what ships since the last tag, check migrations, configuration and rollback safety, then tag and confirm the release after approval |
| `omni-timetrack` | Generate a timetrack entry summarizing work for management, for a day or any range, from commits on every branch (pushed or not), pull requests, reviews, comments, issues, Claude Code sessions and Slack, and on request enter the hours into the timetracker under each repository's billing code after you approve the exact entries |

## Agents

No agents currently shipped -- `repo-test-auditor` was consolidated into the BRS Codex `test-auditor`.

## User Rules

Global rules that apply across all projects. Each file in `rules/` is one rule. `make install` injects all of them into `~/.claude/CLAUDE.md` between `<!-- OMNITOOL-RULES-START -->` and `<!-- OMNITOOL-RULES-END -->` markers, so they load every session. Re-running the installer replaces that block in place and never touches other content (e.g. a BRS Codex block). To add a rule to the always-on set, drop a file in `rules/` and add its name to `RULES_ORDER` in `scripts/install.sh`.

| Rule | Purpose |
| ---- | ------- |
| `global-defaults` | Where scratch files go, how spec work is routed, checking a subagent's work, and how stacked pull requests merge |

## Installation

```bash
# Install skills and agents
make install

# Pull latest and reinstall
make update
```

## Adding a New Skill

1. Create `skills/{name}/SKILL.md` with `name` and a trigger-rich `description` in YAML frontmatter
2. Decide invocation: omit `disable-model-invocation` so the model auto-invokes the skill by `description`. Heavy, side-effecting workflows may still be model-invocable if they open with a mandatory confirmation gate (see `omni-spec-create` / `omni-spec-implement`); reserve `disable-model-invocation: true` for workflows that must never auto-fire (e.g. commits, PR posting)
3. Add skill instructions targeting Claude Code
4. Add it to the table above
5. Run `make install`

## Adding a New Agent

1. Start from [`templates/agent-template.md`](templates/agent-template.md): copy it to `agents/{name}.md`, remove the introductory wrapper and outer fenced block so the file begins with YAML frontmatter, then fill in `name`, `description`, and optionally `model`, `readonly`
2. Set `readonly: true` for agents that only read and report (auditors, validators); set `readonly: false` explicitly when the agent writes files or runs state-changing commands
3. Add it to the agents table above
4. Run `make install`

See [AGENTS.md](AGENTS.md) for field reference and conventions.
