---
status: accepted
date: 2026-12-16
---

# Run OpenTofu in GitHub Actions

## Context and Problem Statement

The `edge` and `cluster` OpenTofu roots need plan and apply runs, and every
change to them goes through a pull request that should show its plan. The
`seed` root runs from the workstation and keeps its state in Git.

The lab runs on one laptop with 15 GiB of usable memory, and the planned
workloads leave about 1 GB of headroom when 2 GB is reserved for a service on
the host. `edge` talks only to public APIs: Cloudflare, UpCloud and Tailscale.
`cluster` talks to the Incus, Talos and Kubernetes APIs, which are reachable
only over the tailnet.

The repository is public on GitHub. NixOS machines deploy by pulling `main`
with comin, and CI has no SSH access to the lab. One person operates the
infrastructure.

Where do OpenTofu runs execute, and how are they triggered?

## Considered Options

1. Terrakube on node-1, as containers with its own Postgres, triggered by
   GitHub webhooks through Tailscale Funnel.
2. Atlantis on node-1, triggered by GitHub webhooks through Tailscale Funnel.
3. A self-hosted GitHub Actions runner on node-1.
4. GitHub-hosted runners, joining the tailnet for jobs that need the lab.
5. Runs from the workstation only.

## Decision Outcome

Chosen option: 4.

- A workflow plans on pull requests from branches in this repository and
  posts the plan as a comment. Pull requests from forks run no plan.
- A merge to `main` applies. `edge` applies straight away. `cluster` applies
  only after approval in the `cluster` GitHub Environment, because a bad plan
  there can replace a Talos node.
- The only GitHub secret is an age key. It decrypts `secrets/ci.sops.yaml`,
  which holds the cloud tokens, the `tofu-state` key and the state
  passphrases.
- `cluster` jobs join the tailnet as ephemeral nodes tagged `tag:ci`, whose
  ACL allows the Incus, Talos and Kubernetes API ports and nothing else.
  `edge` jobs stay off the tailnet.
- State lives in the `tofu-state` bucket through the `s3` backend with a lock
  file, encrypted with OpenTofu state encryption. A `concurrency` group per
  root keeps runs from overlapping.
- A nightly plan per root reports drift to ntfy.

Option 1 uses 2 GB on the host and adds seven containers, a public webhook
path, a database backup and its own configuration root. Option 2 is light but
still needs a service and a public webhook path on node-1, and stops every
run, `edge` included, when node-1 is down. Option 3 needs no inbound path, but
GitHub advises against self-hosted runners on public repositories, because a
pull request can run code on the machine. Option 5 gives no plans on pull
requests and no record of runs.

## Consequences

Good:

- No service runs on the host, which frees 2 GB of memory and removes
  everything there was to back up and upgrade.
- `edge` can be planned and applied while node-1 is down.
- The same workflow runs on a laptop for break-glass: `secretspec run` with
  the same backend.

Bad:

- Plans and logs are public. Any value not marked `sensitive` is visible to
  everyone.
- The cloud tokens and state passphrases sit behind one GitHub secret. A
  compromise of the repository's Actions reaches them, and the lab's API ports
  over the tailnet.
- CI reaches into the lab, an exception to the pull model that comin follows.
  The `tag:ci` ACL limits it to the API ports.
- A failed apply leaves `main` ahead of the real infrastructure until a fix is
  merged.
- `tofu/edge` manages the ACL that grants `tag:ci` its access. A broken ACL
  blocks `cluster` runs, but not the `edge` run that fixes it.
