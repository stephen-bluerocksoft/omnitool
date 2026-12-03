---
name: omni-timetrack
description: Generate a timetrack entry summarizing work for upper management, for one day or any date range, across every repository, branch, pull request, review and issue the person touched, and on request enter those hours into timetracker.brsoft.io under the right billing codes after the person approves the exact entries. Use when reporting daily, weekly or monthly work to management, or when asked to enter, log or submit hours.
---

## Outline

The work is in more places than any one source shows. GitHub's commit search covers only each repository's default branch, so on its own it misses:

- repositories that merge into another branch, such as `dev`
- open pull request branches
- work that was never pushed
- issues filed and comments
- the real dates behind squash merges, which it dates by the day someone merged them

`scripts/collect.py` joins every source into one events file. This skill runs it, adds Slack where it is connected, and writes the summary.

### Phase 1: Determine the range and timezone

1. **Parse the date or range** from the user's message. Default to **today**. Resolve phrases into first and last days, inclusive:

   - "today", "yesterday" -- that one day
   - "this week" -- Monday of the current week through today
   - "October", "last month" -- the first through the last day of that month
   - "2026-02-10 to 2026-02-14" -- that range

2. **Settle the timezone** the days are counted in. Machines often run on UTC while the person works elsewhere, and a wrong timezone moves late-evening work to the next day.

   - Use a timezone the user named.
   - Otherwise read the system timezone (`timedatectl show -p Timezone --value`, or `readlink /etc/localtime` on macOS).
   - If it is UTC, or unknown, compare it with the offsets on the person's recent commits (`git log -20 --format=%ai` in any of their clones). If they disagree, ask the user which timezone to use, as an IANA name such as `America/Los_Angeles`.

### Phase 2: Collect

3. **Run the collector** from this skill's directory. It takes a few minutes for a month, because GitHub's search API allows 30 requests a minute. Run it in the background when the range is longer than a week.

   ```sh
   python3 -I <skill-dir>/scripts/collect.py --since <first-day> --until <last-day> \
     --tz <timezone> --out <scratch-dir>/timetrack --root ~/Work --root ~
   ```

   - `--root` names folders to search for clones, four levels deep by default (`--depth`). Pass the folders where the person keeps repositories; the default is the home folder.
   - `--email` adds a commit email the person uses that is not their global `git config user.email`.
   - `--no-transcripts` skips Claude Code session transcripts if the user asks.

   It needs `gh` (signed in) and `git`, and Python 3.11 or newer.

4. **Read `coverage.txt` first.**
   - Every source is listed as `ok`, `partial`, `FAILED` or `skipped`, with the reason. A `FAILED` or `partial` source is a gap to report to the user, never one to fill by guessing.
   - Check that the timezone offsets seen on local commits match the chosen timezone. If they don't, return to step 2.

5. **Read `events.tsv`.** It has one row per event, with these columns: `date`, `time`, `kind`, `repo`, `ref`, `title`, `detail`. For ranges longer than a week, read it one week at a time by matching the date at the start of each row (for example `grep -E '^2026-10-0[1-7]' events.tsv` for October 1-7). The kinds:

   | Kind | What it is | Dated by |
   | ---- | ---------- | -------- |
   | `commit` | A commit by the person that is on a remote, from any branch | When it was written (author date) |
   | `commit-unpushed` | A commit that exists only in a local clone | When it was written |
   | `merge-commit` | A merge commit by the person with no matching pull request record | When it was made |
   | `pr-opened` | A pull request the person opened; `detail` gives its base branch and state | When it was opened |
   | `pr-merged` | A pull request that landed; `detail` names its author and who merged it | When it merged |
   | `review` | A review the person submitted on someone else's pull request; `detail` gives the author and the verdict | When it was submitted |
   | `pr-comment`, `issue-comment` | A comment by the person; `detail` names the thread's author | When it was posted |
   | `issue-filed` | An issue the person opened | When it was opened |
   | `session` | A day's Claude Code sessions in one repository: session count, branches, typed prompts, time span, and `active=NNm` -- the gaps between its transcript rows, each capped at 15 minutes; the same working time is written as intervals to `activity.tsv`. Sessions a program started through the Agent SDK are left out as automated runs | The first message that day |

   The collector has already removed duplicate copies left by rebases, and leaves out commits by bots and by other people. A squash merge appears as a `pr-merged` event on its merge day, while its own commits carry the days the work was done.

