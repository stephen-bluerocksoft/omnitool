#!/usr/bin/env bash
# Omnitool - Merge a stack of pull requests into its base, top down.
#
# Usage:
#   stack-merge.sh plan   --repo OWNER/NAME --top NUMBER
#   stack-merge.sh fold   --plan FILE
#   stack-merge.sh land   --repo OWNER/NAME --pr NUMBER --head SHA --branch NAME
#   stack-merge.sh finish --repo OWNER/NAME --pr NUMBER --head SHA --checks "NAME,NAME"
#
# plan    read-only. Walks from the top pull request down to the default branch
#         and prints the plan, tab-separated: repo, tree (the top's files), then
#         one "pr NUMBER HEAD BASE REVIEW" line each, top first.
# fold    merges each pull request into the one below, with merge commits. Every
#         branch must still be where the plan found it, and must hold the top's
#         exact files afterwards. Ends with "FOLDED NUMBER HEAD".
# land    creates the landing branch from the default branch and merges the folded
#         bottom pull request into it. Ends with "LANDED NAME HEAD".
# finish  waits for the checks of the landing pull request, then merges it.
#
# Exit 0 done, 1 "STOP" with the reason, 2 wrong usage or environment.
# STACK_MERGE_WAIT is the seconds between looks at GitHub (default 5).

set -e
set -o pipefail
set -u

WAIT=${STACK_MERGE_WAIT:-5}
LOOKS=24
TAB=$(printf '\t')

usage() { echo "stack-merge.sh: $*" >&2; exit 2; }
stop() { echo "STOP: $*" >&2; exit 1; }

command -v gh >/dev/null || usage "gh is not installed"
[ $# -gt 0 ] || usage "name a command: plan, fold, land, or finish"
command=$1
shift
repo="" top="" plan="" pr="" head="" checks="" branch=""
while [ $# -gt 0 ]; do
    [ $# -ge 2 ] || usage "$1 needs a value"
    case $1 in
        --repo) repo=$2 ;;
        --top) top=$2 ;;
        --plan) plan=$2 ;;
        --pr) pr=$2 ;;
        --head) head=$2 ;;
        --checks) checks=$2 ;;
        --branch) branch=$2 ;;
        *) usage "unknown option $1" ;;
    esac
    shift 2
done

view() { gh pr view "$1" --repo "$repo" --json "$2" --jq "$3"; }
tree_of() { gh api "repos/$repo/git/commits/$1" --jq .tree.sha; }
tip_of() { gh api "repos/$repo/git/ref/heads/$1" --jq .object.sha; }

# GitHub works out whether a pull request can merge some time after it changes.
# merge NUMBER HEAD BASE: merges only that head into that base.
merge() {
    local state="" look=0
    while [ "$look" -lt "$LOOKS" ]; do
        state=$(view "$1" state,baseRefName,headRefOid,mergeable \
            '[.state, .baseRefName, .headRefOid, .mergeable] | join(" ")')
        [ "$state" != "OPEN $3 $2 MERGEABLE" ] || break
        case $state in *" CONFLICTING") break ;; esac
        look=$((look + 1))
        sleep "$WAIT"
    done
    [ "$state" = "OPEN $3 $2 MERGEABLE" ] || stop "#$1 is '$state', expected 'OPEN $3 $2 MERGEABLE'"
    gh pr merge "$1" --repo "$repo" --merge --match-head-commit "$2" >&2 || stop "GitHub refused to merge #$1"
    state=$(view "$1" state .state)
    [ "$state" = MERGED ] || stop "#$1 is $state after its merge"
}

do_plan() {
    [ -n "$repo" ] && [ -n "$top" ] || usage "plan needs --repo and --top"
    local default number=$top lines="" first="" row state draft fork sha base review below behind seen=" "
    default=$(gh api "repos/$repo" --jq .default_branch)
    while :; do
        case $seen in *" $number "*) stop "#$number appears twice in the stack" ;; esac
        seen="$seen$number "
        row=$(view "$number" state,isDraft,isCrossRepository,headRefOid,baseRefName,reviewDecision \
            '[.state, .isDraft, .isCrossRepository, .headRefOid, .baseRefName, (.reviewDecision | if . == "" or . == null then "NONE" else . end)] | join(" ")')
        read -r state draft fork sha base review <<<"$row"
        [ "$state" = OPEN ] || stop "#$number is $state"
        [ "$draft" = false ] || stop "#$number is a draft"
        [ "$fork" = false ] || stop "#$number comes from a fork"
        [ -n "$first" ] || first=$sha
        lines="$lines${lines:+
}pr$TAB$number$TAB$sha$TAB$base$TAB$review"
        [ "$base" != "$default" ] || break
        below=$(gh pr list --repo "$repo" --head "$base" --state open --json number --jq '.[].number')
        case $below in
            "") stop "#$number is based on $base, which has no open pull request" ;;
            *[!0-9]*) stop "$base has more than one open pull request" ;;
        esac
        behind=$(gh api "repos/$repo/compare/$base...$sha" --jq .behind_by)
        [ "$behind" = 0 ] || stop "#$number lacks $behind commits of $base; bring the stack up to date first"
        number=$below
    done
    printf 'repo\t%s\ntree\t%s\n%s\n' "$repo" "$(tree_of "$first")" "$lines"
}

