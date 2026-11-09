# 0001. Borrow EGM's review rules into the plan gate instead of installing EGM

- **Status:** Accepted
- **Date:** 2026-11-09
- **Deciders:** mferradou

## Context

Google's Elephant-Goldfish Model plugin (EGM, v0.1.1, repo at commit `5382b17`)
reviews design docs with fresh-context subagents ("goldfish") that never see the
drafting conversation. We evaluated it against what we run: superpowers plus the
`/write-plan` adversarial gate (`docs/plans/2026-07-08-adversarial-plan-gate-design.md`).

EGM covers design and review, plus a doc-drift report and a README bootstrap;
nothing for implementation, TDD, debugging or code review. Its OpenCode adapter
targets V1 1.18.29 (`docs/opencode.md`), and V2 support is an open issue (#282).
In the maintainer's V2 test the global and project AGENTS.md reached every
reviewer, the same leak our own critic has (see Consequences), so on V2 EGM
brings no isolation gain. Its drafting skill refuses to rank options, against
our "options ranked by quality" rule. A brainstorm plus review spawns about 17
reviewers. The only controlled test found no gain over a plain plan read by an
informed approver, at about 5x the cost
(https://programmingtheloop.com/experiments/egm-pilot/, 2 to 3 runs per arm).

The comparison also exposed drift in our own gate. `/write-plan` still used V1
dispatch wording (Task tool, `subagent_type`) and the stale `docs/plans/` path.
The critic had no model, so it ran on the author's model. "Auto-revise" let the
author grade the critique. The brief passed brainstorm deliberation to the
critic. Superpowers was pinned at v7.0.0, whose brainstorming skipped the design
doc in 24 of 24 runs of one test scenario (3 of 24 after v7.0.1).

## Decision

We will keep superpowers and the `/write-plan` gate as our design-review path
and port EGM's review discipline into it as text:

- the critic tags every item Blocker, Major or Nit, and the author triages each
  one FIX (inside the approved design only), CONTEST (evidence the user can
  check; a decision in the plan or design doc is not evidence), ESCALATE (wins
  over FIX and CONTEST; leads the summary as a question with a recommended answer;
  execution waits for the answer) or DECLINE (critic-tagged Nits only);
- a critic that fails twice leaves the plan UNREVIEWED, never "zero findings";
- the critic gets artifact paths (or the request verbatim) and code pointers,
  no deliberation.

These rules adapt google/elephant-goldfish-model (Apache-2.0),
`skills/egm-resolve/SKILL.md` lines 54-82 and `skills/egm-review-loop/SKILL.md`
lines 140-144. We dropped its rule that context only a zero-context reviewer
needs goes to ESCALATE (lines 74-76): writing-plans assumes zero-context
executors, so that context belongs in the plan.

We also pin `adversarial-reviewer` to `google-vertex/claude-fable-5-1@default#max`,
bump superpowers to v7.0.2, fix the V2 wiring and the plan path, and make
`/brainstorm` point at the `/write-plan` gate instead of restating it.

## Alternatives considered

- **Install EGM beside superpowers** - rejected: two workflows for one job, a
  V1-only adapter, no isolation gain on V2, and no measured gain.
- **Community port `opencode-egm` (npm 0.1.3)** - rejected: a week old, one
  maintainer, and the same instruction leak as our critic.
- **Change nothing** - rejected: leaves the drifted wiring and self-graded critique.
- **Critic on another model family (Gemini 4 Argon)** - deferred: more independent
  blind spots, but untested here; Fable matches our routing for deep design review.

## Consequences / trade-offs

- Makes easier: one workflow; findings can no longer be waved off silently; a
  failed review is visible; the critic no longer shares the author's model.
- Makes harder / accepting: Fable lists at 10/50 USD per million tokens against
  4/20 for Opus 5.5. An isolation probe on 2026-11-09 showed the critic still
  receives the global AGENTS.md and is offered the `skill` tool, image
  generation, and the Code Mode tools of `datadog-mcp`, `drawio-mcp` (whose
  `set_page` writes files) and `ghdevmcp`: the V1-era `mcp-*` deny blocks only
  servers whose names start with `mcp-`. Not fixed by this decision.
- The gate runs only through `/brainstorm` and `/write-plan`. When the
  brainstorming skill is loaded directly, it hands off to writing-plans with no
  gate (accepted as YAGNI in the July design; not changed here).
- Revisit if: EGM ships verified V2 reviewer isolation (#282) or an outcome eval
  (#61); design-level mistakes keep reaching code review; or the critic's
  findings turn out mostly nits.