6. **Search Slack** when a Slack search tool is available. Search for the person's own messages in the range (`from:<their user id>` with `after:`/`before:` or `during:`). Use them only for coordination and decisions that leave no GitHub record: a blocking issue raised with the team, a plan shared, a question settled. Summarize; never quote direct messages. If no Slack tool is connected, say so in the coverage note.

### Phase 3: Attribute

7. **Match the wording to the person's role** before writing about any pull request:

   | Evidence | How to phrase (plain text) |
   | -------- | -------------------------- |
   | The person is the PR author, or their commits are the substantive change | Delivery language is OK: what shipped, outcomes, "in PR #N" if helpful. |
   | A `review` or `pr-comment` event, and the person is not the author | **Must** lead with the review role: "Code review on PR #N:" or "Reviewed PR #N (repo name):", then summarize what the PR changes without implying the person wrote it. Never "Merged PR #N to..." for review-only work. |
   | `pr-merged` where `merged_by` is the person and `author` is not | Say **merged** or **integrated**, and name the contributor when known. Do not describe the feature as the person's work unless their commits are in that PR. |
   | `pr-merged` where `author` is the person and `merged_by` is someone else | The work is the person's; on the merge day it **landed** ("PR #N landed"). Describe the work itself on the days its commits were written. |

   **Anti-pattern to avoid**: phrases like "Merged PR 45 to strengthen CI..." when the person's role was reviewer. That reads as if they shipped the change.

8. **Weigh the softer evidence.**
   - **`session` rows:** a session shows work happened in a repository on a branch, never that something shipped. Use one to describe a day's focus only where commits, pull requests or reviews don't already cover it. Phrase it as work in progress ("Worked on the sign-up epic"), taking the topic from the branch name.
   - **`commit-unpushed` rows:** describe them normally, and mark them "(local, not yet pushed)".
   - **`issue-filed` rows:** summarize by count and theme per repository ("Filed 12 core-agent issues covering email trigger and ingest gaps"), not one line per issue.
   - **Comments:** fold comments into the review or discussion they belong to.

9. **Group into themes** per repository and day: new features, bug fixes, infrastructure and DevOps, documentation, refactoring and cleanup, testing, code review, issues and planning, coordination.

### Phase 4: Write the entry (plain-text output only)

The user pastes the timetrack into a system that **does not support markdown**. The **deliverable** must be plain text: no `#` headings, no `**bold**`, no backticks, no markdown lists other than lines starting with `-` and a space.

10. **Get the day of the week** for each date with a shell command; do NOT calculate it mentally. GNU `date` (Linux) takes `-d`; BSD `date` (macOS) does not, so fall back to its `-j -f` form:

    ```sh
    date -d "YYYY-MM-DD" "+%A" 2>/dev/null || date -j -f "%Y-%m-%d" "YYYY-MM-DD" "+%A"
    ```

11. **Write the timetrack entry** using this structure:

    - First line: `YYYY-MM-DD (Day of Week)`, using the day name from step 10.
    - Blank line, then a repository name as a single line.
    - Blank line, then each **theme** as a short title line.
    - Under each theme, one or more lines starting with `-` and a space, 1-2 sentences each.
    - Repeat for other repositories, then for each day in the range.
    - **Every day in the range gets an entry.** A day with no events is the date line followed by `- No recorded activity.` (`coverage.txt` lists those days).

    Example shape (illustrative; the real output must match this plain-text style):

    ```text
    2026-04-06 (Monday)

    my-org/current-repo

    Customer reporting improvements
    - Shipped clearer export flow so ops can close month without manual spreadsheets.

    Code review
    - Reviewed PR #42 from a contributor (faster nightly imports) and requested changes.

    other-org/other-repo

    Issues and planning
    - Filed 5 issues covering gaps found in the onboarding flow.

    2026-04-07 (Tuesday)

    - No recorded activity.
    ```

    Guidelines:

    - **Audience is upper management** -- focus on outcomes and business value, not implementation details
    - Group related commits into a single bullet rather than listing each commit
    - Use plain language; avoid jargon (no "enum", "migration", "dependency injection")
    - Lead with the *what* and *why*, not the *how*
    - Mention PR numbers where relevant, with the attribution from step 7
    - Do NOT fabricate work -- describe only what the events and Slack messages show

