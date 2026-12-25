---
status: accepted
date: 2026-12-25
---

# Projects as tenants in one tenant list

## Context and Problem Statement

The cluster runs third-party apps that the platform configures itself, such as
Immich and Authentik, and the owner's own software. The owner's software is
organised in projects. A project can have several components (a frontend, an
API, a worker), and each component lives in a repository of its own or in a
project monorepo. The repositories live in the GitHub organisation
`kristianpedersen-lab` and can be public or private.

One person develops and operates everything today, but tenants are treated as
untrusted: a component must not reach other namespaces, create cluster-wide
resources or exceed its share of the worker. Flux reconciles the cluster from
this repository through the Flux Operator (ADR-0007), which can generate
resources from a list of inputs with a `ResourceSet`. OpenTofu writes the
Secrets and object storage users that apps need (ADR-0006). A Backstage
template will later create new projects.

How does a project reach the cluster, and where is it declared?

## Considered Options

1. A folder of manifests per tenant under `flux/tenants/`, written by hand.
2. One tenant list in this repository. Flux expands it with a `ResourceSet`,
   and OpenTofu reads the same file. The platform generates each component's
   `HelmRelease`.
3. One tenant list, but each component ships its own `HelmRelease` inside its
   artifact, as ControlPlane's reference architecture does.
4. Automatic discovery of repositories in the organisation, for example by
   topic, with no change to this repository.

## Decision Outcome

Chosen option: 2.

- A tenant is a **project**: one namespace with one boundary. The project
  entry sets the size preset (`small`, `medium`, `large`, mapped to a
  `ResourceQuota` and `LimitRange`) with optional overrides per limit, an
  optional database, the egress allowlist and the app secrets setting.
- A project lists its **components**. Each component names its chart in GHCR,
  a semver range, its hostnames, its `exposure` (`internal` or `public`,
  ADR-0012) and its `auth` mode (ADR-0011).
- The list lives in one file. Flux reads it as the `tenants` `ResourceSet`
  inputs and generates the Namespace, ServiceAccount, namespaced RoleBinding,
  quota, network policies, `OCIRepository` with cosign verification, and
  `HelmRelease` per component. OpenTofu reads the same file with
  `yamldecode()` for the backup users and Secrets each project needs.
- Each component's CI builds a chart on the shared library chart from
  `platform-kit` and signs it in the component repository's own job, so Flux
  verifies each chart against its own repository's identity.
- New minor and patch releases deploy on their own within the semver range.
  A major version, and any raise of a project's limits, is a pull request to
  the tenant list.
- Private charts and images are pulled with one read-only GitHub App on the
  organisation, written as a pull Secret into each project namespace.
- The project name is the shared key: the namespace, the
  `app.kubernetes.io/part-of` label set by the library chart, `spec.system`
  in each repository's `catalog-info.yaml`, and the `project-<name>` topic on
  GitHub.

Option 1 repeats the same manifests per tenant, and a Backstage template would
have to write a folder of files. Option 3 lets a component change how it is
deployed, beyond its chart's values. Option 4 hides what runs behind a naming
convention, and gives no review step before a new project starts running.

## Consequences

Good:

- Onboarding a project is one reviewed pull request that changes one entry,
  the same shape whether a person or a Backstage template writes it.
- Every project and component that runs is visible in one file, which is
  also the project overview until Backstage arrives.
- Flux, `edge` and `platform` all act on the same merge, so a project's
  namespace, backup user and Secrets can't drift apart.
- The Flux Operator already runs, so the `ResourceSet` adds no controller.

Bad:

- A mistake in the `ResourceSet` template affects every tenant at once.
- One file is read by two tools with different schemas in mind; a field
  OpenTofu needs must not break Flux's expansion, and the reverse.
- The cluster's GitHub App can read every private package in the
  organisation, which is acceptable only while the owner is the only
  developer.
- Components can't change their own quotas, hostnames or sign-in; each such
  change waits for a pull request here.
