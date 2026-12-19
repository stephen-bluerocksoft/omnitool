#!/usr/bin/env bash
# Omnitool - Tests for skills/omni-stack-merge/scripts/stack-merge.sh
#
# Runs the script against a fake gh whose GitHub is a directory: a stack of
# three pull requests, merged for real in a temporary git repository. Checks the
# order of the merges, and that nothing merges when anything is off.
#
# Usage: make test

set -e
set -o pipefail
set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "$SCRIPT_DIR/../../../.." && pwd)"
MERGE="$REPO_DIR/skills/omni-stack-merge/scripts/stack-merge.sh"

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

# Git exports these to a rebase's commands and to hooks in a linked worktree,
# where they would aim every git command below at that repository.
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR
export HOME="$work" GIT_CONFIG_GLOBAL="$work/.gitconfig"
git config --global init.defaultBranch main
git config --global user.name "Jane Doe"
git config --global user.email "jane.doe@example.com"

export HUB="$work/hub" STACK_MERGE_WAIT=0
mkdir "$work/bin"
cat > "$work/bin/gh" <<'GH'
#!/usr/bin/env bash
# The gh calls stack-merge.sh makes. $HUB/repo is the repository, $HUB/pr/N holds a pull request's fields,
# $HUB/checks the bottom's checks as "bucket name", and $HUB/merges logs every merge.
set -euo pipefail
g() { git -C "$HUB/repo" "$@"; }
filter=. fields=() args=("$@")
for i in "${!args[@]}"; do case ${args[$i]} in --jq) filter=${args[$((i + 1))]} ;; esac; done
out() { jq -r "$filter"; }
pr() { cat "$HUB/pr/$1/$2"; }
case "$1 $2" in
    "api "*/compare/*) range=${2##*/compare/}; echo "{\"behind_by\": $(g rev-list --count "${range#*...}..${range%%...*}")}" | out ;;
    "api "*/git/commits/*) echo "{\"tree\": {\"sha\": \"$(g rev-parse "${2##*/}^{tree}")\"}}" | out ;;
    "api "*/git/ref/heads/*) echo "{\"object\": {\"sha\": \"$(g rev-parse "refs/heads/${2##*/heads/}")\"}}" | out ;;
    "api "*/git/refs)
        for i in "${!args[@]}"; do case ${args[$i]} in ref=*) ref=${args[$i]#ref=} ;; sha=*) sha=${args[$i]#sha=} ;; esac; done
        g update-ref "$ref" "$sha" "" ;;
    "pr edit")
        for i in "${!args[@]}"; do case ${args[$i]} in --base) echo "${args[$((i + 1))]}" > "$HUB/pr/$3/base" ;; esac; done ;;
    "api "*) echo '{"default_branch": "main"}' | out ;;
    "pr view")
        jq -n --arg s "$(pr "$3" state)" --arg b "$(pr "$3" base)" --arg h "$(g rev-parse "$(pr "$3" head)")" \
            --arg m "$(pr "$3" mergeable)" --argjson d "$(pr "$3" draft)" --arg o "$(g rev-parse "$(pr "$3" base)")" \
            '{state: $s, baseRefName: $b, headRefOid: $h, mergeable: $m, isDraft: $d, isCrossRepository: false,
              reviewDecision: "", mergeCommit: {oid: $o}}' | out ;;
    "pr list")
        for i in "${!args[@]}"; do case ${args[$i]} in --head) want=${args[$((i + 1))]} ;; esac; done
        for p in "$HUB"/pr/*; do
            [ "$(cat "$p/head")" != "$want" ] || [ "$(cat "$p/state")" != OPEN ] || echo "{\"number\": ${p##*/}}"
        done | jq -s . | out ;;
    "pr checks")
        case " $* " in *" --watch "*) [ ! -f "$HUB/on-watch" ] || bash "$HUB/on-watch"; exit 0 ;; esac
        [ -s "$HUB/checks" ] || exit 1
        jq -Rn '[inputs | capture("^(?<bucket>[^ ]+) (?<name>.*)$")]' < "$HUB/checks" | out ;;
    "pr merge")
        case " $* " in *" --merge "*) ;; *) exit 1 ;; esac
        [ "${args[$((${#args[@]} - 1))]}" = "$(g rev-parse "$(pr "$3" head)")" ]
        g checkout -q "$(pr "$3" base)"
        g merge -q --no-ff -m "merge #$3" "$(pr "$3" head)"
        [ ! -f "$HUB/taint" ] || { echo x > "$HUB/repo/taint"; g add taint; g commit -qm taint; }
        echo MERGED > "$HUB/pr/$3/state"
        echo "$3 into $(pr "$3" base)" >> "$HUB/merges" ;;
    *) echo "fake gh: $*" >&2; exit 64 ;;
