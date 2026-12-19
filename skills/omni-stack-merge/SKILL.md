---
name: omni-stack-merge
description: Merge a finished stack of pull requests into the default branch, top down, through a landing branch -- fold each pull request into the one below it, merge the result into a landing branch, and open one pull request from there that describes everything going in, so the full checks run once and the default branch gets a single merge. Use when the user wants stacked pull requests merged -- phrases like "merge the stack", "start merging", "land these stacked PRs on main". Shows the stack and asks before merging anything. Not for changing or pushing a stack's branches (use omni-stack-land), and not for a pull request with nothing stacked on it.
---

# omni-stack-merge

## Overview

A stack merges **top down**: the top pull request into the one below it, and so on, until the bottom one holds everything. That one merges into a **landing branch** cut from the default branch, and a new pull request from the landing branch describes the whole release and merges once. Each pull request in the stack keeps a page about its own part. Bottom up reaches the same files, but runs the full checks once per pull request and leaves the default branch holding part of the stack between merges.

Go bottom up only when the user wants part of the stack on the default branch before the rest is ready, or wants each pull request revertible there on its own. Say which applies, and merge those one at a time without this skill's script.

`scripts/stack-merge.sh` reads and merges only through `gh`: no local branch or worktree is touched.

## Instructions

### Phase 1: Plan

```sh
bash ~/.claude/skills/omni-stack-merge/scripts/stack-merge.sh plan --repo <owner/name> --top <number of the top pull request> > <plan file>
```

It writes the stack, top first, with each head commit and review decision. Exit 1 prints `STOP` and why: a closed or draft pull request, two pull requests on one branch, or a branch that lacks commits from the one below it. Bring the last one up to date with `/omni-stack-land`, which only the user can start.

Find the names of the checks a pull request into the default branch must pass, from the workflow files or a recently merged pull request that changed code. Pull requests higher in the stack often run only some of them.

### Phase 2: Approve

Show the plan as a table, with every review decision that is not `APPROVED` and every unresolved review thread. Name the landing branch (`landing/<what ships>`), and say that every pull request in the stack will show as merged, that the reviews stay on their pages, and whether the repository deletes merged branches. Then ask with the Guided decisions rule in the core standards:

- **Merge through a landing branch (Recommended)** -- fold, land, open the landing pull request, and merge it when its checks pass
- **Open the landing pull request only** -- stop there, for someone to read it first
- **Don't merge**

Put the landing pull request's title and full description in the recommended option's `preview`: the title goes into the default branch's history. Cover what each pull request adds, with its number; what users will notice; anything that ships switched off; what a deployment needs, such as migrations; what was not tested; and the `Closes #N` lines of every pull request in the stack.

The answer covers the plan shown. It does not cover a failed check, a new commit, or contacting a reviewer.

### Phase 3: Fold

```sh
bash ~/.claude/skills/omni-stack-merge/scripts/stack-merge.sh fold --plan <plan file>
```

After each merge it checks that the lower branch holds exactly the top pull request's files. It ends with `FOLDED`, the bottom pull request's number, and its new head. After a `STOP` partway, find the cause, then plan again from the highest pull request still open and show the new plan.

### Phase 4: Land

```sh
bash ~/.claude/skills/omni-stack-merge/scripts/stack-merge.sh land --repo <owner/name> --pr <number> --head <commit> --branch landing/<what ships>
```

It ends with `LANDED`, the branch, and its head. Open the landing pull request from that branch into the default branch with the approved title and description.

### Phase 5: Finish

Run in the background:

```sh
bash ~/.claude/skills/omni-stack-merge/scripts/stack-merge.sh finish --repo <owner/name> --pr <landing pull request> --head <its head> --checks "<name>,<name>"
```

It merges only when every named check passed, no other check failed, and neither the pull request nor its base moved meanwhile. On a `STOP`:

- **Checks did not start** -- closing and reopening the pull request starts them without a commit.
- **A check failed** -- nothing was merged. Read what failed. The landing pull request is scanned with every commit in the stack, so a secret scan can flag what the smaller pull requests passed. Report the evidence, even for a false alarm, and let the user decide.
- **The base moved** -- the checks ran against an older base. Run them again, then finish again.

### Phase 6: Verify

Confirm that the default branch contains the merge. GitHub closes linked issues only for a pull request merged into the default branch, so list any issue a pull request in the stack said it closes that is still open, and close them only on the user's go-ahead. Report each pull request's final state.

## Important Rules

- **Never merge past a failed, missing, or pending check** without the user's answer about that check
- **Never squash or rebase a fold**: the branches below would no longer share its commits
- **Never ask a reviewer for anything** as part of merging
