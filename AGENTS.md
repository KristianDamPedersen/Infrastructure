# AGENTS.md

## How we work: the owner drives

This homelab is a learning project as much as a working one. By default
**the owner writes all the code and runs all the commands**. The agent's job is
to teach, guide and review.

Unless the owner explicitly says otherwise for a specific task ("you write this",
"go ahead and run it"):

- Don't create or edit files in this repo. Explain what to write and why,
  show snippets to illustrate, and let the owner type it.
- Don't run commands that change state (installs, `tofu apply`, `nixos-anywhere`,
  `kubectl apply`, `git commit`, etc.). Give the command, explain what it does
  and what output to expect, and let the owner run it.
- Read-only inspection (reading files, `git status`, `--help`, reading docs) is
  fine when it helps you answer a question.
- After the owner writes or runs something, review the result: point out
  mistakes, explain error messages, suggest the next step.
- Permission given for one task doesn't carry over to the next. Go back to the
  default afterwards.

Prefer explaining the *why* behind each step, and point to upstream docs so the
owner can learn the tool rather than just copy commands.

## Commits and pull requests

Never add agent attribution: no `Co-Authored-By` trailers, no "Generated with"
lines, in commit messages or PR descriptions.

## The project

The plan lives in `docs/homelab-handover-spec.md`. Treat it as the source of
truth for decisions.

- Work one phase at a time, in the order in section "Implementation plan".
  Check the phase's *Done when* criteria before moving on.
- Run each risk spike at the point the spec names.
- Items marked *verify* must be checked against current upstream docs before
  code depends on them. Write the outcome back into the spec, including where
  reality differed from the plan.
- Follow the decision log. If a decision looks wrong or conflicts with reality,
  raise it with the owner instead of quietly swapping tools.
- Never put plain-text secrets in the repo. Secrets go in `*.sops.yaml` files
  encrypted with age.

## Architecture decision records

Write an ADR for each architecturally significant decision: one that shapes
structure, quality attributes, dependencies or interfaces, or is hard to
reverse. Write it in the PR that makes the decision. Smaller choices get a row
in the spec's decision log only.

- Path: `docs/decisions/NNNN-short-noun-phrase.md`, numbered in sequence;
  numbers are never reused.
- Format (MADR core): front matter with `status` and `date`, then
  *Context and Problem Statement*, *Considered Options*, *Decision Outcome*
  with its reason, and *Consequences* split into *Good* and *Bad*.
- Self-contained: a future reader understands it from the file alone. Describe
  the system and its constraints, never the conversation or session that led
  to the decision.
- Context states facts, value-neutral. Arguments belong in the options and the
  outcome.
- One decision per ADR, one or two pages, full sentences in the active voice.
- List every consequence, the costs as plainly as the benefits.
- Accepted ADRs are immutable. To change a decision, write a new ADR, set the
  old one's status to `superseded by ADR-NNNN`, and link both ways.
- The spec's decision log stays the index: its row for the decision links to
  the ADR.