esac
GH
chmod +x "$work/bin/gh"
export PATH="$work/bin:$PATH"

failures=0
count=0
record() {
    count=$((count + 1))
    if [ "$1" = "$2" ]; then
        echo "  ok    $3"
    else
        echo "  FAIL  $3"
        echo "        expected: $1"
        echo "        got:      $2"
        failures=$((failures + 1))
    fi
}

# A fresh stack: 1 (one) on main, 2 (two) on one, 3 (three) on two; main has moved on.
stack() {
    rm -rf "$HUB"
    mkdir -p "$HUB/pr" "$HUB/repo"
    : > "$HUB/merges"
    cd "$HUB/repo"
    git init -q
    git commit -q --allow-empty -m base
    local n=0 below=main branch
    for branch in one two three; do
        n=$((n + 1))
        git checkout -q -b "$branch"
        echo "$branch" > "$branch"
        git add "$branch"
        git commit -qm "$branch"
        mkdir "$HUB/pr/$n"
        echo OPEN > "$HUB/pr/$n/state"
        echo "$branch" > "$HUB/pr/$n/head"
        echo "$below" > "$HUB/pr/$n/base"
        echo MERGEABLE > "$HUB/pr/$n/mergeable"
        echo false > "$HUB/pr/$n/draft"
        below=$branch
    done
    git checkout -q main
    git commit -q --allow-empty -m "main moves on"
    printf 'pass Lint\npass Backend Tests\n' > "$HUB/checks"
}

advance() { git -C "$HUB/repo" checkout -q "$1" && git -C "$HUB/repo" commit -q --allow-empty -m "push to $1"; }
merges() { paste -sd, - < "$HUB/merges"; }
# run ARGS...: sets $code and $said.
run() { code=0; said=$(bash "$MERGE" "$@" 2>&1) || code=$?; }
plan() { run plan --repo o/r --top 3; printf '%s\n' "$said" > "$work/plan"; }
folded() { plan; run fold --plan "$work/plan"; bottom=$(git -C "$HUB/repo" rev-parse one); }
# The landing branch merged from the bottom, with pull request 4 from it to main.
landed() {
    folded
    run land --repo o/r --pr 1 --head "$bottom" --branch landing/all
    landing=$(git -C "$HUB/repo" rev-parse landing/all)
    mkdir "$HUB/pr/4"
    echo OPEN > "$HUB/pr/4/state"
    echo landing/all > "$HUB/pr/4/head"
    echo main > "$HUB/pr/4/base"
    echo MERGEABLE > "$HUB/pr/4/mergeable"
    echo false > "$HUB/pr/4/draft"
}
finish() { run finish --repo o/r --pr 4 --head "$landing" --checks "Lint,Backend Tests"; }
has() { case $said in *"$1"*) echo yes ;; *) echo "no: $said" ;; esac; }

echo "a clean stack"
stack
plan
record "0 3,2,1" "$code $(awk '$1 == "pr" { print $2 }' "$work/plan" | paste -sd, -)" "plan lists the stack top first"
record "" "$(merges)" "plan merges nothing"
run fold --plan "$work/plan"
bottom=$(git -C "$HUB/repo" rev-parse one)
record "0 3 into two,2 into one" "$code $(merges)" "fold merges top down and leaves the bottom open"
record yes "$(has "FOLDED 1 $bottom")" "fold ends with the bottom's number and new head"
record "$(git -C "$HUB/repo" rev-parse 'three^{tree}')" "$(git -C "$HUB/repo" rev-parse 'one^{tree}')" "the bottom holds the top's files"
stack; landed
record "0 3 into two,2 into one,1 into landing/all" "$code $(merges)" "land merges the bottom into the landing branch"
record yes "$(has "LANDED landing/all $landing")" "land ends with the branch and its head"
record "$(git -C "$HUB/repo" rev-parse main)" "$(git -C "$HUB/repo" rev-parse landing/all^1)" "the landing branch starts at main"
finish
record "0 3 into two,2 into one,1 into landing/all,4 into main" "$code $(merges)" "finish merges the landing pull request"
record 2 "$(git -C "$HUB/repo" rev-list --first-parent --count main~1..main | xargs -I{} expr {} + 1)" "main gets one merge"

