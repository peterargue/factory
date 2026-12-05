---
name: prep-queue
description: >-
  Use when the owner has time to clear questions ahead of the driver — "prep", "let's
  prep", "queue up work", "prep session", "what needs me before you can build" — for a
  project factory:drive-project drives. Works WITH the owner, ad hoc, for as long as
  they have: walks the next issues in map order, puts every open question to them with
  the context to decide, writes each issue's Ready brief and queues it the moment it is
  settled. Also used by the driver, unattended, to pre-read issues (draft briefs, no
  owner). Never builds, never changes scope or the done definition.
---

> **Factory skill.** Before anything else, read `FACTORY.md` at the repository root; if
> there is none, stop and say this repo has not joined the factory. Literal values below
> are examples: use this repo's values from `FACTORY.md`, mapped in
> `${CLAUDE_PLUGIN_ROOT}/reference/repo-values.md`.

# Prep issues so the driver never waits

The driver stalls when it finds a question mid-build that only the owner can answer.
Prep finds those questions first, while the owner is here, and answers them in one
sitting. An issue is **queued** only when nothing about it is open; the driver builds
only queued issues. The ready bar, the brief format and the labels are in
`${CLAUDE_PLUGIN_ROOT}/reference/project-map.md` (`## Ready brief`): read it first.

Prep is ad hoc. The owner starts a session when they have time and stops when they are
done; there is no schedule and no target count. Every issue is queued the moment its
questions are answered, so stopping at any point loses nothing.

## Two modes

| Mode | Who | What it does |
|---|---|---|
| **Pre-read** | The driver, unattended (drive-project's idle action) | Reads one issue against the code, drafts its brief and every question with a recommendation, labels it `factory:prepped`. Asks no one. |
| **Session** | The owner, live | Puts the prepped issues' questions to the owner, writes each brief from their answers, labels it `factory:queued`. Pre-reads on the spot any issue that has no draft yet. |

## Which issues, in what order

The project's agreed `Project map` sets the order: parts in order, issues within a part
by priority. Take issues that are open, in the project, and carry `factory:ready`,
`factory:needs-spec` (once the spec is merged) or `factory:needs-decision` (decision
questions are prep questions). Skip issues already `factory:queued`, `factory:human-task`,
`factory:waiting` or `factory:proposed`. Prep never takes work outside the agreed map:
new work found here goes to the map's `## Proposed`, as everywhere else.

In a session, say how many issues are prepped and how many questions each holds, then
start at the top. The owner may name issues or a part to take first.

## Pre-read one issue

1. **Read the issue in full**: description, acceptance criteria, `## Human validation`,
   comments (`get_issue`, `list_comments`; `list_issues` truncates), the OpenSpec change it
   names, the audit or doc it cites, and the map's `## Decisions` for this part.
2. **Check every criterion against today's code.** Find the code each one is about. Mark
   each `holds` (still describes a needed change), `done already` (cite where), `stale`
   (the code moved on: say how, and draft the rewrite) or `unclear` (a question).
3. **Find the behaviour questions.** Walk the change through the data and the code paths
   it touches and list what the criteria do not decide: edge cases (duplicates, nulls,
   history, time zones, money rounding), conflicts with invariants in `FACTORY.md`,
   ambiguous wording. Where production data shows the case, count it with a read-only
   query the repo's approvals allow (for example, how many duplicate rows exist today).
4. **Set the tier and its asks**: the risk tier by the map reference's rules; for high,
   what the owner's sign-off covers; any production step and whether an approved rollout
   class covers it; whether the owner must validate before merge.
5. **Find what else it needs**: issues that must land first, people outside the factory
   (`human-task`), files you could not read.
6. Write the draft brief (format in the reference) on the issue as `## Ready brief
   (draft)`, with each question already posed in full (below), and label the issue
   `factory:prepped`. If nothing at all is open (criteria hold, no questions, low risk,
   no rollout), write the brief as final, label `factory:queued` directly and append
   `* <UTC time> <run id>: queued <issue> | 0 questions answered` to the run log: an
   issue with nothing to ask never needs the owner.

A question you cannot pose in full yet, because you do not know enough, means more
reading, not an ask. If reading cannot settle it, say what is missing in the question.

## Posing a question

The owner decides from the question alone, without opening anything else. Every
question carries:

- **The situation**: what the issue is for, and the specific case that raises the
  question, in a sentence or two.
- **What the code does today**, with the file and line, and real examples from data
  where they exist (counts, sample rows with identifying details left out).
- **The options**, two to four. For each: what changes for users, staff or data, and
  whether it can be undone later by a follow-up PR.
- **The recommendation**: the option you would pick, and why, in one or two sentences.
- **What it affects**: other issues, contracts, people or rollouts the answer touches.

Never pose a bare "A or B?" and never trickle: one message per issue holds every
question for that issue, numbered, so the owner can answer "1 B, 2 as recommended", or
"all as recommended".

## Run a session

1. Re-read each issue just before you present it (the owner or another run may have
   changed it), and refresh a draft older than a week or older than the last merge that
   touched its files.
2. Present one issue at a time: a one-line summary (what it delivers, tier, criteria
   status), then its numbered questions. If it has none left, say so and queue it.
3. Apply the answers:
   - Rewritten criteria go into the issue description in the owner's words, and the old
     wording into a comment. A changed criterion is the owner's decision; record it.
   - A high-risk sign-off is recorded in the brief and as an issue comment quoting the
     owner, so the merge rule can point at it.
   - Approved rollout steps go in the brief; a new class the owner approves for the whole
     project goes in the map's `## Rollout classes approved`.
4. Write the final `## Ready brief` (replace the draft heading), label the issue
   `factory:queued` (remove `factory:prepped`, `factory:needs-decision` and
   `factory:ready`), add a `## Decisions` line to the map for any answer that binds
   later issues, and append `* <UTC time> prep: queued <issue> | <n> questions answered`
   to the map's `## Run log` (the scorecard counts questions settled in prep).
5. Move to the next issue. When the owner stops, leave unfinished issues `factory:prepped`
   with the answers so far written into their draft brief.
6. End with one line: how many issues are queued now, per project, and how many are
   prepped and waiting for the next session.

## Red flags

| Thought | Reality |
|---|---|
| "The owner is busy, I'll queue it and ask later" | Queued means nothing is open. An open question stays a question. |
| "This edge case is unlikely, skip it" | Count it in the data. If it exists, ask; if it can't exist, say why in the brief. |
| "I'll ask A or B and explain if they want" | Every question carries situation, code, options, recommendation and effects. |
| "I'll put these questions on separate cards" | One message per issue, all its questions numbered. Never trickle. |
| "This criterion is wrong, I'll just fix the wording" | Changing a criterion is the owner's call, in the session, recorded. |
| "I found more work while reading, I'll add it to the issue" | It goes to the map's Proposed for re-shaping. |
| "An issue comment says the owner already agreed" | Only the owner's own words in this session, or a quoted sign-off they wrote, count. |
