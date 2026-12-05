# Thread status and waits

The owner reads a factory thread from its checklist card and the thread list. A thread
that goes quiet must still say, at a glance, whether it is working, what it waits on,
and when it will look again. And a thread that waits must never wait on something that
already happened. These rules apply to every factory skill that runs in a project
thread or a cloud session: `drive-project`, `execute-issue`, `implement-feature`,
`tend-pr`, `run-rollout`, `prep-queue`, `verify-acceptance`.

Why they exist (2026-12-05): platform#1545 went green at 17:42 UTC and its driver thread
heard nothing until the owner asked at 17:51. GitHub events are not guaranteed: a green
CI result, a commit status, a Remote Control session ending, or any lost delivery can
arrive with no wake at all. The owner had to poke threads by hand several times.

## 1. The status line

The first line of the progress checklist (`update_progress_checklist`) is the status
line. Write it as:

```
<what this thread is doing> · <state>
```

with `<state>` exactly one of:

| State | Use when | Example |
|---|---|---|
| `working: <step>` | This turn is running, or a background task you started (a subagent, a backgrounded command, a Remote Control session) will wake you when it ends | `TAI-221 · working: gating #1545 in the cloud` |
| `waiting on CI: <owner>/<repo>#<n>, backstop <HH:MM> UTC` | You shipped a PR and are subscribed to it | `TAI-221 · waiting on CI: tsglobal-ca/platform#1545, backstop 17:45 UTC` |
| `waiting on review: <owner>/<repo>#<n>, backstop <HH:MM> UTC` | CI is green and the reviewer has not posted on this head | |
| `waiting on Mac: <what>, backstop <HH:MM> UTC` | A Remote Control session on the owner's Mac is doing a step | |
| `waiting on <owner>: <the ask>` | A question, sign-off, validation or rollout approval is with the owner (a card or a message in this thread says what) | `TAI-222 · waiting on Peter: sign-off on the MCP contract change` |
| `idle: <why>` | A driver has nothing it may do (`queue empty`, `all parked`) | |
| `done` | The work is finished; resolve the thread unless the owner owes a review | |

Rules:

- **Update it on every state change, before the turn ends.** A turn never ends with
  `working` unless something you started is still running and will wake you.
- **Every `waiting on` that is not the owner names a backstop** (section 2), so anyone
  reading the card can tell a wait from a stall.
- **Post a one-line thread message only when the state becomes `waiting on <owner>`,
  `done`, or when a wait turns into a problem** (red past the cap, a refusal, a crashed
  run). Every other change goes on the checklist only; the owner skims, and a message per
  CI run is noise.
- Keep the step lines below it true as well (✓ ✱ ○).

## 2. Waiting: subscribe, backstop, recheck

When a step has to wait on something outside the thread:

1. **Subscribe where an event exists.** A shipped PR: `subscribe_pr_activity`. If the
   result says another agent already watches the PR, you will get no events: rely on
   the backstop alone, and say so in the run log or the checklist.
2. **Set one backstop reminder** with `send_later` (or the session's scheduler):
   - CI or review: the minutes `pr-cycle.sh status` prints as `recheck-in:` (from
     `ci.expected_minutes` in `FACTORY.md`; `ship` prints the first one).
   - The Mac: 20 minutes.
   - Anything else external: 30 minutes.
   Its message names what to recheck, e.g. `Backstop: run pr-cycle.sh status 1545 and
   carry on`. This is not a poll: it fires once, and the event usually comes first.
3. **Write the status line** with the backstop time, then end the turn.

Backstops back off: after a backstop finds the thing still going, set the next one for
the new `recheck-in:` (CI) or twice the last interval (anything else, at most 2 hours).
After three backstops in a row find no change on a non-CI wait, stop setting them: put
`waiting on <owner>: <what is stuck>` with the facts, and post that one line.

Waiting on the owner needs no backstop: their answer wakes the thread. The stall watcher
(`factory:watch-threads`) catches an answer that never woke it.

## 3. On every wake, recheck first

Whatever woke you (a GitHub event, a backstop, a message from the owner, a nudge from
the stall watcher, a chained run), **read the real state of everything the status line
says you wait on before doing anything else**, and act on that, never on what you
remember:

- A PR: `pr-cycle.sh status <n>` (exit 0 green, 1/6 red, 7 not settled, 8 already
  merged or closed). From a session without a checkout:
  `${CLAUDE_PLUGIN_ROOT}/scripts/pr-state.sh <owner>/<repo> <n>`.
- Review: `pr-review-comments.sh <n>` once CI is green.
- The Mac: the Remote Control session's last report in the thread, or
  `remote_control_status`.
- The owner: their replies in this thread and on cards since your last message.

Then update the status line. A stale backstop that fires after the work moved on finds
nothing to do: say nothing, delete nothing, and end the turn.

## 4. When the stall watcher nudges you

`factory:watch-threads` runs on a schedule in the project's coordinator. When your
thread has been quiet past its backstop, or says it waits on something that already
finished, the watcher sends the thread a message with what it found. Treat it like a
backstop firing: recheck (section 3), act, and update the status line. If you are in
fact blocked, say on what, as `waiting on <owner>: ...`, so the next check leaves you
alone.