12. **Present the timetrack** inside a single markdown code fence (` ```text `) so the user can copy the literal text with dashes intact. Markdown renderers turn bare `-` lines into bullets, which strips the dash on copy-paste; a code block keeps the characters exactly and provides a one-click copy button.

13. **After the code fence, give a short coverage note** to the user, outside the copied text:
    - the timezone used
    - each source that failed, was partial or was skipped, including Slack
    - unpushed work and uncommitted changes the collector found
    - what no source covers: repositories with no local clone, pull request or issue in the range; email; meetings

### Phase 5: Enter hours (only when asked)

Run this phase only when the user asks to enter, log or submit hours. Entering hours is an outward action: nothing is sent until the user approves the exact entries in step 19.

14. **Allocate the hours.** `~/.config/omni-timetrack/billing.toml` maps each repository to a billing rate, lists the side projects that are never billed (`exclude.repos`, plus `exclude.prefixes` for names such as scratchpad folders that change every run), and sets the day length, the rounding increment, the `measured_days` whose total is measured rather than fixed, the `minimum_days` measured but never below the day length, and the company `holidays` with the `holiday_rate` that tops a holiday up to the day length. It names clients and billing codes, so it lives outside the repository; when it is missing, copy `<skill-dir>/billing.example.toml` there and fill in the person's rates with them, using the rate list from step 15.

    ```sh
    python3 -I <skill-dir>/scripts/allocate.py --since <first-day> --until <last-day> \
      --events <scratch-dir>/timetrack/events.tsv --activity <scratch-dir>/timetrack/activity.tsv \
      --mapping ~/.config/omni-timetrack/billing.toml --out <scratch-dir>/timetrack/entries.json
    ```

    Each day with billable activity gets `day_hours`; on a day of the week in `minimum_days`, the larger of `day_hours` and its measured working time; or on a day in `measured_days` its measured working time -- the billable repositories' Claude Code working intervals from `activity.tsv` merged into one timeline, so parallel sessions count once; events outside sessions add nothing to it; a date in `holidays` is measured the same way, and an entry on `holiday_rate` tops it up to `day_hours`, so a holiday with no work gets `day_hours` of holiday time -- split across its rates in proportion to each repository's share of the session timeline -- time when several repositories had sessions working at once is divided equally among them, so parallel work is never counted twice -- and rounded so the day's entries sum to that total. Repositories on the same rate share one entry, because the site accepts one entry per rate per day.

    - Exit 3 prints `unmapped: <repo>` for each repository with no rate. Ask the user for each one with a structured question: the rates from step 15 as options, plus "Never bill (side project)". When a past entry's notes name that repository, recommend its rate. Write the answer into `~/.config/omni-timetrack/billing.toml` (`[rates]`, or `[exclude]`) and run the allocator again.
    - Exit 2 means the mapping or events file is invalid: report the message and stop.

15. **Read the site's state in the browser.** Use Claude in Chrome on a tab at the `site` from the mapping. If it shows the login page, ask the user to sign in and stop; never type credentials. The deployed API sits under `/api/`, takes the page's own token, and ignores date filters on `/api/time-entries/`, so filter by date in the page. Run this with `javascript_tool`, setting `months` to the `[year, month]` pairs in the range. It returns no token.

    ```js
    const h = {Authorization: 'Bearer ' + localStorage.getItem('access_token')};
    const get = async p => { const r = await fetch(p, {headers: h}); if (!r.ok) throw new Error(p + ' ' + r.status); return r.json(); };
    const months = [[2026, 11]];
    const rates = await get('/api/billing-rates/my_rates/');
    const sheets = await Promise.all(months.map(([y, m]) => get(`/api/monthly-timesheets/for_month/?year=${y}&month=${m}`)));
    let url = '/api/time-entries/', entries = [];
    while (url) { const b = await get(url); entries.push(...b.results); url = b.next; }
    JSON.stringify({
      rates: rates.map(r => [r.id, `${r.project_code} - ${r.name}`]),
      months: sheets.map(s => [s.year, s.month, s.status, s.can_edit]),
      entries: entries.map(e => [e.date, e.billing_rate, e.hours]),
    })
    ```

16. **Drop what cannot be entered.**
    - A rate id in `entries.json` that is not in `rates` is not one the person may bill: stop and report it.
    - A day in a month whose timesheet has `can_edit` false (submitted or approved) is left out.
    - A day that already has any entry is left out, so a rerun never doubles a day. Change an existing entry only when the user asks to correct entered days, through step 22.

    Report each day left out and why.

17. **Write each entry's notes** -- `Holiday` for an entry on `holiday_rate`, which has no repositories -- and otherwise the Phase 4 plain text for that entry's repositories only: the repository line, then theme lines and bullet lines starting with a dash, with no date line, since the entry carries the date. Every line traces to an event, as in Phase 4.

18. **Build the payload.** For each remaining entry the request body is exactly `{"billing_rate": <id>, "date": "YYYY-MM-DD", "hours": "<hours>", "notes": "<notes>"}`. Leave `user` out: the site assigns the person's own entries to them.

19. **Preview and ask.** In the visible text of the message that asks, print:
    - a table of every entry (date, day of week, rate label, hours, repositories) with each day's total
    - the days left out in step 16
    - the complete JSON array of request bodies in a ` ```json ` fence

    Then ask with a structured question: **Submit these N entries** (recommended), **Edit**, or **Cancel**, with the same table and JSON in full in the Submit option's `preview`, so the question card shows the payload on its own. Only that Submit option is a go-ahead, and only for the payload shown. A free-text reply, or a change to any hours, rate or note, means printing the full preview again and asking again.

20. **Submit** with `javascript_tool` in the same tab, pasting the approved array as `bodies` unchanged. It posts in order and stops at the first refusal.

    ```js
    const h = {Authorization: 'Bearer ' + localStorage.getItem('access_token'), 'Content-Type': 'application/json'};
    const bodies = [/* the approved array, unchanged */];
    const done = [];
    for (const body of bodies) {
      const r = await fetch('/api/time-entries/', {method: 'POST', headers: h, body: JSON.stringify(body)});
      const reply = await r.json().catch(() => ({}));
      if (!r.ok) { done.push({failed: body.date + ' ' + body.billing_rate, status: r.status, reply}); break; }
      done.push({id: reply.id, date: reply.date, billing_rate: reply.billing_rate, hours: reply.hours});
    }
    JSON.stringify(done)
    ```

21. **Read back and report.** Run step 15 again, and check that each submitted entry is now on the site with the approved date, rate and hours. Report the entry ids, any refusal with the site's reply, and the entries not sent after a refusal. Never retry a refused entry without asking.

22. **Correct entered days (only when asked).** When the user asks to re-apply the allocation to days already entered -- after a rule or mapping change -- compare each such day's proposed entries with its existing ones, matching by rate:
    - same rate, different hours: an update of `hours` only, keeping the existing notes
    - existing rate with no proposed entry: a deletion
    - proposed rate with no existing entry: a new entry, with notes written as in step 17

    Leave out days in months whose timesheet has `can_edit` false, and entries linked to an invoice. Print every change in full -- entry id, date, rate, old and new hours, and the exact body of each request -- with each day's old and new totals, then ask: **Apply these N changes** (recommended), **Edit**, or **Cancel**, with the same changes in full in the Apply option's `preview`. On approval, run the changes with `javascript_tool` in the timetracker tab, in order, stopping at the first refusal: `PUT /api/time-entries/<id>/` with the entry's full body (`billing_rate`, `date` and `notes` as they are on the site, the new `hours`), `DELETE /api/time-entries/<id>/`, and `POST` as in step 20. The deployed API refuses a partial `PATCH` that omits `billing_rate` as a rate the person may not bill, so always send the full body. Then read back as in step 21. A deletion cannot be undone from here.

## Important Rules

- **Never fabricate work** -- every line traces to an event or a Slack message.
- **Keep it concise** -- each theme should be 1-3 sentences, not paragraphs.
- **Management-friendly language** -- translate technical changes into business outcomes.
- **Respect date boundaries** -- the collector buckets by the chosen timezone; never move an event to another day.
- **Correct attribution** -- review, authorship and merging are worded per step 7.
- **Transcripts stay private** -- the collector reads only repository, branch and timing from them, never prompt text, because sessions can contain client data.
- **Hours are sent only on approval** -- the exact entries are shown and the user picks Submit before anything is posted; existing entries change only through step 22 on approval of the exact changes, and credentials are never typed.