do_fold() {
    [ -f "$plan" ] || usage "fold needs --plan and a file"
    local tree want="" prev="" prev_base="" number sha base tip
    repo=$(awk -F'\t' '$1 == "repo" { print $2 }' "$plan")
    tree=$(awk -F'\t' '$1 == "tree" { print $2 }' "$plan")
    [ -n "$repo" ] && [ -n "$tree" ] || usage "$plan is not a plan"
    while read -r _ number sha base _; do
        if [ -n "$prev" ]; then
            tip=$(tip_of "$prev_base")
            [ "$tip" = "$sha" ] || stop "$prev_base moved since the plan; nothing was merged into it"
            merge "$prev" "$want" "$prev_base"
            want=$(tip_of "$prev_base")
            [ "$(tree_of "$want")" = "$tree" ] || stop "$prev_base does not hold the top's files after #$prev"
            echo "#$prev merged into $prev_base, now $want"
        else
            want=$sha
        fi
        prev=$number prev_base=$base
    done < <(awk -F'\t' '$1 == "pr"' "$plan")
    [ -n "$prev" ] || usage "$plan lists no pull request"
    echo "FOLDED $prev $want"
}

do_land() {
    [ -n "$repo" ] && [ -n "$pr" ] && [ -n "$head" ] && [ -n "$branch" ] \
        || usage "land needs --repo, --pr, --head, and --branch"
    local base
    [ "$(view "$pr" headRefOid .headRefOid)" = "$head" ] || stop "#$pr is not at $head"
    base=$(gh api "repos/$repo" --jq .default_branch)
    [ "$(view "$pr" baseRefName .baseRefName)" = "$base" ] || stop "#$pr is not based on $base; fold the stack first"
    gh api "repos/$repo/git/refs" -f ref="refs/heads/$branch" -f sha="$(tip_of "$base")" >/dev/null \
        || stop "could not create $branch"
    gh pr edit "$pr" --repo "$repo" --base "$branch" >&2 || stop "could not point #$pr at $branch"
    merge "$pr" "$head" "$branch"
    echo "LANDED $branch $(tip_of "$branch")"
}

# Each check as "bucket<TAB>name". gh exits non-zero while one is pending or failed, and when there are none.
checks_now() {
    gh pr checks "$pr" --repo "$repo" --json name,bucket --jq '.[] | [.bucket, .name] | join("\t")' 2>/dev/null || true
}

# The named checks GitHub has not started for this head.
missing_checks() {
    local now name
    now=$(checks_now | cut -f2)
    while IFS= read -r name; do
        grep -qxF -- "$name" <<<"$now" || echo "$name"
    done < <(tr ',' '\n' <<<"$checks")
}

do_finish() {
    [ -n "$repo" ] && [ -n "$pr" ] && [ -n "$head" ] && [ -n "$checks" ] \
        || usage "finish needs --repo, --pr, --head, and --checks"
    local base start look=0 missing now bad
    base=$(view "$pr" baseRefName .baseRefName)
    start=$(tip_of "$base")
    [ "$(view "$pr" headRefOid .headRefOid)" = "$head" ] || stop "#$pr is not at $head"
    while missing=$(missing_checks); [ -n "$missing" ]; do
        look=$((look + 1))
        [ "$look" -lt "$LOOKS" ] || stop "checks did not start on #$pr: $(paste -sd, - <<<"$missing")"
        sleep "$WAIT"
    done
    echo "waiting for the checks of #$pr at $head"
    # Its exit code is not used: every result is read again below.
    gh pr checks "$pr" --repo "$repo" --watch --interval 20 >/dev/null 2>&1 || true
    now=$(checks_now)
    bad=$(awk -F'\t' '$1 != "pass" && $1 != "skipping" { print $2 " (" $1 ")" }' <<<"$now")
    [ -z "$bad" ] || stop "#$pr not merged; checks not passed: $(paste -sd, - <<<"$bad")"
    missing=$(missing_checks)
    [ -z "$missing" ] || stop "#$pr not merged; checks missing: $(paste -sd, - <<<"$missing")"
    while IFS= read -r name; do
        grep -qxF -- "pass$TAB$name" <<<"$now" || stop "#$pr not merged; $name did not run"
    done < <(tr ',' '\n' <<<"$checks")
    [ "$(tip_of "$base")" = "$start" ] || stop "#$pr not merged; $base moved while its checks ran"
    merge "$pr" "$head" "$base"
    echo "MERGED $pr $(view "$pr" mergeCommit .mergeCommit.oid)"
}

case $command in
    plan) do_plan ;;
    fold) do_fold ;;
    land) do_land ;;
    finish) do_finish ;;
    *) usage "unknown command $command" ;;
esac
