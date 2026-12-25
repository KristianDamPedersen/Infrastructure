---
status: accepted
date: 2026-12-25
---

# App secrets with a key per project

## Context and Problem Statement

Components need secrets that the platform does not provide, such as API keys
for third-party services. The platform decrypts SOPS files from this
repository with the `sops-age` Secret in `flux-system` (ADR-0007). Only Flux's
kustomize-controller decrypts SOPS; helm-controller does not, and components
arrive as Helm charts (ADR-0008). Each project has its own namespace and
ServiceAccount. The decision log chose SOPS with age everywhere and rejected
External Secrets.

Where do a project's own secrets live, and how do they reach its namespace?

## Considered Options

1. SOPS files in this repository, one folder per project, encrypted to the
   Flux key and the admin key.
2. SOPS files in the project's own repositories, encrypted to an age key per
   project, delivered as a signed artifact and decrypted by a `Kustomization`
   per project.
3. External Secrets with a secret store.
4. Sealed Secrets.

## Decision Outcome

Chosen option: 2.

- Each project gets an age key at onboarding. Its public key goes in the
  project repositories' `.sops.yaml`. Its private key is kept in this
  repository, SOPS-encrypted, and the platform writes it as a `sops-age`
  Secret into the project's namespace.
- A component's CI pushes its encrypted `deploy/secrets/` folder as a small
  OCI artifact and signs it in its own job, like its chart.
- The `tenants` `ResourceSet` generates an `OCIRepository` for that artifact
  and a `Kustomization` that decrypts it with the project's key, running as
  the project's ServiceAccount, so it can only write into that namespace.
- The tenant list has a `secrets` field per project. The machinery is built
  in the phase that creates the first project; until then the field is
  unused.

Option 1 puts every project's secrets in the platform repository, encrypted
to one key that can read them all. Option 3 adds a controller and a secret
store, which the decision log already rejected. Option 4 adds a second
encryption tool next to SOPS.

## Consequences

Good:

- A project's secrets live with its code, and its key can't decrypt any other
  project's secrets.
- The same SOPS and age tooling as everywhere else.
- A leaked project key exposes one project only.

Bad:

- Each onboarding has a manual step: generate the key and put its halves in
  place. A Backstage template can't do it without a custom action.
- Each component publishes a second artifact, and each project gets two more
  Flux resources.
- Rotating a project's key means re-encrypting its secrets and replacing the
  Secret here.
