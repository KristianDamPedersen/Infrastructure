---
status: accepted
date: 2026-12-24
---

# Bootstrap Flux with the Flux Operator

## Context and Problem Statement

Flux reconciles the cluster from the `flux/` folder of this repository. Before
it can do that, something has to install the Flux controllers and create the
objects that point them at the repository.

The repository is public on GitHub. The `protect-main` ruleset requires a pull
request and passing checks for every change to `main`. Section 6 of the spec
states that CI never commits to Git. NixOS hosts already pull `main` over HTTPS
with comin and hold no Git credential. The OpenTofu `platform` root
(ADR-0006) installs what the cluster needs before Flux runs.

How is Flux installed and connected to the repository?

## Considered Options

1. The `flux_bootstrap_git` resource of the `fluxcd/flux` provider, which
   installs Flux and commits its manifests to the repository.
2. Flux manifests generated with `flux install --export`, committed by the
   owner in a pull request, and applied once by OpenTofu.
3. The Flux Operator: OpenTofu installs the operator and a `FluxInstance`
   resource, and the operator installs and upgrades Flux.

## Decision Outcome

Chosen option: 3.

- `tofu/platform` uses the `controlplaneio-fluxcd/flux-operator-bootstrap`
  module. Its bootstrap Job installs the operator chart and applies the
  `FluxInstance` only when they are missing, so Flux owns both after the first
  sync and OpenTofu doesn't fight Flux over them.
- The `FluxInstance` file lives in Git under `flux/clusters/home/`. Its `sync`
  section points at `https://github.com/KristianDamPedersen/Infrastructure.git`,
  `refs/heads/main`, with no pull secret.
- The module creates the `sops-age` Secret before the `FluxInstance`. A
  `kustomize.patches` entry in the `FluxInstance` adds SOPS decryption with
  that Secret to the generated sync `Kustomization`.
- `spec.distribution.version` pins a Flux minor series, for example `2.10.x`.
- Cilium is installed first, because the bootstrap Job is a normal pod and
  needs a CNI.

Option 1 commits to `main`, so its credential needs write access and a bypass
of the ruleset, and it breaks the rule that CI never commits to Git. Option 2
keeps Git read-only, but every Flux upgrade means regenerating a large manifest
with the CLI by hand.

## Consequences

Good:

- Nothing writes to `main`, the ruleset needs no bypass, and the cluster holds
  no Git credential, the same as comin on the hosts.
- A Flux upgrade is a change to one version field in a pull request.
- According to its README, the bootstrap module applies Secrets on each run without storing them in OpenTofu state.

Bad:

- One more controller runs in the cluster. Its chart requests 64 MiB of memory,
  which comes out of the worker's budget.
- The operator is version 0.x, licensed AGPL-3.0, and led by one vendor
  (ControlPlane). The Flux docs list it as an alternative, not the default.
- Flux's own documentation and most examples describe `flux bootstrap`, so
  examples need translating to `FluxInstance` fields.
- The bootstrap module runs a Kubernetes Job from OpenTofu. A failed Job
  surfaces as a failed apply with its logs in the cluster, not in the plan.