echo "a stack that is not ready"
stack; echo true > "$HUB/pr/2/draft"; plan
record "1 yes" "$code $(has "#2 is a draft")" "a draft stops the plan"
stack; echo MERGED > "$HUB/pr/2/state"; plan
record "1 yes" "$code $(has "has no open pull request")" "a gap stops the plan"
stack; advance one; plan
record "1 yes" "$code $(has "#2 lacks 1 commits of one")" "a branch behind the one below stops the plan"
stack; mkdir "$HUB/pr/9"; cp "$HUB"/pr/2/* "$HUB/pr/9/"; plan
record "1 yes" "$code $(has "more than one open pull request")" "two pull requests on one branch stop the plan"

echo "a stack that changes after the plan"
stack; plan; advance three; run fold --plan "$work/plan"
record "1 " "$code $(merges)" "a new commit on the top stops the fold"
stack; plan; advance two; run fold --plan "$work/plan"
record "1 " "$code $(merges)" "a new commit on a lower branch stops the fold"
stack; plan; echo CONFLICTING > "$HUB/pr/3/mergeable"; run fold --plan "$work/plan"
record "1 " "$code $(merges)" "a conflict stops the fold"
stack; plan; touch "$HUB/taint"; run fold --plan "$work/plan"
record "1 3 into two yes" "$code $(merges) $(has "does not hold the top's files")" "files that differ stop the fold after that merge"

echo "a landing that cannot start"
stack; folded; git -C "$HUB/repo" branch landing/all main; run land --repo o/r --pr 1 --head "$bottom" --branch landing/all
record "1 3 into two,2 into one yes" "$code $(merges) $(has "could not create landing/all")" "a landing branch that exists stops the landing"
stack; folded; advance one; run land --repo o/r --pr 1 --head "$bottom" --branch landing/all
record "1 3 into two,2 into one" "$code $(merges)" "a new commit on the bottom stops the landing"
stack; run land --repo o/r --pr 2 --head "$(git -C "$HUB/repo" rev-parse two)" --branch landing/all
record "1 yes" "$code$(merges | sed '/^$/d') $(has "fold the stack first")" "a pull request still in the stack cannot land"

echo "checks that do not all pass"
folds="3 into two,2 into one,1 into landing/all"
stack; landed; printf 'pass Lint\npass Backend Tests\nfail Secret Scan\n' > "$HUB/checks"; finish
record "1 $folds yes" "$code $(merges) $(has "Secret Scan (fail)")" "a failed check nobody named still stops the merge"
stack; landed; printf 'pass Lint\npending Backend Tests\n' > "$HUB/checks"; finish
record "1 $folds" "$code $(merges)" "a check still pending stops the merge"
stack; landed; printf 'pass Lint\nskipping Backend Tests\n' > "$HUB/checks"; finish
record "1 $folds yes" "$code $(merges) $(has "Backend Tests did not run")" "a named check that was skipped stops the merge"
stack; landed; echo 'pass Lint' > "$HUB/checks"; finish
record "1 $folds yes" "$code $(merges) $(has "did not start on #4: Backend Tests")" "a named check that never starts stops the merge"
stack; landed; : > "$HUB/checks"; finish
record "1 $folds" "$code $(merges)" "no checks at all stop the merge"

echo "things that move while the checks run"
stack; landed; echo "git -C '$HUB/repo' checkout -q main && git -C '$HUB/repo' commit -q --allow-empty -m other" > "$HUB/on-watch"; finish
record "1 $folds yes" "$code $(merges) $(has "main moved")" "a moved base stops the merge"
stack; landed; echo "git -C '$HUB/repo' checkout -q landing/all && git -C '$HUB/repo' commit -q --allow-empty -m late" > "$HUB/on-watch"; finish
record "1 $folds" "$code $(merges)" "a late commit stops the merge"

echo "usage"
run; record 2 "$code" "no command exits 2"
run fold --plan "$work/none"; record 2 "$code" "a missing plan file exits 2"
run finish --repo o/r --pr 1 --head x; record 2 "$code" "finish without checks exits 2"

echo
if [ "$failures" -gt 0 ]; then
    echo "$failures of $count checks failed."
    exit 1
fi
echo "All $count checks passed."
