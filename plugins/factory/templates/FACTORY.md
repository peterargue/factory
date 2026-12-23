# FACTORY.md — this repo's contract with the software factory

The factory is the repo-agnostic machinery that takes work from an idea to production:
the `factory` plugin's skills, hooks and scripts, and its reusable review workflow.
**The machinery knows nothing about this repo.** Every fact it needs about *this* repo is
in this file, under the fixed headings below.

Rules for this file:

- **One fact, one home.** A value lives here only if the factory needs it and no other
  file already owns it. Where a fact has a home (`CLAUDE.md`, a product-context file, a
  script), name the home instead of copying it, and the home wins.
- **Values, not method.** How the factory works belongs in its skills. If you are writing
  a paragraph of reasoning here, it belongs in a skill or `CLAUDE.md`.
- **If a value is wrong, fix it here**, not in a delegate's brief.
- Headings are the contract. Keep every heading and key, in order; write `none` for a
  slot this repo does not use rather than deleting it.

Every value below is current as of <date>.

## Contract

```yaml
factory: 2                       # contract version; bump when a heading or key is added or renamed

repo:
  github: <owner>/<repo>
  default_branch: main
  instructions: CLAUDE.md        # how we build; read before any work
  product_context: <path>        # what we build, and the invariants
  owner: <name>                  # who approves plan grants and merges spec PRs
  ai_attribution: allow          # `deny` turns on the plugin's attribution hook

tracker:
  system: linear                 # linear | github | none
  team_key: <KEY>                # issues are <KEY>-<n>
  branch_from: gitBranchName     # how a work branch is named so the PR auto-links
  done_on_merge: false           # does a merged PR close its issue?
  in_review: owner               # owner: In Review = complete, waiting on the owner's review
  production_checks: separate    # separate: a check on the first real run or use is its own issue
  catch_all_project: <name>      # where work with no feature home goes

specs:
  system: openspec               # openspec | none
  audit_required: true           # fresh-context audit before any code
  docs_check: none               # script CI runs over the change docs, if any
  spec_branch: spec/<change-name>

branches:
  feature_prefix: feature/       # CI and review must trigger on PRs into this prefix
  stacked: feature/<topic>-<n>   # a sub-PR that depends on an unmerged one
  pr_size_target: 500            # changed lines, excluding generated files and lockfiles

worktrees:
  path: .claude/worktrees/<token>
  isolation_check: none          # command proving two worktrees don't share state

commands:
  cwd: .                         # where the commands below run
  delegate_safe: [<test>, <lint>]   # what a delegate may run in its worktree
  gate: <full check>             # orchestrator only, post-merge; must match CI
  ports: none                    # the source of truth for dev ports, if any
  sequence_numbers: none         # how to take the next migration number, if any
  teardown: none                 # what to run before removing a worktree

ci:
  cycle: factory:pr-cycle        # the plugin's scripts/pr-cycle.sh: gate, open draft, ship, merge
  max_fix_rounds: 2              # CI failures per PR before asking; PR_CYCLE_MAX_FIX_ROUNDS
  expected_minutes: 30           # typical CI wall time; pr-cycle.sh status sets its backstop from it
  merge_queue: none              # none: pr-cycle.sh merge merges. { label: queue, pre_queue: <command> }: after `<command> <pr>` passes, merge labels the PR and Mergify lands it
  wait: factory:wait-ci           # legacy blocking watch (GraphQL, polls): local CLI only; prefer pr-cycle.sh status on PR events
  signal_workflow: .github/workflows/factory-signal.yml   # copy of templates/factory-signal.yml; labels red CI and review findings
  tender: factory:tend-pr        # skill the GitHub-triggered scheduled task runs on a labelled PR; `none` if no task is set up
  review_comments: factory:pr-review-comments
  review_check: review / Claude review   # caller job / reusable job name
  review_workflow: .github/workflows/claude-review.yml   # the thin caller
  ready_gate: factory:deny-unverified-ready   # refuses marking ready without a gate stamp and a judge pass
  gate_stamp: factory:gate-stamp # runs commands.gate; stamps HEAD's tree on green
  scope_judge: factory:scope-judge   # diff vs the PR and its spec: disabled tests, scope creep
  judge_model: sonnet            # model for the judge's `claude -p` call
  advisory_checks: []            # run but not required; still real

acceptance:                      # what the verify-acceptance verifier needs to run the app
  criteria: "## Acceptance criteria"   # the issue-body section it reads, word for word
  cwd: .
  stack: none                    # bring up this checkout's own backing services and data
  spa_build: []                  # builds needed before serve, if any
  serve: <command>               # backgrounded; the app the criteria exercise
  serve_bearer: none             # instead of serve, when a criterion needs a token
  spa_dev: []
  sign_in: none                  # where seeded sign-ins are documented
  db_read: none                  # read-only database access
  production: never              # the verifier never touches production
  stop: none                     # what tears down serve or serve_bearer

projects:                        # factory:shape-project, factory:prep-queue and factory:drive-project; format in the plugin's reference/project-map.md
  max_active: 3                  # Linear projects labelled factory:driven at once
  max_open_prs: 3                # per driven project
  max_features_building: 1       # per driven project, via implement-feature
  no_progress_breaker: 3         # runs in a row with no progress before the owner is told
  chain_minutes: 5               # after a run that made progress, the next run starts this many minutes later
  low_queue: 2                   # the digest asks for a prep session when fewer issues than this are factory:queued
  merge_low_risk: false          # true: the driver merges low-risk PRs once gate, review and verification pass
  gate_host: cloud               # where an unattended run's gate runs: cloud (the thread itself; templates/cloud-gate-setup.sh) | mac (Remote Control on the owner's Mac) | ci
  people_messages: review        # review: the owner approves each drafted message first | send | none
  risk_paths: []                 # globs that make any PR touching them high risk (UI, API/MCP, money, auth)

memory:                          # where facts live; the factory's MEMORY-MAP.md says what each place owns
  knowledge_base: none           # business facts (a repo or wiki), if any
  project_memory: none           # the claude.ai project whose shared memory holds in-flight work, if any
  local_memory: none             # a local store such as codev (`codev search --project <slug>`), if any
  conventions: none              # personal cross-harness agent conventions, such as ~/.agents/AGENTS.md

invariants: <path>#<heading>     # re-walk at every integration gate

approvals: CLAUDE.md#Approvals   # standing / plan grant / never

deploy:
  on_merge_to_default: none      # workflow that deploys on merge, if any
  rollout_folder: none           # where plan-grant steps run, if anywhere special
  rollout_wrappers: []
```

## Approval tiers

Name where the tiers are defined and any repo-specific rule on top of them, such as who
merges a spec PR.

## Invariants

Name where the invariants live. Add only what has no other home, such as trust
boundaries between surfaces.

## Shared singletons

Things only one agent may hold at a time: the change docs, a browser session, a global
lock, a shared database. Write `none` if there are none.

## Deploy

What a merge deploys, and which steps a merge does not do and so need a plan grant.

## People and channels

Who approves, who agents may message, and where guard refusals and lessons are logged.
