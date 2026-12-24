---
status: accepted
date: 2026-12-24
---

# Split the cluster root into `cluster` and `platform`

## Context and Problem Statement

OpenTofu builds the Kubernetes cluster in two layers. The first layer creates
the Talos image and the Incus VMs, applies the Talos machine configuration,
bootstraps etcd and produces the cluster's API endpoint and admin credentials.
The second layer works inside the running cluster: it installs Cilium, installs
Flux, and creates the `sops-age` Secret and the Secrets that carry outputs from
`edge`.

The second layer uses the `kubernetes` and `helm` providers. OpenTofu
configures a provider before it creates resources, so these providers need the
endpoint and credentials at plan time. In one root, those values come from
Talos resources in the same plan and are unknown on the first plan and after
any change that replaces the cluster or rotates its client certificate.
OpenTofu 1.13 has no deferred actions for unknown provider configuration. The
`kubernetes` provider documents that its resources should not live in the same
module as the cluster that serves them, and `kubernetes_manifest` needs the API
during planning.

The decision log so far lists three OpenTofu states: `seed`, `edge` and
`cluster`. Section 11 of the spec has a drill that destroys and re-applies the
cluster.

How should the cluster's OpenTofu code be split so that every plan has known
provider configuration?

## Considered Options

1. One `cluster` root, with the `kubernetes` and `helm` providers configured
   from Talos resource attributes in the same root.
2. One `cluster` root, applied the first time in two steps with `-target`.
3. Two roots: `cluster` (image, VMs, Talos, kubeconfig outputs) and `platform`
   (Cilium, Flux, Secrets), where `platform` reads `cluster`'s outputs.
4. One `cluster` root in which Talos installs Cilium and Flux through
   `KubeInlineManifestConfig` documents rendered from Helm templates, with no
   `kubernetes` or `helm` provider.

## Decision Outcome

Chosen option: 3.

- `tofu/cluster` creates the image, the VMs and the Talos configuration, and
  outputs the Kubernetes endpoint, CA certificate, client certificate and
  client key as sensitive outputs.
- `tofu/platform` reads those outputs with `terraform_remote_state`, decrypted
  through the `remote_state_data_sources` block of its own encryption
  configuration, and configures the `kubernetes` and `helm` providers from
  them. It also reads `edge`'s outputs the same way.
- `platform` keeps its state at `platform/terraform.tfstate` in the
  `tofu-state` bucket, encrypted with its own passphrase.
- CI runs `cluster` before `platform`, so `platform` never reads a client
  certificate that `talos_cluster_kubeconfig` would have renewed.

Option 1 works on some first applies but fails whenever the credentials become
unknown, which happens in the rebuild drill. Option 2 puts a manual step outside
CI into every rebuild. Option 4 removes the providers, but Talos never updates
or deletes resources it created from inline manifests, the Secrets from `edge`
would live in the Talos machine configuration, and the hand-over of Cilium to
Flux would have to adopt objects that Helm did not install.

## Consequences

Good:

- Every plan in both roots has known provider configuration, including the
  first plan after a rebuild.
- A change to Cilium, Flux or a Secret can never replace a Talos VM, because
  `platform` has no resources that manage VMs.
- This matches the `kubernetes` provider's own guidance.

Bad:

- A fourth state, a fourth passphrase and a second lab job in the OpenTofu
  workflow.
- A rebuild is two applies in a fixed order, and the workflow has to enforce
  that order.
- `platform` can decrypt and read all of `cluster`'s state, including the Talos
  machine secrets, not only the outputs it uses.
- When the roots name their PBKDF2 key providers differently, both must set the
  same `encrypted_metadata_alias`, or `platform` cannot decrypt `cluster`'s
  state.
- PR plans for `platform` need the passphrases of `platform`, `cluster` and
  `edge`.
