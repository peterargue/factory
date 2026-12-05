# The project map

A project the factory drives has one **project map**: a Linear document attached to the
Linear project, titled `Project map`. It is the project's ledger. `factory:shape-project`
writes it with the owner; `factory:drive-project` reads it at the start of every run and
writes back what changed at the end. Nothing else is the source of truth for a project's
scope, order or done definition.

Agents read the headings, so **the headings are the contract**: keep every one, in this
order, and write `none` under a heading that has nothing yet.

```markdown
> [!NOTE]
> Agreed with <owner> on <date>.            ← or: Draft written <date> for the kickoff with <owner>.
> This document is the project's ledger. Changes to scope or the done definition need
> <owner>, at a re-shaping session.

## Goal
One or two sentences: what the project is for, in the owner's words.

## Done when
Bullets a close-out check can test. Each names issues, a state or a merged change.

## How the work is sized
Open issues, estimated PRs, the open-PR cap for this project.

## Risk
How a PR is rated high or low here: per issue (feature projects) or per PR (bucket
projects). High = the owner validates before merge.

## Parts, in order
| # | Part | Issues | Kind | Likely high | Status | Notes |
| -- | -- | -- | -- | -- | -- | -- |

## Rollout classes approved
Kinds of production step the owner pre-approved at shaping (for example "terraform
apply of a reviewed plan that only adds grants"), or `none`. Anything else is asked live.

## Decisions
Numbered, dated, one line each.

## Proposed
Parts or scope changes found mid-project, waiting for the next re-shaping session, each
with who or what found it and why. `none` when empty.

## Change log
* <date>: what changed in this map and why. Newest last.

## Run log
* <UTC time> <run id>: started | <action taken> | <outcome> | ended
* <UTC time> <run id>: parked <issue> on <owner or person> | <the question, one line>
* <UTC time> <run id>: unparked <issue> | <the answer, one line>
* <UTC time> <run id>: default <issue> | <question> -> <choice> (<PR>)
* <UTC time> <run id>: veto <issue> | <default vetoed> -> <follow-up PR>
* <UTC time> prep: queued <issue> | <n> questions answered
```

An idle run's action is `idle: queue empty`, `idle: all parked` or `idle: <what it waits
on>`. The `parked`, `unparked`, `default`, `veto` and `queued` lines, and idle runs, are what the scorecard reads to count
the time work waited on the owner; write each one as it happens, one per line.

## Columns

- **Kind**, one per part (an issue's own kind is its `factory:` label, below):
  `build` (ready to code), `spec` (needs a spec, written with the owner at shaping),
  `decision` (blocked on an owner decision), `people` (a task for a person outside the
  factory), `waiting` (time-gated: give the date), `rollout` (production steps).
- **Likely high**: where high-risk PRs will come from, or `no`.
- **Status**: `not started`, `in progress`, `waiting on <who or what>`, `done`,
  `dropped (<date>, why)`.

## Issue labels

Each open issue in a driven project carries exactly one kind label, in the team's
`factory` label group: `factory:ready`, `factory:needs-spec`, `factory:needs-decision`,
`factory:human-task`, `factory:waiting`, `factory:rollout`, `factory:prepped`,
`factory:queued`. Work found mid-project and not yet agreed carries `factory:proposed`
instead.

- `factory:ready`: agreed at shaping, buildable in principle, not yet prepped.
- `factory:prepped`: the driver pre-read it and drafted its brief and questions; waits
  for a prep session (`factory:prep-queue`).
- `factory:queued`: passed the ready bar (below). **The driver builds only queued
  issues.**
- `factory:needs-decision`: parked mid-build on a question only the owner can answer;
  its question is in the digest and on the issue. A parent issue whose work is high
risk also carries `factory:validate` and a `## Human validation` section beside
`## Acceptance criteria` that says what the owner will check.

The Linear **project** carries the project label `factory:driven` while the driver works
it. Removing the label stops the driver; the map stays.

## Ready brief

The ready bar: an issue is `factory:queued` only when every line of its brief is settled.
`factory:prep-queue` writes the brief as a section of the issue description; a pre-read
writes it as `## Ready brief (draft)` with the open questions in place, and a prep
session finalises it as `## Ready brief`.

```markdown
## Ready brief
Settled with <owner> on <date> (or: nothing to ask; queued by pre-read on <date>).

- **Criteria**: each acceptance criterion holds against the code as of <commit>;
  rewritten ones are marked (rewritten <date>) and the old wording is in a comment.
- **Behaviour**: numbered answers to every question the criteria left open, each one line,
  with the option chosen.
- **Tier**: low | high, and why. High: the owner's sign-off, quoted, covering <scope>.
- **Rollout**: none | the steps, and the approved class covering each, or "asked live".
- **Validation**: skip | human, and what the owner will check.
- **Needs first**: issues that must land before this one, or none.
- **People**: who outside the factory is needed and for what, or none.
```

A question in a draft brief is posed in full (situation, what the code does today,
options with effects and reversibility, recommendation, what it affects), so the owner
can answer from the brief alone.

## Defaults taken

A question that comes up mid-build and that the brief does not answer is settled by the
driver, without asking, when every option can be undone by a follow-up PR: how code
handles a case the criteria do not mention, naming and structure, error and log wording,
which of two equivalent implementations, test data, splitting into more PRs, filing a
follow-up issue. The driver takes its recommendation and records it in the PR body:

```markdown
## Defaults taken
1. <question>: chose <option> over <other options>, because <why>. Veto: reply "veto 1".
```

and as a comment on the issue, and lists it in the digest. A question is **never**
settled by default, and parks the issue instead, when an answer would: change an
acceptance criterion or a recorded decision; make a contract the owner signed off (API,
MCP, UI) behave differently from what was approved; add a migration that drops or
rewrites data; write production data, money, pricing or the ledger; send anything to
someone outside the factory; or need a production step outside the approved rollout
classes. When unsure, park.

A veto from the owner (in the thread, on the issue or on the PR) is applied before any
other new work: change the PR if it has not merged, or open a follow-up PR if it has.

## Risk tiers

- **High**: changes what staff, customers, suppliers, agents or a regulator see or
  receive (UI, API or MCP contract, emails, board filings); money, pricing or the
  ledger; auth, access, credentials or production access. The owner validates before
  merge.
- **Low**: everything else, such as dead-code deletion, test fixes, refactors with no
  behaviour change, tooling, docs. Merges after the gate, review and verification.

A tier is set when the work is planned and **re-scored on the diff**, which can only
raise it: any path in `FACTORY.md` `projects.risk_paths` makes a PR high, and so does a
reviewer's judgment that quotes the diff. When unsure, high. Every driver PR records
its tier in the body:

```
<!-- factory-risk v1 tier=low|high reason="<one line, quoting the diff when high>" -->
```

## Where it runs

A project is shaped and driven from the claude.ai project (or local checkout) that holds
its repository and resources, so builders can read everything the issues point at. The
map lives in Linear, so any of those places can read it.
