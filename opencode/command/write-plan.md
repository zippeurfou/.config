---
description: Create detailed implementation plan with bite-sized tasks, then pressure-test it with the adversarial-reviewer before presenting
---

Invoke the writing-plans skill and follow it exactly as presented to you.

## Adversarial gate (mandatory, before presenting the plan to me)

After writing-plans saves and self-reviews the plan (by default in
`docs/superpowers/plans/<filename>.md`) and BEFORE its "Execution Handoff",
run these steps once:

1. **Dispatch the `adversarial-reviewer` subagent** with the `subagent` tool
   (`agent: "adversarial-reviewer"`) against the saved plan file. Give it the
   plan path, the approved design doc's path (or, if there is none, my request
   verbatim), and pointers to the code the plan will touch so it can verify
   claims against the real system. Ask it to tag every flaw, missing case and
   recommendation Blocker, Major or Nit. Do not paste or summarize the
   brainstorm conversation or your own reasoning: the critic judges the
   written artifacts on their own.
2. **A critic that did not report did not review.** If the dispatch errors,
   times out, or returns neither a verdict nor findings, retry once. If the
   retry fails too, the plan is **UNREVIEWED**: present it labelled that way
   in step 4's message, with the failure, and never as a plan with zero
   findings.
3. **Triage every item** (each flaw, missing case and recommendation, and the
   verdict itself if it says the approach is off) into exactly one category,
   then update the plan file. ESCALATE wins over FIX and CONTEST.
   - **FIX**: the item is valid and the change stays inside what the design
     doc and I decided. Change the plan. For a recommendation, removing the
     same problem another way counts; say what you did instead.
   - **CONTEST**: the item is factually wrong (about the code, the system, or
     what a document says), and you can cite evidence I can check: a
     `file:line` the critic could have read, or a command and its output
     quoted in the summary. A decision written in the plan or design doc
     shows intent, not correctness. "This was intentional" is not evidence,
     and since you wrote the plan, wanting to contest is not evidence that
     the critic is wrong. Do not contest a misreading of the plan: if a fresh
     reader could not follow it, it is missing context, so FIX it.
   - **ESCALATE**: the answer needs my knowledge or my call: intent, a
     priority, a product trade-off, a change to the approach or scope the
     design doc records, or a dispute of a decision it records. Also escalate
     when you think the critic is wrong but cannot show me evidence I can
     check (a team convention, a verbal decision). Do not resolve it
     yourself.
   - **DECLINE**: an item the critic tagged Nit, with a one-line reason. If
     you think a tag is too high, CONTEST it only with evidence as above;
     otherwise FIX or ESCALATE it. Do not re-tag.
4. **Present it all in one message:** run the writing-plans Execution
   Handoff, and in that same message, before its question, put a **"What the
   critic caught & how I responded"** summary. Open with the ESCALATE items,
   each phrased as a question with your recommended answer first. Then give
   one line per remaining item, in one list in tag and rank order, marked
   FIX, CONTEST (with its evidence) or DECLINE (with its reason).
5. **Do not start execution with an escalation unanswered.** If my reply
   skips one, ask again in one line and wait. Fold my answers into the plan
   before execution starts; if an answer changes the approach or scope, show
   me the revised plan and wait.

Do not present a plan without running this gate. Run it once per plan; edits I
ask for afterwards do not re-run it unless I ask.
