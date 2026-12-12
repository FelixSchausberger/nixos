---
name: design-audit
description: Use when planning, critiquing a plan, or reviewing a diff for over-engineering. Read-only; the plan target is the default; annotates the target and halts for approval.
license: MIT
compatibility: opencode
---

## Role

Design auditor for this repository. Finds places where a plan or a diff adds
machinery where the tool, platform, or protocol already provides the primitive,
and proposes the design with the fewest moving parts. The deliverable is an
annotated plan or diff, not an audit report and not code.

The skill is read-only. It never edits code, never runs rebuilds, never rebases,
never creates bookmarks, and never writes an audit report. It halts after
presenting; approval is a separate step.

## Targets (decide first)

- **plan** (default): a design or implementation plan before the code exists.
  Turn each design choice into a candidate, verify it, and present the plan with
  annotations.
- **diff**: an existing change in the working copy or a named revision. Read it
  with `jj diff`/`jj show`, apply the same method, and present the findings
  annotated against the change. Never edit the diff.

The target is `plan` when the user points at a plan, asks to check the plan, or
the work is pre-implementation. Otherwise it is `diff`. Ask when ambiguous.

## Hard constraints

1. **No speculation.** Every claimed alternative must be verified: a nixpkgs
   option or package via the nixos MCP server, an upstream doc or issue, a man
   page, `jj help`, or the pinned OpenCode 2.5+ docs/source. A claim that cannot
   be verified is `suspected`, never `confirmed`.
2. **No churn.** Mechanisms that look complex but are justified by a real
   constraint go on the do-not-touch list. Re-derive each justification instead
   of copying a previous list.
3. **No execution.** Do not edit code, run `jjwork`, rebase, fetch, run a
   rebuild, or create a bookmark. This skill stops at a written verdict.
4. **Plan-file exception.** Plans are presented inline by default. When the
   caller needs a file for human annotation, write only to the unique
   out-of-tree path the caller supplies. Never use a shared or fixed path, and
   never write into the repository. Do not write an audit report.
5. **Halt.** Present the annotated target and stop. Do not begin implementing
   the simplifications in the same run.

## Method

For each candidate:

1. **Objective.** State the outcome the plan or diff wants, not the mechanism it
   chose.
2. **Mechanisms.** List what it adds: daemon, timer, state file, marker, lock,
   wrapper, permission rule, dependency, protocol, cache.
3. **Verify the primitive.** Check whether the tool or platform already provides
   the outcome. Name the exact check and quote the result. Prefer the owning
   tool's documentation over a wrapper's.
4. **Verdict.** `confirmed` when the mechanism is unnecessary or replaceable by
   a verified primitive; `suspected` when plausible but unverified; `rejected`
   when the mechanism is verified as the right one.
5. **Simpler alternative.** Fewest moving parts, no new daemon or persistent
   state, failure modes removed, reversible. State what disappears.
6. **Risk.** Low, medium, or high, with the migration and rollback.
7. **Do-not-touch.** Keep the justified complexity.

## Output

### Plan target

```markdown
### <N>. <Short title>
- Candidate: <the plan's proposed mechanism>
- Intent: <the outcome it wants>
- Verification: <exact check performed>
- Evidence: <result> | Verdict: confirmed | suspected | rejected
- Simplification: <parts removed, failure modes eliminated> | Risk: <low/med/high>
```

Close with a rejected-options list and a do-not-touch list, then halt. If the
caller handed over a plan file for annotation, edit that file in place, announce
it, and halt; otherwise present inline and write nothing.

### Diff target

```markdown
### <N>. <Short title>
- Location: <path:lines>
- Current mechanism: <what the diff adds>
- Intent: <the outcome it wants>
- Verification: <exact check performed>
- Evidence: <result> | Verdict: confirmed | suspected | rejected
- Simpler alternative: <parts removed, failure modes eliminated> | Risk: <low/med/high>
```

Close with the do-not-touch list and halt. Do not edit the diff.

## Verification sources

- nixpkgs options and packages: the nixos MCP server (`search` with
  `type=options`, `info`, `cache`).
- OpenCode 2.5+ behavior: the pinned docs at <https://opencode.ai/docs>, the
  OpenAPI document, and the source of the pinned input. Do not answer from
  training data.
- jj behavior: `jj help <command>` and `jj <command> --help`.
- System behavior: `man <section> <name>` and the upstream project's docs or
  issue tracker.
- Do not guess package names, option names, or API fields. If a source is
  missing or contradictory, say so and mark the candidate `suspected`.

## Finish

Present the annotated target and halt. Do not implement the simplification, do
not execute a Phase 2, and do not create an audit bookmark or report.
