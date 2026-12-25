# Phase 8 research: flux/infra, tenants and the internal Gateway

Checked 2026-12-25 against GitHub release tags (read with `gh api`), chart values at those tags and upstream docs. Nothing here has run in the cluster. Examples are untested sketches. Memory figures called "observed" or "idle" are estimates, not chart defaults; measure after install.

> These notes record the research behind phase 8 as it stood on 2026-12-25. The spec (section 10, phase 8, and section 13) holds the decisions, including the owner's D1 to D8; where the two differ, the spec wins. Examples are untested sketches.

Items are in ID order (P1 to P18). Each has its sources and a confidence level.

## Versions

| Component | Version (2026-12-25) | Chart and repository | Notes |
|---|---|---|---|
| Flux | v2.10.2 (helm-controller v1.7.3 with Helm v4.3.3, notification-controller v1.10.2) | via the Flux Operator, `2.10.x` | No 2.11 yet |
| Flux Operator | v0.65.0 | `oci://ghcr.io/controlplaneio-fluxcd/charts/flux-operator` 0.65.0; bootstrap module v0.11.0 | Latest |
| Cilium | v1.20.6 | `oci://quay.io/cilium/charts/cilium` 1.20.6 | Already installed |
| Envoy Gateway | v1.10.1 (Envoy 1.40.2), supports Kubernetes 1.34 to 1.37 | `oci://docker.io/envoyproxy/gateway-helm` `v1.10.1` (version has the `v`); CRD-only chart `oci://docker.io/envoyproxy/gateway-crds-helm` `v1.10.1` | Bundles Gateway API v1.6.1, experimental channel |
| cert-manager | v1.22.0 | `oci://quay.io/jetstack/charts/cert-manager` `v1.22.0`, `crds.enabled: true` | Default ECDSA key is now P-384 |
| Longhorn | v1.13.1 | `https://charts.longhorn.io`, chart `longhorn` 1.13.1 | Still latest |
| snapshot CRDs and snapshot-controller | external-snapshotter v8.7.1 | Piraeus `https://piraeus.io/helm-charts/`, chart `snapshot-controller` 5.4.1 | Matches Longhorn's bundled csi-snapshotter v8.7.1 |
| VolSync | v0.17.0 (restic v0.19.1) | `https://backube.github.io/helm-charts/`, chart `volsync` 0.17.0 | |
| CloudNativePG | v1.31.0 | `oci://ghcr.io/cloudnative-pg/charts/cloudnative-pg` 0.30.0 (cosign-signed) | Default operand image is now PostgreSQL 19 |
| Barman Cloud plugin | v0.16.0 | `plugin-barman-cloud` 0.9.0, same repository | Needs CloudNativePG 1.30 or newer and cert-manager |
| CrowdSec | v1.8.3 | `https://crowdsecurity.github.io/helm-charts`, chart `crowdsec` 0.24.3 (appVersion v1.8.2); 2.0.0-rc.1 is a rewrite | Owner decision below |
| Envoy bouncer | kdwils/envoy-proxy-crowdsec-bouncer v0.8.5 | `oci://ghcr.io/kdwils/charts/envoy-proxy-bouncer` 0.8.5 | Community, one maintainer |
| CrowdSec Envoy parser | `yanis-kouidri/envoy` collection | CrowdSec Hub | Community |
| ntfy | server v2.39.0 (ntfy.sh) | | No native Flux provider |

## Differs from the spec or ADRs

Security and correctness:

1. **ResourceSet escalation (P1, P3).** The Flux Operator chart aggregates `resourcesets` create rights into the built-in `admin` and `edit` ClusterRoles. With operator multitenancy off (the chart default, and how `tofu/platform` installs it), a tenant bound to `admin` could create a ResourceSet that the operator applies as cluster-admin. Fix: operator value `multitenancy.enabled: true`, which means managing the operator from Git with a values file that `tofu/platform` also passes to the bootstrap module (`operator_chart.values_yaml`). The spec's "Flux multi-tenancy lockdown" only covers the `FluxInstance`.
2. **Platform Flux objects need `serviceAccountName` (P1)** once `cluster.multitenant: true`. Choose `kustomize-controller`/`helm-controller` (Flux docs) or `flux-operator` (d2-fleet).
3. **SOPS decryption isn't inherited (P1).** The `FluxInstance` patch only reaches the generated `flux-system` Kustomization. Each child Kustomization whose path holds `*.sops.yaml` needs its own `decryption` block.
4. **The Flux Operator Web UI is on by default, without login, on port 9080 (P3)**, and the chart's NetworkPolicy admits every namespace. Turn it off (`web.enabled: false`) until Authentik can guard it.
5. **A route-level `SecurityPolicy` replaces the Gateway-level one (P11)** unless it sets `mergeType: StrategicMerge`. ADR-0011's `auth: gateway` OIDC policy, or any tenant policy, would silently drop the CrowdSec check. Generated policies set `mergeType`; admission policy stops tenants removing it or setting `extAuth`.
6. **The LB pool needs a namespace selector (P6).** Otherwise any tenant `LoadBalancer` Service takes a pool IP. Add `services.loadbalancers: "0"` to tenant quotas too.
7. **Deleting the Cilium HelmRelease from Git uninstalls the CNI (P2).** Annotate it `kustomize.toolkit.fluxcd.io/prune: disabled`.
8. **cert-manager's Cloudflare token needs `Zone Read` as well as `DNS Write` (P5).** `tofu/edge` grants only `DNS Write` (decision log row "cert-manager's DNS token"). Expect "Found no Zones" until it is added.
9. **A Longhorn `VolumeSnapshotClass` without `parameters.type` makes a backup, not a snapshot (P8).** VolSync needs `type: snap`.

Design details the spec doesn't state:

10. **Tenants can't create HTTPRoutes with `admin` alone (P1, *verify*).** Gateway API CRDs ship no aggregated roles, and section 5 has each chart ship its own HTTPRoute. The tenant RoleBinding needs an extra ClusterRole for `httproutes` (and any Envoy Gateway policy kinds tenants may attach).
11. **One Alert can't watch everything under lockdown (P14).** With no cross-namespace refs, an `Alert` only sees objects in its own namespace. Keep platform HelmReleases and Kustomizations in `flux-system` with `targetNamespace`, and generate a Provider and Alert per tenant namespace.
12. **No native ntfy provider in Flux 2.10 (P14).** Use `type: generic` plus ntfy's inline templating headers.
13. **The tenant list can't be a bare list (P13).** Make `flux/tenants/tenants.yaml` a partial `ResourceSet` holding `spec.inputs`, merged by kustomize onto the template; OpenTofu reads `yamldecode(file(...)).spec.inputs`. Nested component loops need `resourcesTemplate`, and every optional field needs `get … | default …` because the engine fails on missing keys.
14. **Gateway `spec.addresses` doesn't set the LB IP (P4).** Envoy Gateway turns it into `externalIPs`. Set `lbipam.cilium.io/ips` through a per-Gateway `EnvoyProxy` instead.
15. **`externalTrafficPolicy: Local` (Envoy Gateway's default) conflicts with L2 announcements** per Cilium's docs (P4, P6). It works, and keeps real client IPs, only while the Envoy pods and the L2 policy are both pinned to `talos-w-1`. Pin both explicitly; this matters again when node 2 arrives.
16. **Two Gateways mean two Envoy Deployments (P4)**; `mergeGateways` would leave one Service and one IP.
17. **Longhorn 1.13 added `longhorn-global-manager` with 3 replicas (P7)**; the UI and four CSI sidecars also default to several replicas. Set all to 1. The chart also creates the default StorageClass itself, so either the chart or `infra/configs` owns it, not both.
18. **The Barman Cloud plugin must run in `cnpg-system` (P10)** and starts after cert-manager.
19. **No official CrowdSec Envoy bouncer exists (P11).** `crowdsecurity/cs-envoy-bouncer` is an empty repo. The usable option is the community kdwils bouncer (ext_authz over gRPC), 0.x, one maintainer, "not tested in production".
20. **The `crowdsec` namespace needs Pod Security `privileged` (P11)**: the agent mounts hostPath `/var/log`, which `baseline` forbids. LAPI uses PVCs, so CrowdSec installs after Longhorn.
21. **Tenant default-deny needs CloudNativePG rules (P12c)**: ingress from `cnpg-system` on TCP 8000, egress from database pods to the kube-apiserver, and egress to the UpCloud S3 endpoint.
22. **The ZFS pool alert belongs on node-1 (P15)**, as a systemd timer with `ntfy-send`. Talos can't see the host pool.
23. **UpCloud API tokens have no scopes and expire within a year (P15).** A balance CronJob would hold full account rights. Use a billing-only subaccount (*verify*), or run the check in GitHub Actions where the token already lives.
24. **VolSync movers run unprivileged by default (P9).** Immich's library probably needs `volsync.backube/privileged-movers: "true"` on the namespace (phase 11). The restic Secret holds the password and the S3 keys together, but the spec has the password in SOPS and the keys from `tofu/platform`: one of them has to write the whole Secret.
25. **Memory (P17).** Envoy Gateway (about 1.3 GiB requested at defaults, about 0.7 GiB of limits tuned) and CrowdSec (about 0.9 GiB at defaults, about 0.5 GiB tuned) each exceed their 0.3 GB line in section 3. cilium-envoy has no budget line.
26. **Flux placement (noticed, outside scope).** Section 3 puts Flux on talos-cp-1, but the `FluxInstance` has no toleration for the control-plane taint, so the controllers probably run on the worker. Check with `kubectl -n flux-system get pods -o wide`.

## Owner decisions

- Service account for platform Flux objects: `kustomize-controller`/`helm-controller` (recommended) or `flux-operator` (P1).
- Gateway API CRDs from `gateway-helm` (experimental channel, `crds: CreateReplace`, recommended) or from `gateway-crds-helm` on the standard channel (P4).
- Who owns the `longhorn` StorageClass: the chart or `infra/configs` (P7).
- CrowdSec chart 0.24.3 now and migrate later, or wait for 2.0.0 (P11).
- Bouncer `failOpen`: true keeps the site up when the bouncer dies, false blocks all public traffic then (P11).
- UpCloud balance check: CronJob with a subaccount token, or GitHub Actions (P15).
- Whether Flux moves to talos-cp-1 as section 3 says (P17).


## P1. Flux structure and multi-tenancy

### Answer

`flux/clusters/home/` (synced by the generated `flux-system` Kustomization) holds four Flux Kustomizations, all in `flux-system`:

- `infra-controllers` → `./flux/infra/controllers`, `wait: true`.
- `infra-configs` → `./flux/infra/configs`, `dependsOn: infra-controllers`, `wait: true`.
- `tenants` → `./flux/tenants`, `dependsOn: infra-configs`.
- `apps` → `./flux/apps`, `dependsOn: infra-configs` (phase 10 onward).

`wait: true` health-checks every applied object with kstatus (HelmRelease, Deployment, CRD, ResourceSet all report Ready). Use `healthChecks` only to name objects that a Kustomization doesn't apply itself, and `healthCheckExprs` for CRDs without kstatus conditions. `dependsOn` on a Kustomization in the same namespace is not a cross-namespace reference.

### FluxInstance fields (v0.65.0, `fluxcd.controlplane.io/v1`)

`spec.cluster`:

- `multitenant: true` adds, through the operator's built-in profile (`internal/builder/profiles.go`):
  - `--no-cross-namespace-refs=true` on kustomize-, helm-, notification-, image-* controllers and source-watcher;
  - `--no-remote-bases=true` on kustomize-controller;
  - `--default-service-account=<tenantDefaultServiceAccount or "default">` on kustomize-controller and helm-controller (plus source-watcher on Flux ≥ 2.10);
  - a patch on the generated sync `Kustomization`: `spec.serviceAccountName: kustomize-controller`.
- `tenantDefaultServiceAccount: flux` (optional, default `default`): the SA in the object's own namespace. Name it the same as the per-tenant SA the ResourceSet creates, so a tenant object without `serviceAccountName` still works and anything in `flux-system` without one fails closed (no `flux` SA there).
- `multitenantObjectIdentity`, `objectIdentityRBAC`, `tenantDefaultDecryptionServiceAccount`, `tenantDefaultKubeConfigServiceAccount`: cloud/object-identity features. Not needed here; `multitenantObjectIdentity` requires `objectIdentityRBAC: true`.

No field is called `tenantDefaultServiceAccount` on the operator itself; that is chart value `multitenancy.defaultServiceAccount` (P3).

```yaml
spec:
  cluster:
    type: kubernetes
    size: small
    multitenant: true
    tenantDefaultServiceAccount: flux
    networkPolicy: true
```

### Which service account platform objects use

Two cluster-admin identities exist in `flux-system`:

- `kustomize-controller` and `helm-controller`, bound to `cluster-admin` by Flux's `cluster-reconciler` ClusterRoleBinding (`flux2/manifests/rbac/reconciler.yaml`). The upstream lockdown docs use `kustomize-controller` for `flux-system`.
- `flux-operator`, bound to `cluster-admin` by the operator chart (`admin-clusterrole.yaml`). d2-fleet's `tenants` Kustomization and its operator `HelmRelease` use `serviceAccountName: flux-operator`.

Recommendation: `serviceAccountName: kustomize-controller` on platform Kustomizations and `helm-controller` on platform HelmReleases. It matches the Flux docs and keeps working if the operator is ever removed. d2-fleet's `flux-operator` choice is equally valid; pick one and use it everywhere.

### How the SOPS patch interacts

The `FluxInstance` build applies both the multitenant profile patch and the owner's `kustomize.patches` to the generated `flux-system` Kustomization. They add different paths (`/spec/serviceAccountName`, `/spec/decryption`), so they don't conflict. They only reach objects the operator generates, not the Kustomizations committed under `flux/clusters/home/`. Each of those needs its own `decryption` block when it applies SOPS files. The `sops-age` Secret is in `flux-system`, the same namespace as the Kustomizations, so the lockdown doesn't block it.

### Example

```yaml
# flux/clusters/home/infra.yaml
apiVersion: kustomize.toolkit.fluxcd.io/v1
kind: Kustomization
metadata:
  name: infra-controllers
  namespace: flux-system
spec:
  serviceAccountName: kustomize-controller
  interval: 1h
  retryInterval: 2m
  timeout: 10m
  sourceRef:
    kind: GitRepository
    name: flux-system
  path: ./flux/infra/controllers
  prune: true
  wait: true
  decryption:
    provider: sops
    secretRef:
      name: sops-age
---
apiVersion: kustomize.toolkit.fluxcd.io/v1
kind: Kustomization
metadata:
  name: infra-configs
  namespace: flux-system
spec:
  serviceAccountName: kustomize-controller
  dependsOn:
    - name: infra-controllers
  interval: 1h
  retryInterval: 2m
  timeout: 5m
  sourceRef:
    kind: GitRepository
    name: flux-system
  path: ./flux/infra/configs
  prune: true
  wait: true
---
apiVersion: kustomize.toolkit.fluxcd.io/v1
kind: Kustomization
metadata:
  name: tenants
  namespace: flux-system
spec:
  serviceAccountName: kustomize-controller
  dependsOn:
    - name: infra-configs
  interval: 1h
  retryInterval: 2m
  sourceRef:
    kind: GitRepository
    name: flux-system
  path: ./flux/tenants
  prune: true
  wait: true
```

Notes:

- Give `flux/infra/controllers/` and each subfolder an explicit `kustomization.yaml`. `cilium/values.yaml` is not a Kubernetes object, and it should only enter the build through a `configMapGenerator`.
- Don't put `postBuild.substitute` on `tenants`: it rewrites `${…}` and could touch template text.
- Keep platform `HelmRelease`s in `flux-system` with `targetNamespace` and an `OCIRepository` in `flux-system`: no cross-namespace references, and one `Alert` covers them (P14).

### Memory

Flux controllers request 64Mi each, limit 1Gi by default; `size: small` lowers kustomize- and helm-controller limits to 512Mi. Four controllers request 256Mi; the operator requests 64Mi with a 1Gi limit.

### Confidence

High (read from operator source v0.65.0, Flux docs and d2-fleet `main`).

### Sources

- https://github.com/controlplaneio-fluxcd/flux-operator/blob/v0.65.0/docs/api/v1/fluxinstance.md
- https://github.com/controlplaneio-fluxcd/flux-operator/blob/v0.65.0/internal/builder/profiles.go
- https://github.com/controlplaneio-fluxcd/flux-operator/blob/v0.65.0/api/v1/fluxinstance_types.go
- https://github.com/fluxcd/website/blob/main/content/en/flux/installation/configuration/multitenancy.md
- https://github.com/fluxcd/flux2/blob/v2.10.2/manifests/rbac/reconciler.yaml
- https://github.com/controlplaneio-fluxcd/charts/blob/main/charts/flux-operator/templates/admin-clusterrole.yaml
- https://github.com/controlplaneio-fluxcd/d2-fleet/blob/main/clusters/staging/flux-system/flux-instance.yaml
- https://github.com/controlplaneio-fluxcd/d2-fleet/blob/main/clusters/staging/tenants.yaml
- https://github.com/fluxcd/source-controller/blob/v1.10.2/config/manager/deployment.yaml (resources)



## P2. Cilium adoption by a Flux HelmRelease

### Answer

Use an `OCIRepository` for `oci://quay.io/cilium/charts/cilium` at tag `1.20.6`, a HelmRelease with `chartRef`, and the existing `flux/infra/controllers/cilium/values.yaml` fed through a kustomize `configMapGenerator` plus `valuesFrom`. `tofu/platform` keeps reading the same file. The adoption logic from the phase 7 research (B4) still holds at helm-controller v1.7.3. With empty `status.history`, an existing `cilium` release in `kube-system` counts as `Unmanaged`, so the first reconcile runs a Helm **upgrade** with take-ownership on by default. No adoption field is needed.

### Kinds and fields

- `source.toolkit.fluxcd.io/v1` `OCIRepository`: `url`, `ref.tag`, `layerSelector.mediaType: application/vnd.cncf.helm.chart.content.v1.tar+gzip`, `operation: copy`.
- `helm.toolkit.fluxcd.io/v2` `HelmRelease`:
  - `releaseName: cilium`, `targetNamespace: kube-system`, `storageNamespace: kube-system` (all required; the defaults would create `kube-system-cilium` or store the release in `flux-system`).
  - `chartRef.kind: OCIRepository`.
  - `valuesFrom[].kind/name/valuesKey` (default key `values.yaml`).
  - `driftDetection.mode` (`disabled`, `warn` or `enabled`) and `ignore[].paths/target`.
  - `install/upgrade.strategy.name` (`RemediateOnFailure` or `RetryOnFailure`), `upgrade.crds` (`Skip`, `Create` or `CreateReplace`).
- The ConfigMap name: either `generatorOptions.disableNameSuffixHash: true` plus the label `reconcile.fluxcd.io/watch: Enabled` (helm-controller then upgrades as soon as the ConfigMap changes), or the hashed name with a `kustomizeconfig.yaml` `nameReference` for `spec/valuesFrom/name`, as Flux's guide shows for Secrets. The fixed name plus the watch label is simpler and keeps the name stable for `flux diff`.

### Example

```yaml
# flux/infra/controllers/cilium/kustomization.yaml
apiVersion: kustomize.config.k8s.io/v1beta1
kind: Kustomization
namespace: kube-system
resources: [ocirepository.yaml, helmrelease.yaml]
configMapGenerator:
  - name: cilium-values
    files: [values.yaml]          # the same file tofu/platform reads
generatorOptions:
  disableNameSuffixHash: true
  labels:
    reconcile.fluxcd.io/watch: Enabled
---
apiVersion: source.toolkit.fluxcd.io/v1
kind: OCIRepository
metadata: {name: cilium, namespace: kube-system}
spec:
  interval: 12h
  url: oci://quay.io/cilium/charts/cilium
  ref: {tag: "1.20.6"}            # must equal helm_release.cilium.version for the hand-over
  layerSelector:
    mediaType: application/vnd.cncf.helm.chart.content.v1.tar+gzip
    operation: copy
---
apiVersion: helm.toolkit.fluxcd.io/v2
kind: HelmRelease
metadata:
  name: cilium
  namespace: kube-system
  annotations:
    kustomize.toolkit.fluxcd.io/prune: disabled   # removing this file must never uninstall the CNI
spec:
  interval: 30m
  releaseName: cilium
  storageNamespace: kube-system
  targetNamespace: kube-system
  chartRef: {kind: OCIRepository, name: cilium}
  valuesFrom:
    - kind: ConfigMap
      name: cilium-values
  install:
    strategy: {name: RetryOnFailure}
  upgrade:
    strategy: {name: RetryOnFailure}   # never roll back or uninstall a CNI automatically
  driftDetection:
    mode: warn                          # move to enabled after a week of clean events
```

Putting the HelmRelease in `kube-system` makes `storageNamespace` default correctly, but keep it explicit. With Flux multi-tenancy (P1), the platform Kustomization's service account must be allowed to write `kube-system`.

### Restart risks

- An upgrade with the same chart version and identical values renders the same pod templates. Cilium's DaemonSet only gets a config checksum annotation when `rollOutCiliumPods: true` (default `false`), so the adoption shouldn't restart agents. helm-controller adds `helm.toolkit.fluxcd.io/name` and `namespace` labels to object metadata, which doesn't touch pod templates (medium confidence; check with `kubectl get ds cilium -o yaml` before and after).
- Hubble and the Cilium CA use Helm-generated certificates (`hubble.tls.auto.method: helm`), but the templates `lookup` the existing `cilium-ca` and `hubble-server-certs` Secrets and reuse them, so certificates don't rotate on the hand-over. Those Secrets carry `cilium.io/helm-template-non-idempotent: "true"`.
- Values are reset on the first upgrade (`ResetValues`); only the values file counts. The values file is the single source, so this is fine as long as nobody adds `--set` in tofu.
- The OpenTofu release was installed with Helm 3 client-side apply; helm-controller's upgrade follows the previous apply method (`auto`), so it stays client-side.
- A failed Cilium upgrade can cut off the Flux controllers themselves. Recovery is from the workstation (`helm rollback cilium -n kube-system`) or `tofu apply -replace=helm_release.cilium`. Bump Cilium in its own PR and watch `cilium status`.
- `tofu/platform`'s `ignore_changes = all` hides the revision change, so later plans stay empty. Don't taint that resource while Flux owns the release.

### Drift detection

`mode: enabled` corrects `kubectl edit`s with server-side apply. Start with `warn` and read the events (`kubectl events -n kube-system --for helmrelease/cilium`) to find fields the operator mutates, then add `ignore` entries and switch to `enabled`.

### PSA and memory

`kube-system` is exempt in practice (Talos ships it as privileged). Memory: agent 0.3 GB per node in the budget; the chart sets no resources by default (`resources: {}` on agent, operator and cilium-envoy). Set requests and limits in the values file in a separate PR after the hand-over, because a resources change restarts agents.

### Confidence

High for the fields, the adoption path and the CRD policies (source at tag). Medium that the hand-over restarts nothing: verify with a `flux diff`-style dry run (`helm template` with both values and compare) before merging.

### Sources

- https://github.com/fluxcd/helm-controller/blob/v1.7.3/docs/spec/v2/helmreleases.md (OCIRepository reference, Values references, Drift detection, Recommended settings, Controlling the lifecycle of CRDs, Reacting immediately to configuration dependencies)
- https://github.com/fluxcd/website/blob/main/content/en/flux/guides/helmreleases.md (generator plus `nameReference`)
- https://github.com/cilium/cilium/blob/v1.20.6/install/kubernetes/cilium/values.yaml (`rollOutCiliumPods`, `envoy.enabled`, `hubble.tls.auto.method`)
- https://github.com/cilium/cilium/blob/v1.20.6/install/kubernetes/cilium/templates/hubble/tls-helm/server-secret.yaml and `templates/_helpers.tpl` (`cilium.ca.setup` lookup)
- docs/research/phase-7.md, B4


## P3. Flux Operator managing itself, and the Web UI

### Answer

d2-fleet manages the operator from Git with a `ResourceSet` named `flux-operator` in `flux-system` that holds an `OCIRepository` (chart, cosign-verified) and a `HelmRelease` (`releaseName: flux-operator`, `serviceAccountName: flux-operator`, `valuesFrom` a ConfigMap). The ConfigMap is generated from `flux-operator-values.yaml` by `configMapGenerator`, and the same file goes to the bootstrap module as `operator_chart.values_yaml` (d2-fleet `terraform/main.tf`). The ResourceSet wrapper exists for its `dependsOn` on the HelmRelease CRD. On a fresh cluster, the sync applies `flux/clusters/home/` in the same pass that the `FluxInstance` installs the Flux CRDs, so a bare `HelmRelease` there could fail its dry-run on the first sync; the ResourceSet waits for the CRD instead. Recommended now: yes, this is the current reference pattern, and the bootstrap module README describes the hand-off (the Job stops upgrading the operator release once it carries `helm.toolkit.fluxcd.io/name`).

It matters here because of finding 1: `multitenancy.enabled: true` can only be set through operator values.

```yaml
# flux/clusters/home/flux-system/flux-operator-values.yaml (also passed to the bootstrap module)
multitenancy:
  enabled: true
  defaultServiceAccount: flux   # ResourceSets outside flux-operator's namespace run as the tenant's own SA
web:
  enabled: false                # until Authentik (phase 10)
resources:
  requests: { cpu: 50m, memory: 64Mi }
  limits: { memory: 256Mi }     # chart default limit is 1Gi
```

```yaml
# flux/clusters/home/flux-system/flux-operator.yaml (d2-fleet pattern, trimmed)
apiVersion: fluxcd.controlplane.io/v1
kind: ResourceSet
metadata:
  name: flux-operator
  namespace: flux-system
spec:
  dependsOn:
    - apiVersion: apiextensions.k8s.io/v1
      kind: CustomResourceDefinition
      name: helmreleases.helm.toolkit.fluxcd.io
  resources:
    - apiVersion: source.toolkit.fluxcd.io/v1
      kind: OCIRepository
      metadata: { name: flux-operator, namespace: flux-system }
      spec:
        interval: 10m
        url: oci://ghcr.io/controlplaneio-fluxcd/charts/flux-operator
        ref: { tag: "0.65.0" }      # d2-fleet uses semver '*'; the spec pins versions
        verify:
          provider: cosign
          matchOIDCIdentity:
            - issuer: ^https://token\.actions\.githubusercontent\.com$
              subject: ^https://github\.com/controlplaneio-fluxcd/charts/\.github/workflows/release\.yml@refs/tags/v\d+\.\d+\.\d+$
    - apiVersion: helm.toolkit.fluxcd.io/v2
      kind: HelmRelease
      metadata: { name: flux-operator, namespace: flux-system }
      spec:
        interval: 30m
        releaseName: flux-operator
        serviceAccountName: helm-controller
        chartRef: { kind: OCIRepository, name: flux-operator }
        install: { strategy: { name: RetryOnFailure, retryInterval: 3m } }
        upgrade: { force: true, strategy: { name: RetryOnFailure, retryInterval: 3m } }
        valuesFrom:
          - kind: ConfigMap
            name: flux-operator-values
            valuesKey: values.yaml
```

plus a `kustomization.yaml` in that folder with `configMapGenerator` (`disableNameSuffixHash: true`, label `reconcile.fluxcd.io/watch: Enabled`). Adding a `kustomization.yaml` to `flux/clusters/home/flux-system/` means it must list `flux-instance.yaml` too.

With `multitenancy.enabled: true`, ResourceSets in `flux-system` without `serviceAccountName` run as `<defaultServiceAccount>` in `flux-system`. d2-fleet sets `defaultServiceAccount: flux-operator`, so platform ResourceSets keep cluster-admin and tenant-namespace ResourceSets look for a `flux-operator` SA that doesn't exist (fails closed). Either value works; `flux-operator` is simpler (platform ResourceSets need no `serviceAccountName`).

### Web UI (note for later)

- Served by the operator pod on port 9080 (`http-web`), Service `flux-operator` (ClusterIP). Chart value `web.enabled` defaults to `true`.
- Default: no authentication, read-only (no Secrets or ConfigMaps), running as the `flux-operator` SA.
- Auth via chart `web.config` (rendered to a Secret) or `web.configSecretName`: `apiVersion: web.fluxcd.controlplane.io/v1`, `kind: Config`, `spec.authentication.type: Anonymous | OAuth2`; OAuth2 takes `provider: OIDC`, `clientID`, `clientSecret`, `issuerURL`, `scopes`, CEL `impersonation.username/groups`. `spec.baseURL` is required for OAuth2. User actions (`reconcile`, `suspend`, `resume`) are `Impersonated` by default, authorised by Kubernetes RBAC for the impersonated user/groups; predefined ClusterRole `flux-web-admin`.
- Exposure: chart `web.httpRoute.{enabled,parentRefs,hostnames}` creates an HTTPRoute; attach it to the internal Gateway as `flux.int.kristianpedersen.dk`, with Authentik OIDC once phase 10 exists.
- The chart's `flux-operator-web` NetworkPolicy allows 9080 from all namespaces.

### Memory

Operator: request 64Mi, limit 1Gi (chart default). PSA: chart's securityContext passes `restricted`.

### Differs from spec

Spec has the operator managed from Git (decision log) but no file or values for it yet; multitenancy needs to be enabled there (finding 1). The bootstrap call in `tofu/platform/flux.tf` passes no `values_yaml`.

### Confidence

High for fields and the d2-fleet pattern. Medium for the first-sync CRD ordering reasoning (my inference from d2-fleet's `dependsOn`).

### Sources

- https://github.com/controlplaneio-fluxcd/d2-fleet/tree/main/clusters/staging/flux-system
- https://github.com/controlplaneio-fluxcd/d2-fleet/blob/main/terraform/main.tf
- https://github.com/controlplaneio-fluxcd/charts/blob/main/charts/flux-operator/values.yaml
- https://github.com/controlplaneio-fluxcd/charts/tree/main/charts/flux-operator/templates (deployment, aggregate-clusterrole, networkpolicy)
- https://github.com/controlplaneio-fluxcd/flux-operator/blob/v0.65.0/docs/web/web-config-api.md
- https://github.com/controlplaneio-fluxcd/flux-operator/blob/v0.65.0/docs/web/web-user-management.md
- https://github.com/controlplaneio-fluxcd/flux-operator/blob/v0.65.0/docs/web/web-ingress.md
- https://github.com/controlplaneio-fluxcd/flux-operator/blob/v0.65.0/docs/api/v1/resourceset.md ("Role-based access control")
- `tofu/platform/.terraform/modules/flux_operator_bootstrap/README.md` (v0.11.0, hand-off rules)



## P4. Gateway API CRDs and Envoy Gateway

### Answer

Envoy Gateway **v1.10.1**, chart `oci://docker.io/envoyproxy/gateway-helm` version `v1.10.1`, namespace `envoy-gateway-system`. The chart bundles Gateway API **v1.6.1 experimental channel** CRDs plus Envoy Gateway's own CRDs in a `crds` subchart (enabled by `crds.enabled`, default `true`). They sit in the subchart's `crds/` directory, so plain Helm installs them once and never upgrades them. The subchart also ships the Gateway API `safe-upgrades.gateway.networking.k8s.io` ValidatingAdmissionPolicy as a template.

Two workable CRD set-ups:

- **A (simplest).** One HelmRelease for `gateway-helm` with `install.crds: CreateReplace` and `upgrade.crds: CreateReplace`. helm-controller then replaces the CRDs on every upgrade. You get the experimental channel (TCPRoute, TLSRoute, UDPRoute, XBackendTrafficPolicy, XMesh and the rest), which is what Envoy Gateway tests against.
- **B.** A separate HelmRelease for `gateway-crds-helm` (CRDs as templates, so Helm upgrades them) with `crds.gatewayAPI.enabled: true`, `crds.gatewayAPI.channel: standard` or `experimental`, and `crds.envoyGateway.enabled: true`. Then `gateway-helm` with `crds.enabled: false`, which also drops the safe-upgrade VAP. Upstream warns that big CRDs as templates hit a Helm limit; that limit is the client-side `last-applied-configuration` annotation. helm-controller v1.7 uses server-side apply for new releases, so it should work, but this is untested (medium confidence). Upstream's own instructions for this chart use `helm template | kubectl apply --server-side`.

Recommendation: A. It's one release, and Envoy Gateway is the only Gateway API consumer.

Cilium: `gatewayAPI.enabled` defaults to `false` in 1.20.6 and the values file doesn't set it, so Cilium registers no GatewayClass controller and won't touch Gateways. No conflict. Keep it off. The `cilium-envoy` DaemonSet is Cilium's L7 proxy, unrelated to Gateway API.

### Envoy Gateway resources

- `GatewayClass` (one): `controllerName: gateway.envoyproxy.io/gatewayclass-controller`, `parametersRef` to a shared `EnvoyProxy` (resources, node pinning, access logs).
- `EnvoyProxy` (`gateway.envoyproxy.io/v1alpha1`) per Gateway, referenced from `Gateway.spec.infrastructure.parametersRef` (same namespace as the Gateway), with `mergeType: StrategicMerge` so it only adds the Service annotation on top of the GatewayClass one. Without `mergeType`, a Gateway-level EnvoyProxy replaces the GatewayClass one entirely. Hierarchy: EnvoyGateway defaults < GatewayClass < Gateway.
- Fields used: `spec.provider.type: Kubernetes`, `spec.provider.kubernetes.envoyService.{annotations, externalTrafficPolicy, type}`, `envoyDeployment.{replicas, pod.nodeSelector, container.resources}`, `shutdownManager.resources` (under `envoyDeployment`), `spec.telemetry.accessLog` (JSON to stdout for CrowdSec, P11).
- The Gateway's own `spec.addresses` becomes `Service.spec.externalIPs`; don't use it with LB-IPAM.
- Proxy pods are created in the controller namespace (`envoy-gateway-system`) by default, whatever namespace the Gateway is in.

### Example

```yaml
apiVersion: gateway.envoyproxy.io/v1alpha1
kind: EnvoyProxy
metadata: {name: shared, namespace: envoy-gateway-system}
spec:
  provider:
    type: Kubernetes
    kubernetes:
      envoyDeployment:
        replicas: 1
        pod:
          nodeSelector: {kubernetes.io/hostname: talos-w-1}   # same node as the L2 lease
        container:
          resources:
            requests: {cpu: 50m, memory: 96Mi}
            limits: {memory: 192Mi}          # Envoy's overload manager caps heap at 80 % of the limit
      shutdownManager:
        resources:
          requests: {cpu: 5m, memory: 16Mi}
          limits: {memory: 32Mi}
      envoyService:
        type: LoadBalancer
        externalTrafficPolicy: Local         # preserves client IP; needs pinning above
  telemetry:
    accessLog:
      settings:
        - format: {type: JSON}
          sinks: [{type: File, file: {path: /dev/stdout}}]
---
apiVersion: gateway.networking.k8s.io/v1
kind: GatewayClass
metadata: {name: envoy}
spec:
  controllerName: gateway.envoyproxy.io/gatewayclass-controller
  parametersRef:
    group: gateway.envoyproxy.io
    kind: EnvoyProxy
    name: shared
    namespace: envoy-gateway-system
---
apiVersion: gateway.envoyproxy.io/v1alpha1
kind: EnvoyProxy
metadata: {name: public, namespace: envoy-gateway-system}
spec:
  mergeType: StrategicMerge
  provider:
    type: Kubernetes
    kubernetes:
      envoyService:
        annotations: {lbipam.cilium.io/ips: "10.30.0.200"}
---
apiVersion: gateway.networking.k8s.io/v1
kind: Gateway
metadata: {name: public, namespace: envoy-gateway-system}
spec:
  gatewayClassName: envoy
  infrastructure:
    parametersRef: {group: gateway.envoyproxy.io, kind: EnvoyProxy, name: public}
  listeners:
    - name: http                     # only for the HTTPS redirect route
      protocol: HTTP
      port: 80
      allowedRoutes:
        namespaces: {from: Same}
    - name: https
      protocol: HTTPS
      port: 443
      hostname: "*.kristianpedersen.dk"
      tls:
        mode: Terminate
        certificateRefs: [{kind: Secret, name: wildcard-public-tls}]  # same namespace: no ReferenceGrant
      allowedRoutes:
        kinds: [{kind: HTTPRoute}]
        namespaces:
          from: Selector
          selector:
            matchLabels: {homelab/gateway-public: "true"}
```

The internal Gateway is the same with `name: internal`, `10.30.0.201`, `hostname: "*.int.kristianpedersen.dk"`, its own certificate and the label `homelab/gateway-internal: "true"`. A listener hostname `*.kristianpedersen.dk` matches exactly one label, so `x.int.kristianpedersen.dk` can't attach to the public listener even from a labelled namespace. That's a second guard behind the label. Use `kubernetes.io/metadata.name` in `matchExpressions` if a platform namespace (Authentik, Immich) needs to be named explicitly. Each Gateway listens on container ports 10080 and 10443 (Envoy Gateway remaps privileged ports), so the proxies need no `NET_BIND_SERVICE`.

The HTTP-to-HTTPS redirect is an HTTPRoute in `envoy-gateway-system` attached to the `http` listener with a `RequestRedirect` filter (`scheme: https`, `statusCode: 301`).

### Client IP

The node-1 DNAT without SNAT delivers packets with the real source to the LB IP on `talos-w-1`. With `externalTrafficPolicy: Local` and the proxy on that node, Cilium's kube-proxy replacement forwards without SNAT and Envoy sees the client address as the downstream remote address. No `ClientTrafficPolicy.clientIPDetection` is needed, because no proxy sits in front. `Cluster` would also keep the IP while the only backend is local, but SNATs as soon as a backend lands on another node. When node 2 arrives, keep both the L2 policy and the proxies pinned to `talos-w-1` (spec section 12 already says so).

### Long uploads and timeouts

- `ClientTrafficPolicy` (targets a Gateway, optionally one listener with `sectionName`; must live in the Gateway's namespace, so the platform owns it): `spec.timeout.http.requestReceivedTimeout` (off by default), `idleTimeout` (default 1 h), `streamIdleTimeout` (default 5 min; raise it for slow mobile uploads, for example `30m`), `spec.connection.bufferLimit` (per-connection buffer, not a body cap), `spec.headers`, `spec.clientIPDetection`.
- `BackendTrafficPolicy` (targets an HTTPRoute in the same namespace, so the app namespace owns it): `spec.timeout.http.requestTimeout`, `connectionIdleTimeout`, `maxConnectionDuration`, `maxStreamDuration`, `streamIdleTimeout`; `spec.timeout.tcp.connectTimeout`.
- Gateway API itself: `HTTPRoute.spec.rules[].timeouts.request` and `backendRequest` (standard channel).
- Body size: Envoy streams request bodies and enforces no body limit unless a buffering filter runs (ext_authz with request body, Lua or Wasm that buffers, `requestBuffer`). Keep Immich's route free of body-buffering filters; that matters for CrowdSec's ext_authz (P11), which should not forward the body.

For Immich: `timeouts.request: 0s` or `15m` on the upload rule, plus a BTP `streamIdleTimeout: 15m`, plus a CTP on the public listener with `streamIdleTimeout: 15m`. The spec's "admission policy caps timeouts" then constrains BTP and route timeouts in tenant namespaces (P12).

### PSA

The controller, certgen Job and proxies all run with `runAsNonRoot` (UID 65532), `allowPrivilegeEscalation: false`, `capabilities.drop: [ALL]` and `seccompProfile: RuntimeDefault`. The proxy builds its security context from that secure default and only applies safe overrides. `envoy-gateway-system` can be labelled `pod-security.kubernetes.io/enforce: restricted`. Talos's baseline default already admits them.

### Memory defaults and suggested values

| Pod | Upstream default | Suggested |
|---|---|---|
| envoy-gateway controller | requests 100m/256Mi, limit 1024Mi | requests 50m/128Mi, limit 256Mi (`deployment.envoyGateway.resources`) |
| Envoy proxy (each of 2) | requests 100m/512Mi, no limit | requests 50m/96Mi, limit 192Mi |
| shutdown-manager (each of 2) | requests 10m/32Mi | 16Mi/32Mi |
| certgen Job | none | runs once |

That's about 0.5 GiB of limits for both Gateways, still above the 0.3 GB in section 3. Measure under an Immich upload before lowering it.

### HelmRelease sketch

```yaml
apiVersion: source.toolkit.fluxcd.io/v1
kind: OCIRepository
metadata: {name: envoy-gateway, namespace: envoy-gateway-system}
spec:
  interval: 12h
  url: oci://docker.io/envoyproxy/gateway-helm
  ref: {tag: v1.10.1}
  layerSelector: {mediaType: application/vnd.cncf.helm.chart.content.v1.tar+gzip, operation: copy}
---
apiVersion: helm.toolkit.fluxcd.io/v2
kind: HelmRelease
metadata: {name: envoy-gateway, namespace: envoy-gateway-system}
spec:
  interval: 30m
  releaseName: envoy-gateway
  chartRef: {kind: OCIRepository, name: envoy-gateway}
  install: {crds: CreateReplace}
  upgrade: {crds: CreateReplace}
  values:
    deployment:
      envoyGateway:
        resources:
          requests: {cpu: 50m, memory: 128Mi}
          limits: {memory: 256Mi}
```

The `envoy-gateway-system` Namespace with its PSA label comes from Flux (the chart's `createNamespace` defaults to `false`). The GatewayClass, EnvoyProxies and Gateways go in `infra-configs`, after the CRDs exist.

### Confidence

High: versions, chart layout, bundled channel, the CRD policy behaviour, the `externalIPs` mapping, the default `Local`, the security context and default resources (all read from source at v1.10.1). Medium: `gateway-crds-helm` through helm-controller (untested), and that a StrategicMerge Gateway-level EnvoyProxy merges the Service annotations as expected (documented field, not tried).

### Sources

- https://github.com/envoyproxy/gateway/releases/tag/v1.10.1
- https://github.com/envoyproxy/gateway/blob/v1.10.1/charts/gateway-helm/README.md, `Chart.yaml`, `charts/crds/`
- https://github.com/envoyproxy/gateway/blob/v1.10.1/charts/gateway-crds-helm/README.md and `values.yaml`
- https://github.com/envoyproxy/gateway/blob/v1.10.1/tools/make/kube.mk and `go.mod` (Gateway API v1.6.1)
- https://github.com/envoyproxy/gateway/blob/v1.10.1/site/content/en/news/releases/matrix.md
- https://github.com/envoyproxy/gateway/blob/v1.10.1/site/content/en/latest/tasks/operations/customize-envoyproxy.md
- https://github.com/envoyproxy/gateway/blob/v1.10.1/api/v1alpha1/envoyproxy_types.go (`MergeType`, `MergeGateways`)
- https://github.com/envoyproxy/gateway/blob/v1.10.1/api/v1alpha1/shared_types.go (default resources, `ExternalTrafficPolicy` default `Local`)
- https://github.com/envoyproxy/gateway/blob/v1.10.1/api/v1alpha1/timeout_types.go, `clienttrafficpolicy_types.go`, `connection_types.go`
- https://github.com/envoyproxy/gateway/blob/v1.10.1/internal/infrastructure/kubernetes/proxy/resource.go and `resource_provider.go` (security context, `ExternalIPs`)
- https://github.com/envoyproxy/gateway/blob/v1.10.1/internal/infrastructure/kubernetes/resource/resource.go (`DefaultSecurityContext`)
- https://github.com/cilium/cilium/blob/v1.20.6/install/kubernetes/cilium/values.yaml (`gatewayAPI.enabled: false`)


## P5. cert-manager

### Answer
Install chart `cert-manager` v1.22.0 from `oci://quay.io/jetstack/charts/cert-manager` with `crds.enabled: true` and `crds.keep: true`. One ClusterIssuer per ACME environment (staging, production) with a Cloudflare DNS-01 solver whose `apiTokenSecretRef` points at the Secret `tofu/platform` writes into `cert-manager`. Two `Certificate` objects, `*.kristianpedersen.dk` and `*.int.kristianpedersen.dk`, created in the **same namespace as the Gateways**, so listeners reference them without a ReferenceGrant. The gateway-shim (`config.gatewayAPI.enabled`) is only for certificates derived from Gateway annotations; skip it.

### Chart values

```yaml
crds:
  enabled: true   # CRDs are rendered as templates, so they upgrade with the chart
  keep: true      # default; "helm.sh/resource-policy: keep" so an uninstall doesn't delete every Certificate
# replicaCount, webhook.replicaCount, cainjector.replicaCount default to 1
resources:            { requests: { cpu: 10m, memory: 64Mi }, limits: { memory: 128Mi } }
webhook:
  resources:          { requests: { cpu: 10m, memory: 32Mi }, limits: { memory: 64Mi } }
cainjector:
  resources:          { requests: { cpu: 10m, memory: 64Mi }, limits: { memory: 128Mi } }
# Optional: startupapicheck is a post-install Helm hook Job; Flux's own health checks cover it.
startupapicheck:
  enabled: false
```

The legacy `installCRDs` value still exists but is deprecated. If Gateway API support is ever enabled, the Gateway API CRDs must exist before cert-manager starts, or cert-manager must be restarted ("some of the cert-manager components only perform the Gateway API check on startup").

### Kinds and fields

```yaml
apiVersion: cert-manager.io/v1
kind: ClusterIssuer
metadata:
  name: letsencrypt-staging        # and letsencrypt-production with the prod server
spec:
  acme:
    server: https://acme-staging-v02.api.letsencrypt.org/directory
    # production: https://acme-v02.api.letsencrypt.org/directory
    email: <in SOPS or omit>        # optional; ACME accounts work without it
    privateKeySecretRef:
      name: letsencrypt-staging-account
    solvers:
      - dns01:
          cloudflare:
            apiTokenSecretRef:
              name: cloudflare-api-token   # written by tofu/platform in namespace cert-manager
              key: api-token
        selector:
          dnsZones: [kristianpedersen.dk]
---
apiVersion: cert-manager.io/v1
kind: Certificate
metadata:
  name: wildcard-public
  namespace: envoy-gateway-system   # the Gateways' namespace
spec:
  secretName: wildcard-public-tls
  issuerRef: { kind: ClusterIssuer, name: letsencrypt-production }
  dnsNames: [kristianpedersen.dk, "*.kristianpedersen.dk"]
  privateKey: { algorithm: ECDSA, size: 256, rotationPolicy: Always }  # 1.22's ECDSA default is P-384; pin it
---
apiVersion: cert-manager.io/v1
kind: Certificate
metadata:
  name: wildcard-internal
  namespace: envoy-gateway-system
spec:
  secretName: wildcard-internal-tls
  issuerRef: { kind: ClusterIssuer, name: letsencrypt-production }
  dnsNames: ["*.int.kristianpedersen.dk"]
```

- A ClusterIssuer reads Secrets from the "cluster resource namespace", which defaults to cert-manager's own namespace. That matches the plan for the token (decision log, "Secrets from edge").
- Gateway listener: `tls.certificateRefs: [{ kind: Secret, name: wildcard-public-tls }]`. If the Certificate (and so the Secret) lived in another namespace, the Secret's namespace would need a `ReferenceGrant` from `gateway.networking.k8s.io/Gateway` to `""/Secret`. Keeping it next to the Gateway avoids that.
- `*.int.kristianpedersen.dk` is a separate wildcard level; `*.kristianpedersen.dk` does not cover it. DNS-01 works with the same token because the TXT record lives in the same zone (`_acme-challenge.int.kristianpedersen.dk`).
- Use the staging issuer first. Let's Encrypt allows 5 certificates per exact identifier set per week; a loop on production burns that quickly.
- 1.22: ECDSA certificates without `spec.usages` now request only `digital signature`; Envoy is fine with that. A DNS-01 solver can set `nameservers` (new) if propagation checks against the in-cluster resolver are slow; set `--dns01-recursive-nameservers-only` or per-solver `nameservers: ["1.1.1.1:53"]` if checks hang.

### Pod Security
All three Deployments set `runAsNonRoot`, `seccompProfile: RuntimeDefault`, `allowPrivilegeEscalation: false`, drop ALL. The namespace can be `restricted`.

### Memory defaults
`resources: {}` for controller, webhook, cainjector and startupapicheck (no requests or limits). Observed idle: controller 30–60 MiB, cainjector 30–50 MiB, webhook 15–25 MiB.

### Differs from spec
- Token permission (see list above).
- No gateway-shim needed; spec doesn't mention it either way.

### Confidence
High for chart, CRD values, issuer fields, ReferenceGrant rule, and the zone lookup needing Zone Read (read from source). Medium for whether Cloudflare's `DNS Write`-only account token can list the zone (the source error text and docs both say it needs Zone Read).

### Sources
- https://github.com/cert-manager/cert-manager/releases/tag/v1.22.0
- https://github.com/cert-manager/cert-manager/blob/v1.22.0/deploy/charts/cert-manager/values.yaml
- https://cert-manager.io/docs/installation/helm/
- https://cert-manager.io/docs/usage/gateway/
- https://cert-manager.io/docs/configuration/acme/dns01/cloudflare/
- https://github.com/cert-manager/cert-manager/blob/v1.22.0/pkg/issuer/acme/dns/cloudflare/cloudflare.go (lines 131–168: `GET /zones?name=`, "Zone.read rights")
- https://gateway-api.sigs.k8s.io/api-types/referencegrant/



## P6. Cilium LB-IPAM and L2 announcements

### Answer

Unchanged from spike 1 and confirmed at v1.20.6: `CiliumLoadBalancerIPPool` is `cilium.io/v2`, and `CiliumL2AnnouncementPolicy` is still `cilium.io/v2alpha1` (its CRD sits in the `v2alpha1` folder). `l2announcements.enabled: true` is already in the values file. `externalIPs.enabled` stays off: Envoy Gateway won't use external IPs if Gateways set no `spec.addresses`.

### Fields

- Pool: `spec.blocks[]` with `cidr` or `start`/`stop`; `spec.serviceSelector` (label selector; supports the special keys `io.kubernetes.service.namespace` and `io.kubernetes.service.name`); `spec.allowFirstLastIPs` (`Yes`/`No`, only matters for CIDRs); `spec.disabled`.
- Service annotations: `lbipam.cilium.io/ips` (comma-separated; the pool selector still applies), `lbipam.cilium.io/sharing-key`, `lbipam.cilium.io/sharing-cross-namespace`.
- L2 policy: `spec.serviceSelector`, `spec.nodeSelector`, `spec.interfaces` (Go regexes; all interfaces if omitted), `spec.externalIPs`, `spec.loadBalancerIPs`. A Service is only announced if `loadBalancerClass` is unset or `io.cilium/l2-announcer`.
- Limitations from the docs: one node answers ARP for each IP (no balancing), and L2 is "incompatible with `externalTrafficPolicy: Local`" unless the announcing node has the endpoint (see P4).

### Example

```yaml
apiVersion: cilium.io/v2
kind: CiliumLoadBalancerIPPool
metadata: {name: lab}
spec:
  blocks:
    - start: 10.30.0.200
      stop: 10.30.0.220
  serviceSelector:
    matchLabels:
      io.kubernetes.service.namespace: envoy-gateway-system   # tenants can't take pool IPs
---
apiVersion: cilium.io/v2alpha1
kind: CiliumL2AnnouncementPolicy
metadata: {name: lab}
spec:
  nodeSelector:
    matchLabels: {kubernetes.io/hostname: talos-w-1}   # only node on node-1's labbr0 behind the DNAT
  interfaces: ["^enp5s0$"]
  loadBalancerIPs: true
  externalIPs: false
```

If another platform namespace needs an LB IP later (none planned), switch the selector to `matchExpressions` with `operator: In`. Pinning the L2 policy by hostname rather than by "not control plane" keeps a future `talos-w-2` on node-2's 10.30.1.0/24 from winning the lease for an IP that only node-1's DNAT reaches. Add `services.loadbalancers: "0"` and `services.nodeports: "0"` to every tenant `ResourceQuota` as a second guard.

### PSA and memory

No pods; these are agent and operator features. Lease renewals cost API calls (the values file already raises `k8sClientRateLimit` as the docs advise).

### Differs from spec

- The pool needs a `serviceSelector` by namespace (security note in the Cilium docs); the spec has none.
- The L2 policy should select `talos-w-1` by hostname, not "workers".

### Confidence

High (docs and CRDs at v1.20.6, plus spike 1).

### Sources

- https://github.com/cilium/cilium/blob/v1.20.6/Documentation/network/lb-ipam.rst ("Security considerations", "Requesting IPs", service selectors)
- https://github.com/cilium/cilium/blob/v1.20.6/Documentation/network/l2-announcements.rst ("Limitations", "Policies", troubleshooting note on `Local`)
- https://github.com/cilium/cilium/tree/v1.20.6/pkg/k8s/apis/cilium.io/client/crds/v2alpha1
- spec section 13, spike 1


## P7. Longhorn on Talos 1.14

### Answer
Longhorn v1.13.1 is still current (requires Kubernetes ≥ 1.34; the cluster runs 1.37). Install chart `longhorn` 1.13.1 from `https://charts.longhorn.io` into `longhorn-system`, with the namespace labelled `pod-security.kubernetes.io/enforce: privileged` (created by Flux before the HelmRelease). Data path `/var/mnt/longhorn`, 1 replica, every multi-replica component scaled to 1, UI exposed through the chart's `httproute` on the internal Gateway.

Scheduling on the worker only needs no selector today: `talos-cp-1` keeps the default `node-role.kubernetes.io/control-plane:NoSchedule` taint, and Longhorn's DaemonSets have `tolerations: []` by default. Longhorn's system-managed DaemonSets (CSI plugin, engine image, instance manager) follow `defaultSettings.taintToleration`, which is empty, so they also stay off the control plane. A `nodeSelector` is only worth adding if the taint is ever removed.

### Values

```yaml
defaultSettings:
  defaultDataPath: /var/mnt/longhorn
  defaultReplicaCount: '{"v1":"1"}'   # UI-created volumes; string form since 1.10 (a plain "1" is also accepted)
  # optional: stop Longhorn from reserving 30 % of the disk for the OS on a dedicated disk
  storageReservedPercentageForDefaultDisk: 0
persistence:
  defaultClass: true                  # default StorageClass "longhorn"
  defaultClassReplicaCount: 1         # raise to 2 with node 2
  reclaimPolicy: Delete               # chart default; Retain is safer for the photo library PVC
csi:
  attacherReplicaCount: 1
  provisionerReplicaCount: 1
  resizerReplicaCount: 1
  snapshotterReplicaCount: 1
longhornUI:
  replicas: 1
longhornGlobalManager:
  replicas: 1                         # new in 1.13, default 3
httproute:
  enabled: true
  parentRefs:
    - name: internal
      namespace: envoy-gateway-system
      sectionName: https
  hostnames: [longhorn.int.kristianpedersen.dk]
```

- The default StorageClass is not a Helm object: the chart writes a `longhorn-storageclass` ConfigMap and longhorn-manager creates the StorageClass from it. Raising `defaultClassReplicaCount` later updates it through the ConfigMap. If the owner wants the StorageClass in `infra-configs` as the spec says, set `persistence.createStorageClass: false` and write it there (`provisioner: driver.longhorn.io`, `parameters.numberOfReplicas: "1"`, `staleReplicaTimeout: "30"`, `allowVolumeExpansion: true`, the `storageclass.kubernetes.io/is-default-class: "true"` annotation). Pick one owner.
- The Longhorn UI has no authentication; it must only attach to the internal Gateway. Longhorn's HTTPRoute lives in `longhorn-system`, so that namespace needs the "internal" listener label (P4/P12).
- Longhorn sets `guaranteedInstanceManagerCPU` to 12 % of node CPU by default (about 480m on 4 vCPU) as a CPU *request*. That's CPU, not memory, but it counts against schedulable CPU.
- `longhornManager.updateStrategy.rollingUpdate.maxUnavailable: "100%"` is the default: an upgrade restarts every manager at once, which is expected on one node.
- `networkPolicies` (Longhorn's own) stay off by default; a default-deny `CiliumClusterwideNetworkPolicy` must exempt `longhorn-system` or allow its internal traffic (instance-manager, CSI, webhook on 9502/9503).
- `preUpgradeChecker.jobEnabled` (default true) runs as a Helm pre-upgrade hook; Flux runs Helm hooks, so it can stay on.

### Talos 1.14 specifics (from phase 7 research, still valid)
- Extensions `iscsi-tools` and `util-linux-tools` are in the schematic.
- No kubelet `extraMounts`; Talos 1.14 bind-mounts `/var/mnt` into the kubelet.
- `longhorn-system` needs `enforce: privileged`, since Talos enforces `baseline`.
- User volumes mount `noexec`; Longhorn V1 keeps engine binaries on `/var/lib/longhorn` (EPHEMERAL), which Talos 1.14 CI runs. Issue longhorn/longhorn#14097 (moving `/var/lib/longhorn`) is still open and doesn't affect the default layout.
- 1.13.0 fixed "Misconfigured and deleted Talos node causes Driver Deployer to constantly restart" (#12159). The Talos SPDK issue (#12709) concerns the V2 engine only; stay on V1.

### Pod Security
`privileged` on `longhorn-system` (manager and instance-manager are privileged, with host mounts).

### Memory defaults
All `resources: ~` (none set) for manager, global manager, driver, UI; instance-manager has a CPU request only. Observed idle for a one-node V1 install (estimate, measure after install):

| Pod | Count after trimming | Idle memory each |
|---|---|---|
| longhorn-manager (DaemonSet) | 1 | 120–200 MiB |
| longhorn-global-manager | 1 | 40–80 MiB |
| instance-manager | 1 | 50–100 MiB, plus per attached volume |
| longhorn-csi-plugin (DaemonSet, 3 containers) | 1 | 30–50 MiB |
| csi-attacher / provisioner / resizer / snapshotter | 1 each | 15–30 MiB each |
| engine-image (DaemonSet) | 1 | ~10 MiB |
| longhorn-driver-deployer | 1 | ~15 MiB |
| longhorn-ui | 1 | ~10 MiB |

Total about 350–550 MiB idle with a few volumes, inside the spec's 0.7 GB line. Untrimmed (3+2+12 extra pods) adds roughly 200–300 MiB. Don't set hard memory limits on the manager or instance-manager: an OOM kill of instance-manager detaches every volume.

### Differs from spec
- Global manager, UI and CSI sidecar replica counts must be lowered (new in 1.13 for the global manager).
- Spec lists the StorageClass under `infra/configs`; the chart creates it by default. Choose one owner.

### Confidence
High for values names and defaults (chart at v1.13.1), the K8s ≥ 1.34 requirement and the global-manager default. Medium for scheduling without a selector (follows from the taint and empty tolerations). Low for the memory table (experience, not measured here).

### Sources
- https://github.com/longhorn/longhorn/releases/tag/v1.13.1
- https://github.com/longhorn/longhorn/releases/tag/v1.13.0 (Kubernetes v1.34 minimum, global manager, #12159, #12709)
- https://github.com/longhorn/longhorn/blob/v1.13.1/chart/values.yaml
- https://longhorn.io/docs/1.13.1/advanced-resources/os-distro-specific/talos-linux-support/
- https://github.com/longhorn/longhorn/issues/14097
- docs/research/phase-7.md, B1 (Talos mounts and PSA)



## P8. snapshot-controller and the Longhorn VolumeSnapshotClass

### Answer
Talos and Longhorn ship neither the snapshot CRDs nor the snapshot-controller ("It is the responsibility of the Kubernetes distribution", Longhorn docs). Install them at the version matching Longhorn's bundled `csi-snapshotter` (v8.7.1). The simplest GitOps way is the Piraeus chart `snapshot-controller` 5.4.1 (appVersion v8.7.1), which installs the CRDs as templates (`installCRDs: true`, so they upgrade) and the controller. The alternative is a Flux Kustomization over `github.com/kubernetes-csi/external-snapshotter` at tag `v8.7.1` (`client/config/crd` and `deploy/kubernetes/snapshot-controller`), which is what Longhorn's docs describe.

For VolSync, the VolumeSnapshotClass must set `parameters.type: snap` (an in-cluster Longhorn snapshot). With no type, Longhorn creates a backup to a backup target (`bak`), which isn't configured here.

### Example

```yaml
# HelmRelease values for snapshot-controller (namespace kube-system)
controller:
  replicaCount: 1
  resources: { requests: { cpu: 10m, memory: 24Mi }, limits: { memory: 64Mi } }
webhook:
  enabled: false   # default; only for clusters with old v1beta1 VolumeGroupSnapshots
---
apiVersion: snapshot.storage.k8s.io/v1
kind: VolumeSnapshotClass
metadata:
  name: longhorn-snapshot
  annotations:
    snapshot.storage.kubernetes.io/is-default-class: "true"   # VolSync uses the default when volumeSnapshotClassName is omitted
driver: driver.longhorn.io
deletionPolicy: Delete
parameters:
  type: snap
```

- `type: snap` snapshots live on the same Longhorn disk. VolSync deletes its snapshot after each run (`copyMethod: Snapshot`), so they don't accumulate, but the temporary PVC restored from the snapshot needs space while the mover runs.
- Longhorn also accepts `type: bak` (backup to the Longhorn backup target) and `type: bi` (backing image). Not needed: off-site copies come from restic.
- Longhorn 1.13 adds CSI VolumeGroupSnapshot support, disabled by default. Not needed.

### Pod Security
The controller runs as non-root with drop ALL and read-only root FS. Put it in `kube-system` (Talos exempts `kube-system` from Pod Security).

### Memory defaults
`resources: {}`. Observed 15–30 MiB.

### Differs from spec
- `type: snap` must be explicit (Longhorn's own docs example omits it and would create backups).

### Confidence
High (Longhorn manager source at v1.13.1: `case "", csiSnapshotTypeLonghornBackup`; chart and docs at tags).

### Sources
- https://github.com/longhorn/website/blob/master/content/docs/1.13.1/snapshots-and-backups/csi-snapshot-support/enable-csi-snapshot-support.md
- https://github.com/longhorn/website/blob/master/content/docs/1.13.1/snapshots-and-backups/csi-snapshot-support/csi-volume-snapshot-associated-with-longhorn-snapshot.md
- https://github.com/longhorn/longhorn-manager/blob/v1.13.1/csi/controller_server.go (CreateSnapshot: empty type is a backup)
- https://github.com/kubernetes-csi/external-snapshotter/releases/tag/v8.7.1
- https://github.com/piraeusdatastore/helm-charts/tree/snapshot-controller-5.4.1/charts/snapshot-controller



## P9. VolSync

### Answer
Chart `volsync` 0.17.0 (app v0.17.0, restic v0.19.1) from `https://backube.github.io/helm-charts/`, namespace `volsync-system`. `manageCRDs: true` (default) installs the CRDs. Phase 8 only installs the operator; the ReplicationSource and Secret come with Immich in phase 11.

### Operator values

```yaml
manageCRDs: true
resources:
  requests: { cpu: 10m, memory: 64Mi }
  limits:   { memory: 256Mi }   # chart default limit is 1Gi
```

### ReplicationSource (phase 11)

```yaml
apiVersion: volsync.backube/v1alpha1
kind: ReplicationSource
metadata:
  name: immich-library
  namespace: immich
spec:
  sourcePVC: immich-library
  trigger:
    schedule: "0 3 * * *"
  restic:
    repository: immich-restic        # Secret in the same namespace
    copyMethod: Snapshot             # Clone | Direct | Snapshot
    volumeSnapshotClassName: longhorn-snapshot
    storageClassName: longhorn       # for the temporary PVC restored from the snapshot
    cacheCapacity: 2Gi               # restic metadata cache PVC, default 1Gi
    pruneIntervalDays: 14
    retain:
      daily: 7
      weekly: 4
      monthly: 6
      # hourly, yearly, within (e.g. "3d"; --keep-within) also exist
    moverSecurityContext:            # PodSecurityContext for the mover pod
      runAsUser: 1000
      runAsGroup: 1000
      fsGroup: 1000
      runAsNonRoot: true
      seccompProfile: { type: RuntimeDefault }
    moverResources:
      requests: { memory: 128Mi }
      limits:   { memory: 1Gi }
```

### restic Secret for UpCloud

```yaml
apiVersion: v1
kind: Secret
metadata:
  name: immich-restic
  namespace: immich
stringData:
  RESTIC_REPOSITORY: s3:https://592ra.upcloudobjects.com/immich-restic/immich-library
  RESTIC_PASSWORD: <SOPS>
  AWS_ACCESS_KEY_ID: <from tofu/edge, written by tofu/platform>
  AWS_SECRET_ACCESS_KEY: <same>
  AWS_DEFAULT_REGION: europe-2   # optional; restic otherwise asks the bucket for its location
```

- Key names are restic's environment variables. A sub-path under the bucket is allowed and must be unique per PVC. The repository is initialised on the first run.
- Path style: restic's S3 backend (minio-go) uses `bucket-lookup=auto`, which picks path style for endpoints that aren't AWS or a known virtual-host provider, so `upcloudobjects.com` gets path style without extra settings. restic's `-o s3.bucket-lookup=path` would force it, but VolSync has no field for extra restic options. Medium confidence; verify with the first backup.
- The spec keeps the restic password in SOPS under `flux/apps/immich/` and the keys from `tofu/platform`. Both end up in one Secret only if one tool writes it; otherwise VolSync needs everything in the one Secret named by `repository`. Decide who writes `immich-restic` (the spec says `tofu/platform` writes "the `immich-restic` key"): either `tofu/platform` writes all four keys (password then lives in `secrets/ci.sops.yaml`), or Flux writes the Secret from SOPS with the S3 keys copied in by hand. Raise with the owner in phase 11.

### Pod Security
- Operator: runs non-root with drop ALL (chart `securityContext`); `restricted` is fine for `volsync-system`.
- Movers run in the app's namespace. Unprivileged by default: container drops ALL, `readOnlyRootFilesystem`, no privilege escalation; add `moverSecurityContext` with `runAsNonRoot` and `seccompProfile` to pass `restricted`.
- With `volsync.backube/privileged-movers: "true"` on the namespace, the mover adds CHOWN, DAC_OVERRIDE, FOWNER (and SETGID/SETUID-type capabilities) and runs as UID 0. Allowed under `baseline`, rejected under `restricted`. Needed when files have mixed owners, which is likely for Immich's library.

### Memory defaults
Operator: requests 64Mi / limits 1Gi (chart default), observed ~40–60 MiB. Mover pods: no default resources; restic uses roughly 100–500 MiB depending on repository size and file count, only during the nightly run.

### Differs from spec
- The ownership of the `immich-restic` Secret's keys (above).
- Privileged movers likely needed for the library.

### Confidence
High for chart, CRD fields, Secret format and mover security model (docs and source at v0.17.0). Medium for path-style auto-detection against UpCloud.

### Sources
- https://github.com/backube/volsync/releases/tag/v0.17.0
- https://github.com/backube/volsync/blob/v0.17.0/helm/volsync/values.yaml
- https://github.com/backube/volsync/blob/v0.17.0/docs/usage/restic/index.rst
- https://github.com/backube/volsync/blob/v0.17.0/docs/usage/inc_src_opts.rst
- https://github.com/backube/volsync/blob/v0.17.0/docs/usage/permissionmodel.rst
- https://github.com/backube/volsync/blob/v0.17.0/internal/controller/mover/restic/mover.go (lines 451–568)
- https://github.com/backube/volsync/blob/v0.17.0/docs/installation/index.rst



## P10. CloudNativePG and the Barman Cloud plugin

### Answer
- Operator: chart `cloudnative-pg` 0.30.0 (operator v1.31.0) from `oci://ghcr.io/cloudnative-pg/charts/cloudnative-pg` (cosign-signed by the charts repo workflow) or `https://cloudnative-pg.github.io/charts`. Namespace `cnpg-system`. `crds.create: true` (default).
- Plugin: chart `plugin-barman-cloud` 0.9.0 (plugin v0.16.0) from the same repo, **in `cnpg-system`** (the plugin must share the operator's namespace). It needs cert-manager ready first: the chart creates a self-signed `Issuer` and client and server `Certificate`s (`certificate.createIssuer`, `createClientCertificate`, `createServerCertificate`, all `true`). The plugin requires CloudNativePG ≥ 1.30. A manifest install (`kubectl apply -f …/manifest.yaml` from the plugin release) also exists; the chart is the documented default.
- Flux ordering: the plugin HelmRelease `dependsOn` cert-manager and cloudnative-pg. If cert-manager lives in `infra-controllers` with them, use HelmRelease `dependsOn` inside the same Kustomization.

### ObjectStore for UpCloud (phase 9/11)

```yaml
apiVersion: barmancloud.cnpg.io/v1
kind: ObjectStore
metadata:
  name: pg-backups
  namespace: immich                       # same namespace as the Cluster and the credentials Secret
spec:
  retentionPolicy: "14d"                  # ^[1-9][0-9]*[dwm]$
  configuration:
    destinationPath: s3://pg-backups/immich/
    endpointURL: https://592ra.upcloudobjects.com
    s3Credentials:
      accessKeyId:     { name: pg-backups-s3, key: ACCESS_KEY_ID }
      secretAccessKey: { name: pg-backups-s3, key: ACCESS_SECRET_KEY }
    wal:  { compression: gzip }
    data: { compression: gzip }
  instanceSidecarConfiguration:
    resources:
      requests: { memory: 64Mi }
      limits:   { memory: 256Mi }
    env:                                   # only if uploads fail with x-amz-content-sha256 errors
      - { name: AWS_REQUEST_CHECKSUM_CALCULATION, value: when_required }
      - { name: AWS_RESPONSE_CHECKSUM_VALIDATION, value: when_required }
---
# In the Cluster:
spec:
  plugins:
    - name: barman-cloud.cloudnative-pg.io
      isWALArchiver: true
      parameters:
        barmanObjectName: pg-backups
```

- There is no path-style field. barman-cloud uses boto3; with a custom `endpointURL`, botocore's `auto` addressing uses path style. The docs show path-style providers (DigitalOcean) with nothing extra. Medium confidence.
- The newer boto3 data-integrity checksums break some S3-compatible stores (plugin issue #393); the two `when_required` env vars are the documented workaround. Not known for UpCloud either way; add them only if the first WAL upload fails.
- ADR-0009's per-project users are limited to `pg-backups/<project>/*` plus listing that prefix. barman-cloud also does a bucket existence check (`HeadBucket`); test that a prefix-limited policy allows it before relying on it.
- `ScheduledBackup` uses `method: plugin` with `pluginConfiguration.name: barman-cloud.cloudnative-pg.io`.

### Pod Security
- Operator and plugin pods: `runAsNonRoot`, `seccompProfile: RuntimeDefault`, drop ALL, read-only root FS (chart defaults). `restricted` is fine for `cnpg-system`.
- PostgreSQL instance pods are `restricted`-compatible, so tenant and app namespaces can stay `restricted`. 1.31 sets `automountServiceAccountToken: false` on instance pods.

### Memory defaults
- Operator: `resources: {}` (commented example: requests 100Mi, limits 200Mi). Observed 60–120 MiB.
- Plugin: `resources: {}`; observed 20–40 MiB.
- Sidecar in each instance pod: no default; set through `instanceSidecarConfiguration.resources`. This counts against each database pod, so it's part of the 0.75/0.5 GB database budgets in section 3.

### 1.31 notes for later phases
- One-time rolling update of every cluster on upgrade to 1.31.
- `CONNECT` revoked from `PUBLIC` on new databases; the owner role keeps access.
- Default image is PostgreSQL 19 for clusters without `imageName`; Immich pins its own VectorChord image anyway.
- Bootstrap runs in an init container instead of a Job.

### Differs from spec
- Plugin chart requires cert-manager first and must sit in `cnpg-system`.
- Sidecar memory adds to each database pod's footprint.

### Confidence
High for versions, chart values, namespace and cert-manager requirements, ObjectStore fields (API reference at v0.16.0). Medium for path-style behaviour and the prefix-limited policy against UpCloud (untested).

### Sources
- https://github.com/cloudnative-pg/cloudnative-pg/releases/tag/v1.31.0
- https://github.com/cloudnative-pg/charts/blob/cloudnative-pg-v0.30.0/charts/cloudnative-pg/values.yaml
- https://github.com/cloudnative-pg/charts/blob/plugin-barman-cloud-v0.9.0/charts/plugin-barman-cloud/values.yaml and README.md
- https://github.com/cloudnative-pg/charts/blob/main/.github/workflows/release-publish.yml (GHCR push, cosign)
- https://github.com/cloudnative-pg/plugin-barman-cloud/releases/tag/v0.16.0
- https://github.com/cloudnative-pg/plugin-barman-cloud/blob/v0.16.0/web/docs/installation.mdx
- https://github.com/cloudnative-pg/plugin-barman-cloud/blob/v0.16.0/web/docs/object_stores.md
- https://github.com/cloudnative-pg/plugin-barman-cloud/blob/v0.16.0/web/docs/plugin-barman-cloud.v1.md
- https://github.com/cloudnative-pg/plugin-barman-cloud/blob/v0.16.0/web/docs/usage.md


### Memory summary (this part, after trimming)

| Component | Requests (suggested) | Limits (suggested) | Observed idle |
|---|---|---|---|
| cert-manager (3 pods) | 160 MiB | 320 MiB | 80–130 MiB |
| Longhorn (all pods) | ~400 MiB (no hard limits on manager/instance-manager) | — | 350–550 MiB |
| snapshot-controller | 24 MiB | 64 MiB | 15–30 MiB |
| VolSync operator | 64 MiB | 256 MiB | 40–60 MiB |
| CloudNativePG operator | 100 MiB | 200 MiB | 60–120 MiB |
| Barman Cloud plugin | 32 MiB | 128 MiB | 20–40 MiB |
| **Total** | **~780 MiB** | | **~0.6–0.9 GiB** |

Section 3 budgets 0.7 GB for Longhorn plus 0.1 GB each for cert-manager, VolSync and the CloudNativePG operator (1.0 GB). cert-manager's three pods are closer to 0.1–0.15 GB than 0.1, and the barman plugin and snapshot-controller aren't in the table; together they fit in about 1.0–1.1 GB.

## P11. CrowdSec with Envoy Gateway

### Answer

Recommended design: CrowdSec agent and LAPI from the `crowdsec` chart, reading the public Envoy proxy's container logs; the kdwils bouncer as an Envoy external-authorization (gRPC ext_authz) service; one Envoy Gateway `SecurityPolicy` with `extAuth` attached to the **public Gateway** only.

Request path: Envoy receives the request, calls the bouncer over gRPC with the request headers (no body), the bouncer checks its in-memory decision cache (streamed from LAPI every 10 s), and returns allow or 403. No body buffering, so Immich uploads are unaffected as long as `bodyToExtAuth` stays unset.

### Bouncer options

| Option | Mechanism | Maturity | Verdict |
|---|---|---|---|
| kdwils/envoy-proxy-crowdsec-bouncer v0.8.5 | ext_authz gRPC; Helm chart; LAPI stream; optional AppSec WAF, captcha | 64 stars, releases monthly, CI tests CrowdSec 1.7.0–1.8.3, one main maintainer, "not tested in production" | **Use it.** The only maintained choice with docs for Envoy Gateway |
| crowdsecurity/cs-envoy-bouncer | none | Empty repo, 3 stars | Not usable |
| aarnaud/crowdsec-wasm-bouncer | proxy-wasm via `EnvoyExtensionPolicy.wasm` | 2 stars | Too immature |
| Solvik/cs-envoy-bouncer | Envoy dynamic module via `EnvoyExtensionPolicy.dynamicModule` | 2 stars, created 2026-12-13 | Too new |
| Lua (`EnvoyExtensionPolicy.lua`) calling LAPI | hand-written | none | No decision cache; not worth it |
| crowdsec-firewall-bouncer on node-1 (NixOS has `services.crowdsec-firewall-bouncer` in 26.11) | nftables drop before the DNAT | Official CrowdSec bouncer, mature | **Alternative or second layer.** Blocks banned IPs on every port at the host. Needs LAPI reachable from node-1 (a LoadBalancer IP or the internal Gateway) and a second bouncer key. No 403 page, so phase 9's "gets a 403" check would become "connection dropped" |

CrowdSec AppSec (WAF) works with the kdwils bouncer (`waf.enabled`, `appsec.enabled` in the chart), but adds a pod and needs `bodyToExtAuth` for body inspection, which conflicts with large uploads. Leave it for later.

### Kinds and fields

Envoy Gateway v1.10.1 `SecurityPolicy.spec.extAuth`: `grpc.backendRefs[]` or `http.backendRefs[]` (+ `http.path`, `headersToBackend`), `headersToExtAuth`, `bodyToExtAuth.maxRequestBytes`, `timeout`, `failOpen` (default **false**: on bouncer failure Envoy returns 5xx), `statusOnError`, `recomputeRoute`, `contextExtensions`. `targetRefs` kinds: Gateway, ListenerSet, HTTPRoute, GRPCRoute, TCPRoute, UDPRoute; add `sectionName` to target one listener. `mergeType` (`StrategicMerge` or `JSONMerge`) is only allowed on route targets; without it "only the most specific configuration takes effect".

The kdwils docs say "SecurityPolicies must be created at the HTTPRoute level". The API accepts Gateway targets; the real issue is item 5 above (route policies replace Gateway policies). Gateway-level is the right attachment for a platform-wide check, provided route-level policies merge.

```yaml
# flux/infra/configs/gateway/crowdsec-policy.yaml
apiVersion: gateway.envoyproxy.io/v1alpha1
kind: SecurityPolicy
metadata:
  name: crowdsec
  namespace: envoy-gateway-system   # same namespace as the Gateway and the bouncer: no ReferenceGrant
spec:
  targetRefs:
    - group: gateway.networking.k8s.io
      kind: Gateway
      name: public
  extAuth:
    failOpen: true        # owner decision: true keeps the site up if the bouncer dies
    timeout: 1s
    grpc:
      backendRefs:
        - name: envoy-proxy-bouncer
          port: 8080
```

If the bouncer lives in another namespace, add a `ReferenceGrant` in the bouncer's namespace from `gateway.envoyproxy.io/SecurityPolicy` to `""/Service` (or set the chart's `referenceGrant.create: true` with `fromNamespaces`).

Bouncer values (chart 0.8.5):

```yaml
config:
  bouncer:
    lapiURL: http://crowdsec-service.crowdsec.svc.cluster.local:8080
    # apiKey from a SOPS Secret via the chart's env/secret options (ENVOY_BOUNCER_BOUNCER_APIKEY)
  trustedProxies: []      # see client IP below
  exemptIPs: [10.30.0.0/24, 192.168.111.0/24, 100.64.0.0/10]
resources:
  requests: { memory: 32Mi }
  limits: { memory: 64Mi }   # chart default: limits cpu 100m, memory 128Mi, no request
```

Chart securityContext: `allowPrivilegeEscalation: false`, capabilities drop `all`; check `runAsNonRoot` and `seccompProfile` before putting it in a `restricted` namespace (`envoy-gateway-system` is not a tenant namespace, so `baseline` is enough).

### Real client IP

- node-1 DNATs without SNAT (spike 1), so Envoy's downstream peer address is the client.
- Envoy Gateway's default `clientIPDetection` trusts no hops, so Envoy appends the peer address as the rightmost `X-Forwarded-For` entry. Clients can prepend spoofed entries but not change the rightmost one.
- The bouncer (`ExtractRealIP`) walks `X-Forwarded-For` from the right and returns the first address not in `trustedProxies`. With `trustedProxies: []` that is the Envoy-appended peer address. Leave `trustedIPHeader` unset; `X-Envoy-External-Address` is only set for non-private peers.
- The Envoy Service needs `externalTrafficPolicy: Local` (part B) so Cilium does not SNAT when the LB IP and the proxy pod sit on different nodes. With one worker it makes no difference today, but it will with node 2.
- No `ClientTrafficPolicy.clientIPDetection` is needed while nothing proxies in front of Envoy.

### Agent acquisition

The chart writes one acquisition per `agent.acquisition` entry with `filenames: /var/log/containers/<podName>_<namespace>_*.log` and `labels.type: <container_runtime>`. Talos's kubelet writes the standard `/var/log/pods` plus `/var/log/containers` symlinks.

Envoy Gateway names proxy pods `envoy-<gateway-namespace>-<gateway-name>-<hash>` in `envoy-gateway-system`. Acquire only the public Gateway's pods:

```yaml
# crowdsec chart 0.24.3 values (sketch)
container_runtime: containerd
image:
  tag: v1.8.3
agent:
  acquisition:
    - namespace: envoy-gateway-system
      podName: envoy-envoy-gateway-system-public-*
      program: envoy
  env:
    - name: COLLECTIONS
      value: "yanis-kouidri/envoy crowdsecurity/whitelists"
  resources:
    requests: { cpu: 50m, memory: 128Mi }
    limits: { memory: 192Mi }
lapi:
  env:
    - name: BOUNCER_KEY_envoy        # pre-registers the bouncer; value from a SOPS Secret
      valueFrom:
        secretKeyRef: { name: crowdsec-bouncer-keys, key: envoy }
  storeCAPICredentialsInSecret: true
  resources:
    requests: { cpu: 50m, memory: 128Mi }
    limits: { memory: 256Mi }
  persistentVolume:
    data: { size: 1Gi, storageClassName: longhorn }
    config: { size: 100Mi, storageClassName: longhorn }
```

- Parser `yanis-kouidri/envoy-logs` handles both Envoy's text format and the JSON format Envoy Gateway uses by default (CRI-wrapped). For JSON it takes the client from `downstream_remote_address`, which is correct without SNAT. It depends on `crowdsecurity/cri-logs`, selected by `type: containerd`.
- `crowdsecurity/whitelists` already ignores RFC 1918 ranges (home LAN, lab). Tailscale's `100.64.0.0/10` is not in it; tailnet traffic only hits the internal Gateway, which is not acquired.
- Thumbnail bursts: `crowdsecurity/http-crawl-non_statics` and similar scenarios are the likely false positives; check `cscli alerts list` after phase 11 and add a postoverflow whitelist for `photos.` if needed.
- LAPI: `kubectl -n crowdsec exec deploy/crowdsec-lapi -- cscli decisions list` (and `cscli bouncers list` to see the bouncer's last pull). Phase 9's test: `cscli decisions add --ip <ip> --duration 10m`.

### Pod Security

- `crowdsec` namespace: `pod-security.kubernetes.io/enforce: privileged` (hostPath `/var/log`; the chart's `agent.hostVarLog` is true by default). The agent runs as root with a read-only view of host logs; `privileged: false` in its securityContext.
- Bouncer: fine under `baseline`.

### Memory

| Pod | Chart default | Suggested |
|---|---|---|
| LAPI | 500Mi req = limit | 128Mi request, 256Mi limit |
| Agent (DaemonSet, worker only: no control-plane toleration) | 250Mi req = limit | 128Mi request, 192Mi limit |
| Bouncer | 128Mi limit, no request | 32Mi request, 64Mi limit |
| Total | ~0.9 GiB | ~0.5 GiB limits |

These are estimates; measure with `kubectl top` after phase 9.

### Order and secrets

CrowdSec after Longhorn (PVCs) in `infra-controllers`; the bouncer and the `SecurityPolicy` in `infra-configs` after Envoy Gateway. The bouncer key is one SOPS Secret per namespace (`crowdsec` for LAPI's `BOUNCER_KEY_envoy`, the Gateway namespace for the bouncer).

### Decisions for the owner

- Chart 0.24.3 now and migrate to 2.0 later, or wait for 2.0.0 GA.
- `failOpen: true` (availability) or `false` (a dead bouncer takes the public site down).
- Add the host firewall bouncer on node-1 later as a second layer.

### Confidence

High: bouncer fields, SecurityPolicy fields and merge rule (read at v1.10.1), chart defaults (read at 0.24.3), hostPath vs `baseline`. Medium: proxy pod naming pattern, Envoy Gateway's default XFF behaviour (from docs and the client-IP field defaults, not run), CrowdSec memory after tuning. Low: maturity of the bouncer under real load.

### Sources

- https://github.com/kdwils/envoy-proxy-crowdsec-bouncer (README, docs/DEPLOYMENT.md, docs/CONFIGURATION.md, charts/envoy-proxy-bouncer/values.yaml, bouncer/bouncer.go at v0.8.5)
- https://github.com/crowdsecurity/cs-envoy-bouncer
- https://github.com/crowdsecurity/helm-charts/tree/crowdsec-0.24.3/charts/crowdsec (values.yaml, templates/agent-daemonSet.yaml, templates/acquis-configmap.yaml); release crowdsec-2.0.0-rc.1
- https://github.com/crowdsecurity/hub/blob/master/parsers/s01-parse/yanis-kouidri/envoy-logs.yaml, collections/yanis-kouidri/envoy.yaml
- https://docs.crowdsec.net/u/getting_started/installation/kubernetes (BOUNCER_KEY_ env)
- https://github.com/envoyproxy/gateway/blob/v1.10.1/api/v1alpha1/securitypolicy_types.go, ext_auth_types.go, envoyextensionypolicy_types.go, clienttrafficpolicy_types.go, shared_types.go
- https://kubernetes.io/docs/concepts/security/pod-security-standards/ (baseline: HostPath volumes forbidden)
- https://github.com/NixOS/nixpkgs/tree/nixos-26.11/nixos/modules/services/security (crowdsec, crowdsec-firewall-bouncer)



## P12a. Hostname admission policy

### Answer

`ValidatingAdmissionPolicy` is GA (`admissionregistration.k8s.io/v1`) since Kubernetes 1.30, so it is stable on 1.37. `namespaceObject` is available for namespaced resources. The Kubernetes CEL environment includes the extended strings library v2 (`split`, `trim`, `join`) and the `map`/`all`/`exists` macros, and `in` works on maps.

Rules the policy must enforce:

1. A route must list hostnames. An HTTPRoute without `spec.hostnames` matches every hostname of the listener it attaches to, which would claim `*.kristianpedersen.dk`.
2. Every hostname must appear exactly in the namespace's `homelab/hostnames` annotation (comma-separated). A wildcard route hostname is allowed only if the annotation lists that exact wildcard.
3. No annotation means no hostnames allowed.

```yaml
apiVersion: admissionregistration.k8s.io/v1
kind: ValidatingAdmissionPolicy
metadata:
  name: route-hostnames
spec:
  failurePolicy: Fail
  matchConstraints:
    resourceRules:
      - apiGroups: [gateway.networking.k8s.io]
        apiVersions: ["*"]
        resources: [httproutes, grpcroutes]
        operations: [CREATE, UPDATE]
  variables:
    - name: allowed
      expression: >-
        has(namespaceObject.metadata.annotations) &&
        'homelab/hostnames' in namespaceObject.metadata.annotations
          ? namespaceObject.metadata.annotations['homelab/hostnames'].split(',').map(h, h.trim()).filter(h, h != '')
          : []
  validations:
    - expression: has(object.spec.hostnames) && size(object.spec.hostnames) > 0
      message: "Routes must list spec.hostnames."
    - expression: "!has(object.spec.hostnames) || object.spec.hostnames.all(h, h in variables.allowed)"
      messageExpression: >-
        'Hostnames not allowed in namespace ' + namespaceObject.metadata.name + ': ' +
        object.spec.hostnames.filter(h, !(h in variables.allowed)).join(', ')
---
apiVersion: admissionregistration.k8s.io/v1
kind: ValidatingAdmissionPolicyBinding
metadata:
  name: route-hostnames
spec:
  policyName: route-hostnames
  validationActions: [Deny]
  matchResources:
    namespaceSelector:
      matchExpressions:
        - key: kubernetes.io/metadata.name
          operator: NotIn
          values: [envoy-gateway-system]   # platform-owned routes, e.g. an HTTP-to-HTTPS redirect
```

Notes:

- Apply it everywhere except the Gateway's own namespace, rather than only to tenant namespaces. Platform apps (`immich`, `authentik`) get the annotation too, which is what section 5 asks for.
- Gateway API's `Hostname` type is lowercase-only, so no case folding is needed.
- Uniqueness across namespaces can't be checked here (a VAP sees one namespace). Enforce it where the annotations come from: the tenant list. A `check` block or `precondition` in OpenTofu that reads `tenants.yaml` can fail on duplicates.
- Restrict listeners to `allowedRoutes.kinds: [HTTPRoute]` (part B) so `TLSRoute`/`TCPRoute` can't bypass the policy; if GRPCRoute is allowed, keep it in `resourceRules` as above.
- Tenants can't edit the annotation: Namespace is cluster-scoped and their RoleBinding is namespace-only.
- The same mechanism covers the "admission caps timeouts" item. A second policy on `gateway.envoyproxy.io` `securitypolicies` should deny tenant objects that set `extAuth` or lack `mergeType`, so a tenant can't switch off the CrowdSec check (P11, item 5), for example:

```yaml
validations:
  - expression: "has(object.spec.mergeType) && !has(object.spec.extAuth)"
    message: "Tenant SecurityPolicies must set mergeType and must not set extAuth."
```

  Bind it to tenant namespaces only (label `homelab/tenant: "true"` from the ResourceSet), since the platform's own Gateway-level policy has no `mergeType`.
- Test with `kubectl apply --dry-run=server` against a route with no hostnames, an allowed one, a disallowed one and a namespace without the annotation. Start the binding with `validationActions: [Warn, Audit]` if you want a soft rollout.

### Confidence

High: VAP GA, `namespaceObject`, available CEL functions. Medium: the exact CEL (not run; `filter` after `map` and `join` in `messageExpression` should type-check, but test it).

### Sources

- https://kubernetes.io/docs/reference/access-authn-authz/validating-admission-policy/
- https://kubernetes.io/docs/reference/using-api/cel/ (extended strings v2 since 1.30, macros, map `in`)
- https://gateway-api.sigs.k8s.io/reference/spec/#hostname
- https://github.com/envoyproxy/gateway/blob/v1.10.1/api/v1alpha1/securitypolicy_types.go (mergeType)



## P12(b). Source allowlist (d2-fleet `tenants/policies.yaml`)

### Answer

d2-fleet uses a built-in `ValidatingAdmissionPolicy` with a ConfigMap as its parameter: Flux sources (`gitrepositories`, `ocirepositories`, `helmrepositories`) created or updated in namespaces labelled `toolkit.fluxcd.io/role: tenant` must have `spec.url` starting with exactly one listed prefix. source-controller's own updates (finalizers) are excluded. The binding denies when the ConfigMap is missing. It's wrapped in a ResourceSet in d2-fleet; a plain file in `flux/infra/configs/policies/` does the same.

Exact upstream copy, with only the allowlist changed:

```yaml
apiVersion: v1
kind: ConfigMap
metadata:
  name: flux-allowlist
  namespace: flux-system
  labels:
    fluxcd.controlplane.io/role: "policy"
data:
  sources: >-
    oci://ghcr.io/kristianpedersen-lab/
---
apiVersion: admissionregistration.k8s.io/v1
kind: ValidatingAdmissionPolicy
metadata:
  name: "source.policy.fluxcd.controlplane.io"
  annotations:
    policy.fluxcd.controlplane.io/role: |
      Restrict Flux access to Git repositories, OCI registries and Helm repositories,
      based on an allowlist defined in a ConfigMap stored in the flux-system namespace.
spec:
  failurePolicy: Fail
  matchConstraints:
    resourceRules:
      - apiGroups: [ "source.toolkit.fluxcd.io" ]
        apiVersions: [ "*" ]
        operations: [ "CREATE", "UPDATE" ]
        resources: [ "gitrepositories", "ocirepositories", "helmrepositories" ]
  matchConditions:
    - name: "exclude-source-controller-finalizer"
      expression: >
        request.userInfo.username != "system:serviceaccount:flux-system:source-controller"
  paramKind:
    apiVersion: v1
    kind: ConfigMap
  variables:
    - name: url
      expression: object.spec.url
    - name: sources
      expression: params.data.sources.split(' ')
  validations:
    - expression: >
        variables.sources.exists_one(prefix, variables.url.startsWith(prefix))
      messageExpression: >
        "Source " + variables.url + " is not allowed, must be one of " + variables.sources.join(", ")
      reason: Invalid
---
apiVersion: admissionregistration.k8s.io/v1
kind: ValidatingAdmissionPolicyBinding
metadata:
  name: flux-tenant-sources
spec:
  policyName: "source.policy.fluxcd.controlplane.io"
  validationActions: [ "Deny" ]
  paramRef:
    name: flux-allowlist
    namespace: flux-system
    parameterNotFoundAction: "Deny"
  matchResources:
    namespaceSelector:
      matchExpressions:
        - key: toolkit.fluxcd.io/role
          operator: In
          values:
            - tenant
```

Notes:

- It applies to every requester, including the flux-operator SA creating the tenant's `OCIRepository`, so the platform's own generated sources must match the list too. For the phase 8 `hello` test with a public chart, add its prefix temporarily (e.g. `oci://ghcr.io/stefanprodan/charts/`).
- `exists_one` fails if two prefixes both match a URL; keep prefixes non-overlapping.
- Gap: `buckets` aren't covered (their address is `spec.endpoint`, not `spec.url`), and a tenant SA with `admin` can create `Bucket` sources (Flux aggregates them into `admin`). Add a second validation or policy that denies `buckets` in tenant namespaces.
- The allowlist checks the chart source only; container image registries are not restricted by it.
- The tenant namespace needs the `toolkit.fluxcd.io/role: tenant` label (in the P13 template). Platform-managed apps (Immich, Authentik) don't get it.
- ValidatingAdmissionPolicy is GA since Kubernetes 1.30; the cluster runs 1.37.

### Memory

None (built into the API server).

### Confidence

High (copied from d2-fleet `main`).

### Sources

- https://github.com/controlplaneio-fluxcd/d2-fleet/blob/main/tenants/policies.yaml
- https://github.com/fluxcd/website/blob/main/content/en/flux/installation/configuration/multitenancy.md ("Flux cluster role aggregations")

## P12c. Default-deny CiliumNetworkPolicy per tenant namespace

### Answer

Cilium puts an endpoint in default-deny for a direction as soon as any policy with an ingress (or egress) section selects it. `enableDefaultDeny: {ingress, egress}` (default true) lets a policy opt out of that switch; Cilium's docs use it for cluster-wide DNS interception that blocks nothing. `toFQDNs` only works when the same pod's egress to DNS goes through the DNS proxy, which means an L7 `rules.dns` block on the port-53 rule. `toFQDNs` rules can't contain other L3 selectors.

In a namespaced CNP, `fromEndpoints: [{}]` / `toEndpoints: [{}]` select all pods in the same namespace.

Generated per project by the ResourceSet:

```yaml
apiVersion: cilium.io/v2
kind: CiliumNetworkPolicy
metadata:
  name: default
  namespace: hello
spec:
  endpointSelector: {}
  ingress:
    - fromEndpoints:
        - {}                                   # own namespace
    - fromEndpoints:
        - matchLabels:                         # the project's Gateway (internal or public)
            k8s:io.kubernetes.pod.namespace: envoy-gateway-system
            app.kubernetes.io/name: envoy
            gateway.envoyproxy.io/owning-gateway-name: internal
  egress:
    - toEndpoints:
        - {}
    - toEndpoints:
        - matchLabels:
            k8s:io.kubernetes.pod.namespace: kube-system
            k8s:k8s-app: kube-dns
      toPorts:
        - ports:
            - { port: "53", protocol: UDP }
            - { port: "53", protocol: TCP }
          rules:
            dns:
              - matchPattern: "*"              # visibility; FQDN filtering happens below
    # only when the entry has `egress:`
    - toFQDNs:
        - matchName: api.stripe.com
      toPorts:
        - ports:
            - { port: "443", protocol: TCP }
```

Extra rules when `database: true` (a second CNP selecting `cnpg.io/cluster` pods):

```yaml
spec:
  endpointSelector:
    matchExpressions:
      - { key: cnpg.io/cluster, operator: Exists }
  ingress:
    - fromEndpoints:
        - matchLabels:
            k8s:io.kubernetes.pod.namespace: cnpg-system
      toPorts:
        - ports: [{ port: "8000", protocol: TCP }]   # operator → instance manager status
  egress:
    - toEntities: [kube-apiserver]                    # the instance manager watches its Cluster
      toPorts:
        - ports: [{ port: "6443", protocol: TCP }]
    - toFQDNs:
        - matchPattern: "*.upcloudobjects.com"        # Barman Cloud to pg-backups
      toPorts:
        - ports: [{ port: "443", protocol: TCP }]
```

Notes:

- Envoy Gateway labels proxy pods with `app.kubernetes.io/name: envoy`, `app.kubernetes.io/component: proxy`, `gateway.envoyproxy.io/owning-gateway-name` and `-namespace`. Check on the live pods before relying on them (`kubectl -n envoy-gateway-system get pods --show-labels`).
- kubelet probes come from the node (`reserved:host`); Cilium allows local-host traffic to pods by default, so probes keep working.
- VolSync mover pods run in the app's namespace and need egress to the restic S3 endpoint (Immich in phase 11); the same `toFQDNs` pattern applies.
- Tenants can still create plain `NetworkPolicy` objects if their Role allows it, and allow rules are additive, so a tenant could open its own ingress. Either leave `networkpolicies` and `ciliumnetworkpolicies` out of the tenant Role (P13), or add platform-wide `ingressDeny`/`egressDeny` rules in a CCNP, which win over any allow.
- DNS goes through the Cilium agent's DNS proxy, so an agent restart briefly affects name resolution for these pods.

### Confidence

High: default-deny semantics, `enableDefaultDeny`, `toFQDNs` requirements, same-namespace `{}`, CNPG port 8000. Medium: Envoy proxy labels, the kube-apiserver entity and port behind KubePrism-less pod traffic (pods reach the API through the `kubernetes` Service; Cilium labels the control plane as `kube-apiserver`).

### Sources

- https://github.com/cilium/cilium/blob/v1.20.6/Documentation/security/policy/intro.rst ("Endpoint default policy", `EnableDefaultDeny`, `intercept-all-dns` example)
- https://github.com/cilium/cilium/blob/v1.20.6/Documentation/security/policy/language.rst → layer3.rst (DNS-based, `matchName`, `matchPattern`, restrictions)
- https://github.com/cloudnative-pg/cloudnative-pg/blob/main/docs/src/security.md ("The operator needs to communicate to each instance on TCP port 8000")


## P12d. CiliumClusterwideNetworkPolicy for defaults?

### Answer

Use both, each for what it can express:

- **CCNP (platform, in `infra-configs`)**: things that are the same for every namespace. A DNS-interception policy with `enableDefaultDeny: false` (Cilium's own example) for all non-kube-system pods, and a default-deny for every namespace labelled `homelab/tenant: "true"`:

```yaml
apiVersion: cilium.io/v2
kind: CiliumClusterwideNetworkPolicy
metadata:
  name: tenant-default-deny
spec:
  endpointSelector:
    matchLabels:
      k8s:io.cilium.k8s.namespace.labels.homelab/tenant: "true"
  ingress:
    - {}
  egress:
    - {}
```

  This keeps a tenant namespace locked down even if the ResourceSet template forgets its CNP.
- **CNP per namespace (generated)**: same-namespace traffic, the project's Gateway, its FQDN list and its database rules. A CCNP can't say "same namespace as the selected pod": `{}` in a CCNP means every endpoint in the cluster.

Using only CCNPs would mean one rule per project inside a shared object; using only CNPs leaves no safety net. Platform apps (`immich`, `authentik`) can carry the same label to get the same treatment. Never select `kube-system`, `flux-system`, `longhorn-system` or Cilium's own pods with a default-deny CCNP.

### Confidence

High for selector semantics. Medium for the `ingress: [{}]`/`egress: [{}]` empty-rule form as an explicit deny-all (it is the documented pattern, but test with `cilium policy get` and `hubble observe --verdict DROPPED`).

### Sources

- Same Cilium docs as P12c; https://docs.cilium.io/en/v1.20/security/policy/language/



## P13. ResourceSet tenant machinery

### Answer

- **Inputs.** `spec.inputs` is a list of maps; values may be strings, numbers, booleans, lists and nested maps. `spec.inputsFrom` references `ResourceSetInputProvider`s by name or label selector; both may be combined (`inputStrategy: Flatten` default, or `Permute`).
- **Static provider.** `ResourceSetInputProvider` `type: Static` exports exactly one input map from `spec.defaultValues`. One project would need one provider object, so it doesn't give a single file. Other types (GitHub/GitLab/Gitea/Azure branches, tags, PRs, OCI tags, `ExternalService`, `ExternalArtifact`) fetch from APIs; there is no "read a file in Git" provider.
- **Templating.** Go `text/template` with `<< >>` delimiters, slim-sprig hermetic functions, plus `slugify`, `toYaml`, `mustToYaml`, `inputs`. `Option("missingkey=error")`: a missing key is an error, so optional fields need `get inputs "x" | default …`.
- **Nested lists.** `spec.resources` renders one object per resource entry per input set, so it can't loop to make a variable number of objects. Use `spec.resourcesTemplate` (one multi-document YAML string, rendered per input set) with `<<- range $c := inputs.components >>` to emit an `OCIRepository` and `HelmRelease` per component. Both fields may be used together (union; `resources` wins on duplicates). Objects are deduplicated by group/kind/namespace/name.
- **Built-ins.** `inputs.id` and `inputs.provider.*` are reserved; don't use `id` as a tenant field.
- **Service accounts.** `spec.serviceAccountName` sets the SA the operator impersonates to apply the generated objects; with operator multitenancy on, the default is `multitenancy.defaultServiceAccount` in the ResourceSet's namespace. The tenants ResourceSet lives in `flux-system` and needs cluster-admin (it creates Namespaces, quotas, CiliumNetworkPolicies), so it runs as `flux-operator`. The generated `HelmRelease`s set `serviceAccountName: flux` so helm-controller impersonates the tenant SA.
- **Other useful fields.** `dependsOn` (CRDs, `ready`, `readyExpr` CEL), `wait: true`, `commonMetadata`, annotations `fluxcd.controlplane.io/reconcileEvery` (default 1h) and `reconcileTimeout` (5m), `fluxcd.controlplane.io/copyFrom: ns/name` on a generated Secret/ConfigMap to copy data (e.g. the ntfy Secret, later the GitHub App pull Secret), `fluxcd.controlplane.io/reconcile: disabled` to skip one generated object conditionally. Garbage collection deletes Flux objects first, then the SA and RoleBinding, so a removed tenant is uninstalled cleanly.
- **Local rendering.** `flux-operator build resourceset -f rset.yaml [--inputs-from inputs.yaml]` prints the generated objects; usable in CI next to kubeconform.

### One file for Flux and OpenTofu

OpenTofu's `yamldecode()` takes one document. Recommended layout:

```
flux/tenants/
├── kustomization.yaml     # resources: [resourceset.yaml]; patches: [{path: tenants.yaml}]
├── resourceset.yaml       # the ResourceSet "tenants": dependsOn, resourcesTemplate, no inputs
└── tenants.yaml           # the tenant list: a partial ResourceSet with only spec.inputs
```

```yaml
# flux/tenants/tenants.yaml
apiVersion: fluxcd.controlplane.io/v1
kind: ResourceSet
metadata:
  name: tenants
  namespace: flux-system
spec:
  inputs:
    - project: hello
      size: small
      components:
        - name: web
          chart: oci://ghcr.io/stefanprodan/charts/podinfo
          version: ">=6.0.0 <7.0.0"
          exposure: internal
          hostnames: [hello.int.kristianpedersen.dk]
```

kustomize applies it as a strategic-merge patch; on a custom resource, lists are replaced, and the base has no `inputs`, so the result is the full list. OpenTofu:

```hcl
locals {
  tenants = yamldecode(file("${path.module}/../../flux/tenants/tenants.yaml")).spec.inputs
  projects_with_db = { for t in local.tenants : t.project => t if try(t.database, false) }
}
```

Alternative: put `spec.inputs` directly in the full ResourceSet file and have OpenTofu read the same path; that works but mixes the template into the file that onboarding PRs edit. The phase 8 throwaway `hello` project needs an image signed by someone else; leave `verify` out for it, or gate `verify` on a field.

### Example template (one project, components, size presets)

Untested sketch; render it with `flux-operator build rset` before committing. Network policy is part D's area; a placeholder is marked.

```yaml
# flux/tenants/resourceset.yaml
apiVersion: fluxcd.controlplane.io/v1
kind: ResourceSet
metadata:
  name: tenants
  namespace: flux-system
  annotations:
    fluxcd.controlplane.io/reconcileEvery: "10m"
spec:
  dependsOn:
    - apiVersion: apiextensions.k8s.io/v1
      kind: CustomResourceDefinition
      name: helmreleases.helm.toolkit.fluxcd.io
    - apiVersion: apiextensions.k8s.io/v1
      kind: CustomResourceDefinition
      name: ciliumnetworkpolicies.cilium.io
    - apiVersion: apiextensions.k8s.io/v1
      kind: CustomResourceDefinition
      name: httproutes.gateway.networking.k8s.io
  wait: true
  resourcesTemplate: |
    <<- $p := inputs.project >>
    <<- $presets := dict
          "small"  (dict "reqMem" "256Mi" "limMem" "512Mi" "reqCpu" "250m" "limCpu" "1"  "pods" "10")
          "medium" (dict "reqMem" "1Gi"   "limMem" "2Gi"   "reqCpu" "500m" "limCpu" "2"  "pods" "20")
          "large"  (dict "reqMem" "2Gi"   "limMem" "4Gi"   "reqCpu" "1"    "limCpu" "4"  "pods" "40") >>
    <<- $size := merge (get inputs "limits" | default dict) (get $presets inputs.size) >>
    <<- $public := false >>
    <<- $hosts := list >>
    <<- range $c := inputs.components >>
    <<-   if eq (get $c "exposure" | default "internal") "public" >><<- $public = true >><<- end >>
    <<-   $hosts = concat $hosts (get $c "hostnames" | default list) >>
    <<- end >>
    ---
    apiVersion: v1
    kind: Namespace
    metadata:
      name: << $p >>
      labels:
        toolkit.fluxcd.io/role: tenant
        pod-security.kubernetes.io/enforce: restricted
        homelab/gateway-internal: "true"
        homelab/gateway-public: << $public | quote >>
      annotations:
        homelab/hostnames: << join "," $hosts | quote >>
    ---
    apiVersion: v1
    kind: ServiceAccount
    metadata:
      name: flux
      namespace: << $p >>
    ---
    apiVersion: rbac.authorization.k8s.io/v1
    kind: RoleBinding
    metadata:
      name: flux
      namespace: << $p >>
    roleRef:
      apiGroup: rbac.authorization.k8s.io
      kind: ClusterRole
      name: admin
    subjects:
      - kind: ServiceAccount
        name: flux
        namespace: << $p >>
    ---
    apiVersion: rbac.authorization.k8s.io/v1
    kind: RoleBinding
    metadata:
      name: flux-routes            # finding 2: HTTPRoute rights aren't in admin
      namespace: << $p >>
    roleRef:
      apiGroup: rbac.authorization.k8s.io
      kind: ClusterRole
      name: tenant-routes          # platform-defined in flux/infra/configs
    subjects:
      - kind: ServiceAccount
        name: flux
        namespace: << $p >>
    ---
    apiVersion: v1
    kind: ResourceQuota
    metadata:
      name: project
      namespace: << $p >>
    spec:
      hard:
        requests.memory: << $size.reqMem | quote >>
        limits.memory: << $size.limMem | quote >>
        requests.cpu: << $size.reqCpu | quote >>
        limits.cpu: << $size.limCpu | quote >>
        pods: << $size.pods | quote >>
    ---
    apiVersion: v1
    kind: LimitRange
    metadata:
      name: defaults
      namespace: << $p >>
    spec:
      limits:
        - type: Container
          defaultRequest: { memory: 64Mi, cpu: 50m }
          default: { memory: 256Mi }
    ---
    apiVersion: v1
    kind: Secret
    metadata:
      name: ntfy-flux
      namespace: << $p >>
      annotations:
        fluxcd.controlplane.io/copyFrom: flux-system/ntfy-flux
    ---
    apiVersion: notification.toolkit.fluxcd.io/v1
    kind: Provider
    metadata:
      name: ntfy
      namespace: << $p >>
    spec:
      type: generic
      secretRef:
        name: ntfy-flux
    ---
    apiVersion: notification.toolkit.fluxcd.io/v1
    kind: Alert
    metadata:
      name: ntfy
      namespace: << $p >>
    spec:
      providerRef:
        name: ntfy
      eventSeverity: error
      eventSources:
        - { kind: OCIRepository, name: "*" }
        - { kind: HelmRelease, name: "*" }
    # --- CiliumNetworkPolicy default-deny + egress from (get inputs "egress" | default list): part D
    <<- range $c := inputs.components >>
    ---
    apiVersion: source.toolkit.fluxcd.io/v1
    kind: OCIRepository
    metadata:
      name: << $c.name >>
      namespace: << $p >>
    spec:
      interval: 10m
      url: << $c.chart >>
      ref:
        semver: << $c.version | quote >>
      layerSelector:
        mediaType: application/vnd.cncf.helm.chart.content.v1.tar+gzip
        operation: copy
      <<- if not (hasPrefix "oci://ghcr.io/stefanprodan/" $c.chart) >>
      verify:
        provider: cosign
        matchOIDCIdentity:
          - issuer: ^https://token\.actions\.githubusercontent\.com$
            subject: ^https://github\.com/kristianpedersen-lab/<< $p >>-<< $c.name >>/\.github/workflows/release\.ya?ml@refs/tags/v.*$
      <<- end >>
    ---
    apiVersion: helm.toolkit.fluxcd.io/v2
    kind: HelmRelease
    metadata:
      name: << $c.name >>
      namespace: << $p >>
    spec:
      interval: 30m
      serviceAccountName: flux
      chartRef:
        kind: OCIRepository
        name: << $c.name >>
      install:
        strategy: { name: RetryOnFailure, retryInterval: 2m }
      upgrade:
        strategy: { name: RetryOnFailure, retryInterval: 2m }
      values:
        platform:
          project: << $p >>
          exposure: << get $c "exposure" | default "internal" >>
          gateway:
            name: << if eq (get $c "exposure" | default "internal") "public" >>public<< else >>internal<< end >>
            namespace: envoy-gateway-system
          hostnames: << get $c "hostnames" | default list | toJson >>
          auth: << get $c "auth" | default "none" >>
    <<- end >>
```

Notes on the sketch:

- `merge` gives priority to its first argument, so overrides in `limits` win over the preset. The override keys in the spec's example (`memory: 2Gi`) need mapping onto the quota keys; decide the override schema before code.
- `concat`, `merge`, `dict`, `hasPrefix`, `toJson`, `join` are slim-sprig functions; `get` works on the `inputs` map (the upstream doc's own example uses it). Medium confidence on `concat`/`join` over `[]interface{}` from JSON; check with the CLI.
- The cosign subject assumes repo `<project>-<component>` and a `release.yaml` workflow that signs in its own job (spec, ADR-0008). A reusable workflow would put its own path in the certificate.
- A public chart in the phase 8 `hello` project passes the source allowlist only if its prefix is in the allowlist (P12b); remove it after the test.

### PSA

Tenant namespaces get `restricted`. Talos enforces `baseline` cluster-wide and only warns at `restricted`, so the label is what enforces it.

### Differs from spec

Findings 1, 2, 7 and 9 at the top. The spec's tenant list is a bare list; it becomes `spec.inputs` of a partial ResourceSet.

### Confidence

High for API fields, the template engine and service-account behaviour (source at v0.65.0). Medium for the full template (untested) and the kustomize patch approach for the single file.

### Sources

- https://github.com/controlplaneio-fluxcd/flux-operator/blob/v0.65.0/docs/api/v1/resourceset.md
- https://github.com/controlplaneio-fluxcd/flux-operator/blob/v0.65.0/docs/api/v1/resourcesetinputprovider.md
- https://github.com/controlplaneio-fluxcd/flux-operator/blob/v0.65.0/internal/builder/resourceset.go (`newTemplate`: delimiters, functions, `missingkey=error`)
- https://github.com/controlplaneio-fluxcd/flux-operator/blob/v0.65.0/cmd/cli/build_resourceset.go
- https://github.com/controlplaneio-fluxcd/d2-fleet/blob/main/tenants/apps.yaml
- https://github.com/controlplaneio-fluxcd/charts/blob/main/charts/flux-operator/templates/aggregate-clusterrole.yaml
- https://go-task.github.io/slim-sprig/



## P14. Flux notifications to ntfy

### Answer

notification-controller v1.10.2 (Flux 2.10.2) has no `ntfy` provider type. Use `type: generic`: it POSTs the Flux event as JSON. ntfy.sh can format that body with inline templating (`X-Template: yes` plus Go-template `X-Title` / `X-Message` headers), so no bridge is needed. Put the address (it contains the reserved topic name) and the headers (bearer token) in the Secret: a Secret `address` key overrides `spec.address` and is redacted in errors.

API: `notification.toolkit.fluxcd.io/v1` for `Provider` and `Alert` (v1beta3 still served). Use a dedicated ntfy token for Flux (spec: one token per sender).

```yaml
apiVersion: v1
kind: Secret                        # flux/infra/configs/notifications/ntfy-flux.sops.yaml, encrypted
metadata:
  name: ntfy-flux
  namespace: flux-system
stringData:
  address: https://ntfy.sh/<reserved-topic>
  headers: |
    Authorization: "Bearer <ntfy token>"
    X-Template: "yes"
    X-Title: "Flux {{.involvedObject.kind}} {{.involvedObject.namespace}}/{{.involvedObject.name}}"
    X-Message: "{{.reason}}: {{.message}}"
    X-Priority: "high"
    X-Tags: "warning"
---
apiVersion: notification.toolkit.fluxcd.io/v1
kind: Provider
metadata:
  name: ntfy
  namespace: flux-system
spec:
  type: generic
  secretRef:
    name: ntfy-flux
---
apiVersion: notification.toolkit.fluxcd.io/v1
kind: Alert
metadata:
  name: ntfy
  namespace: flux-system
spec:
  providerRef:
    name: ntfy
  eventSeverity: error
  eventSources:
    - { kind: GitRepository, name: "*" }
    - { kind: OCIRepository, name: "*" }
    - { kind: Kustomization, name: "*" }
    - { kind: HelmRelease, name: "*" }
    - { kind: FluxInstance, name: flux }
    - { kind: ResourceSet, name: "*" }
```

Under `multitenant: true` this `Alert` only receives events for objects in `flux-system` (finding 3). Tenant namespaces get their own `Provider`/`Alert` from the ResourceSet, with the Secret copied by `fluxcd.controlplane.io/copyFrom`. `FluxInstance` and `ResourceSet` events are sent by the operator and accepted as event sources (operator monitoring guide).

The Secret contains a Go template; SOPS encrypts the value and Flux doesn't template it, so the braces pass through. Flux's `networkPolicy: true` allows egress from `flux-system` to the internet, so notification-controller reaches ntfy.sh.

### Memory

No new component.

### Differs from spec

Section 13 open item answered: no native provider; generic webhook plus ntfy templating. Alerts must exist per namespace under the lockdown.

### Confidence

High that no native type exists and for the generic/Secret fields. Medium for the ntfy header templating against Flux's event body (documented by ntfy, not tested with Flux).

### Sources

- https://github.com/fluxcd/notification-controller/blob/v1.10.2/docs/spec/v1/providers.md (type table, Generic webhook, Address, HTTP headers example)
- https://github.com/fluxcd/notification-controller/blob/v1.10.2/docs/spec/v1/alerts.md
- https://github.com/fluxcd/notification-controller/blob/v1.10.2/internal/server/event_handlers.go (cross-namespace check, line ~386)
- https://github.com/binwiederhier/ntfy/blob/main/docs/publish.md ("Message templating", inline `X-Template: yes`)
- https://github.com/controlplaneio-fluxcd/flux-operator/blob/v0.65.0/docs/guides/instance/instance-monitoring.md



## P15. Backup status, UpCloud balance and the ZFS alert

### Backup status CronJob

No existing tool turns CloudNativePG and VolSync status into ntfy messages without a metrics stack (kube-state-metrics custom resource state plus Alertmanager is the usual route; section 1 defers monitoring). A small CronJob is the simplest fit.

What to read:

- Barman Cloud plugin v0.16.0, `ObjectStore.status.serverRecoveryWindow.<cluster>`: `firstRecoverabilityPoint`, `lastSuccessfulBackupTime`, `lastFailedBackupTime`. Alert if `lastSuccessfulBackupTime` is older than 26 h or `lastFailedBackupTime` is newer than it. The `Cluster` condition `ContinuousArchiving` shows WAL archiving health.
- VolSync v0.17.0, `ReplicationSource.status`: `lastSyncTime` (last success), `latestMoverStatus.result` (`Successful` or `Failed`), `nextSyncTime`, `conditions`. Alert on `Failed` or a `lastSyncTime` older than 26 h.

Checking age, not only failure, also catches a schedule that never ran.

Shape: a `CronJob` in a platform namespace (e.g. `platform-alerts`), daily after the backup window, image with `kubectl`, `jq` and `curl` (for example `alpine/k8s:<k8s version>`; Bitnami's public kubectl image is no longer maintained), a ClusterRole with `get`/`list` on `objectstores.barmancloud.cnpg.io`, `clusters.postgresql.cnpg.io` and `replicationsources.volsync.backube`, and the ntfy topic and token from a SOPS Secret (its own token, per section 6). Pod Security `restricted` works: `runAsNonRoot`, `seccompProfile: RuntimeDefault`, drop all capabilities. Memory: 32Mi request, 64Mi limit. Needs egress to `ntfy.sh` if the namespace gets a default-deny policy.

### UpCloud balance CronJob

- Endpoint: `GET https://api.upcloud.com/1.3/account` returns `account.credits`. Credits are in **cents**: `upctl` prints `credits/100` and shows "Denied" when the value is ~0, which is what an account without billing rights sees.
- Auth: `Authorization: Bearer ucat_…` (API tokens) or HTTP Basic with an API-enabled (sub)account.
- Tokens: fields `name`, `expires_at` (required, at most 8760 h), `can_create_tokens`, `allowed_ip_ranges`. No read-only or per-service scope. A token in the cluster can do anything the account can.
- Recommendation: a dedicated subaccount with API access and billing visibility but no server or storage rights, and either Basic auth (no expiry) or a token with `allowed_ip_ranges` set to the home IP (`5.103.110.88`). *Verify* in the UpCloud console which subaccount permission exposes `credits`. If tokens are used, the yearly expiry needs a reminder.
- Same CronJob shape as above, daily: `curl -s -H "Authorization: Bearer $TOKEN" https://api.upcloud.com/1.3/account | jq '.account.credits'`, alert below a threshold (e.g. 1000 = €10). Section 11's drill raises the threshold above the balance.
- Alternative: run it in GitHub Actions next to the nightly drift plan, where the UpCloud token already lives in `secrets/ci.sops.yaml`. That puts no account credential in the cluster and still works when the lab is down. Worth considering against the decision log's "an UpCloud balance CronJob".

### ZFS pool alert: on node-1, not in the cluster

The pool `tank` belongs to node-1. Talos sees thin zvols as full-size disks and can't know how full the pool is, and a cluster-side check would need host access the VMs don't have. node-1 already has `ntfy-send` and the `notify@` pattern (`nix/features/alerts.nix`). Add a timer there:

```nix
# in nix/features/alerts.nix, inside the module (ntfy-send is in scope)
systemd.services.zpool-usage = {
  description = "Alert when a ZFS pool passes 80 %";
  serviceConfig.Type = "oneshot";
  path = [ config.boot.zfs.package ];
  script = ''
    zpool list -Hp -o name,capacity | while read -r name cap; do
      if [ "$cap" -ge 80 ]; then
        ${ntfy-send}/bin/ntfy-send "ZFS pool $name at $cap% on ${host}" "$(zpool list "$name")"
      fi
    done
  '';
};
systemd.timers.zpool-usage = {
  wantedBy = [ "timers.target" ];
  timerConfig = { OnCalendar = "hourly"; Persistent = true; };
};
```

It alerts every hour while above 80 %, which is acceptable for a rare event; a state file in `/var/lib` can limit it to one alert per day. For pool faults and scrub results, ZFS's event daemon can call the same script (`services.zfs.zed.settings`, `ZED_NOTIFY_VERBOSE`), as a later step. This moves one bullet from phase 8 to a NixOS PR; it can ship any time.

### Confidence

High: status field names (read at the release tags), `/1.3/account` and cents (upctl source), token fields. Medium: subaccount billing permission, `alpine/k8s` as the image choice. High for placing the ZFS alert on the host.

### Sources

- https://github.com/cloudnative-pg/plugin-barman-cloud/blob/v0.16.0/api/v1/objectstore_types.go
- https://github.com/backube/volsync/blob/v0.17.0/api/v1alpha1/replicationsource_types.go, common_types.go
- https://developers.upcloud.com/1.3/3-accounts/
- https://developers.upcloud.com/1.3/24-api-tokens/
- https://upcloud.com/docs/guides/managing-api-tokens/
- https://github.com/UpCloudLtd/upcloud-cli/blob/main/internal/commands/account/show.go ("Credits are returned in cents")
- Repo: nix/features/alerts.nix, nix/features/zfs.nix

## P16. Internal Gateway DNS

### Answer

Add one record in `tofu/edge/dns.tf`:

```hcl
# Internal Gateway (ADR-0012): reachable only over the tailnet through node-1's subnet route.
resource "cloudflare_dns_record" "internal_wildcard" {
  zone_id = cloudflare_zone.this.id
  name    = "*.int.${local.domain}"   # full name, like the existing records
  type    = "A"
  content = "10.30.0.201"
  ttl     = 1
  proxied = false                     # Cloudflare can't proxy a private address anyway
}
```

Once `*.int` exists, `int.kristianpedersen.dk` becomes an empty non-terminal, so `x.int.kristianpedersen.dk` matches `*.int` and no longer falls through to the apex wildcard (which points at the home IP). `int.kristianpedersen.dk` itself then returns NODATA; nothing needs it.

**DNS-01 for `*.int`: yes.** The challenge record is `_acme-challenge.int.kristianpedersen.dk`, inside the same zone, and the cert-manager token has `DNS Write` on the whole zone. No new token is needed. Let's Encrypt never connects to `10.30.0.201`. Certificate Transparency logs show only `*.int.kristianpedersen.dk`, not the service names.

### DNS rebinding and Tailscale

- Some resolvers drop public answers that point at private addresses (DNS rebinding protection in routers, Pi-hole, dnsmasq `stop-dns-rebind`, Unbound `private-address`). Tailscale documents this exact case. MagicDNS itself (100.100.100.100) doesn't filter, but it forwards public names to the device's upstream resolver unless the tailnet sets global nameservers with "Override DNS servers".
- Check after the record exists: `dig +short x.int.kristianpedersen.dk @192.168.111.1` (the Waoo router) and `@1.1.1.1`. If the router strips the answer, set a global nameserver (for example `1.1.1.1`) with override in the tailnet DNS settings. `tofu/edge` can own that through the Tailscale provider's DNS resources rather than the admin console, which is read-only by convention. Split DNS isn't needed because no lab DNS server exists.
- Clients must accept the `10.30.0.0/24` subnet route: Linux needs `--accept-routes`, macOS has "Use Tailscale subnets", and the iOS and Android apps accept routes by default.
- ADR-0012 already accepts that the record reveals the lab's address plan.

### Differs from spec

Nothing. Add the router rebinding check to phase 8's *Done when* ("reachable over the tailnet") so a phone on home Wi-Fi with Tailscale on is tested too.

### Confidence

High for the record and DNS-01. Medium on whether the Waoo router filters private answers (unknown until tested).

### Sources

- https://tailscale.com/docs/reference/faq/dns-rebinding (formerly kb/1195)
- https://tailscale.com/docs/reference/dns-in-tailscale
- `tofu/edge/dns.tf` (existing record pattern), spec section 13 phase 6 notes on full names and `ttl`
- https://cert-manager.io/docs/configuration/acme/dns01/cloudflare/

## P17. Memory against the budget

### Answer

At tuned settings, phase 8 adds about 2.8 GiB of limits on the worker (about 1.4 GiB requested), against 1.6 GB in section 3 for the same components. Most charts set no requests or limits, so every figure below is a value to set, not a default. Without tuning, Envoy Gateway and CrowdSec alone request about 2.2 GiB.

| Component | Chart default (memory) | Suggested request / limit | Idle estimate | Section 3 line |
|---|---|---|---|---|
| Flux Operator | 64Mi / 1Gi | 64Mi / 256Mi | 40–60 MiB | in "Flux 0.3 GB" (cp) |
| Flux controllers (4) | 64Mi each; `size: small` limits 512Mi on kustomize/helm, 1Gi on the others | keep; cap source and notification at 256Mi | 200–350 MiB total | 0.3 GB on cp |
| cert-manager (3 pods) | none | 32Mi / 64Mi each | 75–135 MiB | 0.1 GB |
| Envoy Gateway controller | 256Mi / 1Gi | 128Mi / 256Mi | | 0.3 GB for all of Envoy Gateway |
| Envoy proxy, 2 Gateways | 512Mi each, no limit, plus 32Mi shutdown-manager | 96Mi / 192Mi each, shutdown-manager 16Mi / 32Mi | | (same line) |
| Longhorn (trimmed to 1 replica each) | none | no hard limit on manager or instance-manager (an OOM kill detaches every volume) | 350–550 MiB | 0.7 GB |
| snapshot-controller | none | 16Mi / 64Mi | 15–30 MiB | not listed |
| VolSync operator | 64Mi / 1Gi | 64Mi / 128Mi | 40–60 MiB | 0.1 GB |
| CloudNativePG operator | none (example 100Mi / 200Mi) | 100Mi / 200Mi | 60–120 MiB | 0.1 GB |
| Barman Cloud plugin | none | 32Mi / 64Mi | 20–40 MiB | not listed |
| CrowdSec LAPI | 500Mi = limit | 128Mi / 256Mi | | 0.3 GB for CrowdSec |
| CrowdSec agent (worker only) | 250Mi = limit | 128Mi / 192Mi | | (same line) |
| Envoy bouncer | 128Mi limit | 32Mi / 64Mi | | (same line) |
| Backup and balance CronJobs | none | 32Mi / 64Mi, minutes per day | | not listed |
| `hello` test project | | small preset | | removed after phase 8 |

Sum of suggested limits on the worker, excluding Flux and Longhorn's uncapped pods: about 2.1 GiB; with Longhorn at its 0.7 GB line, about 2.8 GiB.

### Against the worker

- Spike 2: the worker sees 8,347 MiB; Talos, kubelet and Cilium use 692 MiB idle, leaving about 7.6 GiB. The task's working figure is about 7 GiB for apps and platform.
- Phase 9 to 11 apps in section 3: Authentik 1.5, Immich ML 1.5, Immich server 1, `immich-db` 0.75, `authentik-db` 0.5, Valkey 0.1 = 5.35 GB, plus one Barman sidecar per database (64Mi request each suggested).
- 5.35 + 2.8 ≈ 8.2 GiB of limits against 7 to 7.6 GiB. If the Flux controllers also run on the worker (item 26 at the top), add another 0.3 to 0.5 GiB in use.
- Requests are lower (about 1.4 GiB for phase 8), so pods schedule. The risk is the sum of real use at peak, during an Immich upload plus the nightly restic run (100–500 MiB for the mover).

### What to tune down, in order

1. Move the Flux controllers to talos-cp-1 as section 3 intends: a `FluxInstance` `kustomize.patches` entry adding a toleration for `node-role.kubernetes.io/control-plane` and a nodeSelector for it. Spike 2 left 552 MiB free on the control plane.
2. Set explicit resources on Envoy Gateway (controller and both proxies) and CrowdSec. These are the two largest overruns.
3. Trim Longhorn replicas to 1 everywhere (P7).
4. Lower the Flux Operator limit to 256Mi.
5. Measure with `kubectl top pods -A` after each PR, then rewrite section 3's table with real numbers at the phase 9 baseline, as the spec already plans.

### Confidence

Medium. Chart defaults are read from values at the tags (high). Idle figures are estimates from typical installs (low to medium). The cilium-envoy DaemonSet is probably already inside spike 2's 692 MiB, because spike 2 installed Cilium 1.20.5 with default values (medium).

## P18. Pull request split and order

Each PR leaves the cluster working and has its own check. The Flux PRs only add to `flux/`, except where `tofu/platform` or `tofu/edge` is named. Push to `main` only through merged PRs, so each step reconciles before the next.

| # | PR | Contents | Check before the next PR |
|---|---|---|---|
| 1 | `tofu/edge`: DNS and token | `*.int.kristianpedersen.dk` A record to 10.30.0.201 (P16); `Zone Read` added to cert-manager's token (P5) | `dig +short x.int.kristianpedersen.dk @1.1.1.1` returns 10.30.0.201; the token shows both permissions |
| 2 | Flux skeleton and Cilium adoption | `flux/clusters/home/` Kustomizations `infra-controllers` and `infra-configs` (with `dependsOn`, `wait`, `serviceAccountName`, `decryption`); Cilium `OCIRepository`, `HelmRelease` with `releaseName: cilium`, `storageNamespace: kube-system`, values via `configMapGenerator` from the existing `values.yaml`, drift detection `warn`, prune disabled (P1, P2) | `flux get hr -n flux-system cilium` Ready; `helm -n kube-system history cilium` shows revision 2 by helm-controller; Cilium pods kept their age (no restart) |
| 3 | Flux Operator from Git and multi-tenancy | operator `HelmRelease` with a shared values file (`multitenancy.enabled: true`, `web.enabled: false`, 256Mi limit); the same file passed to the bootstrap module in `tofu/platform`; `FluxInstance` `cluster.multitenant: true`, `tenantDefaultServiceAccount`, and the control-plane toleration for Flux (P1, P3, P17) | `flux get all -A` all Ready; a Kustomization without `serviceAccountName` in a test namespace fails; Flux pods on talos-cp-1 |
| 4 | LB-IPAM and L2 | `CiliumLoadBalancerIPPool` (10.30.0.200–220, namespace selector) and `CiliumL2AnnouncementPolicy` (worker only) in `infra-configs` (P6) | A throwaway `LoadBalancer` Service in an allowed namespace gets an IP and answers from node-1; one in a tenant-like namespace stays pending |
| 5a | cert-manager | controller `HelmRelease` (namespace created by Flux); ClusterIssuers for staging and production | cert-manager pods Ready |
| 5b | `tofu/platform`: Cloudflare token Secret | `kubernetes_secret_v1` in `cert-manager` with `data_wo` (decision log) | A staging Certificate for a test name goes Ready |
| 6 | Envoy Gateway and both Gateways | Envoy Gateway with CRDs, the `GatewayClass`, a shared and two per-Gateway `EnvoyProxy` objects, two Gateways, two wildcard Certificates (production), a `ClientTrafficPolicy`, and a test HTTPRoute (P4, P5) | Public Gateway holds 10.30.0.200 and internal 10.30.0.201; `curl` from node-1 gets the test page with a valid certificate; internal hostname works over the tailnet |
| 7 | Longhorn and snapshots | Longhorn (trimmed, worker only, `longhorn-system` privileged), snapshot-controller, StorageClass and `VolumeSnapshotClass` with `type: snap`, Longhorn UI route on the internal Gateway (P7, P8) | A test PVC binds; a `VolumeSnapshot` becomes `readyToUse`; UI loads at `longhorn.int…` |
| 8 | Data operators | VolSync, CloudNativePG, the Barman Cloud plugin in `cnpg-system` (P9, P10) | CRDs present, pods Ready, plugin certificates issued |
| 9 | CrowdSec | CrowdSec (namespace privileged, agent on the worker reading the public Envoy logs), the bouncer, and the `SecurityPolicy` on the public Gateway (P11) | `cscli decisions list` works; a short decision for 10.30.0.1 (node-1's address on `labbr0`) makes `curl` from node-1 to the public Gateway return 403, then delete it |
| 10 | Platform policies | hostname `ValidatingAdmissionPolicy`, source allowlist, cluster-wide default-deny and DNS rules, the SecurityPolicy guard (P12) | A route with a foreign hostname is rejected in a test namespace; a disallowed `OCIRepository` URL is rejected |
| 11 | Tenant machinery | `flux/tenants/` `ResourceSet` template and `tenants.yaml` with the `hello` project; the `tenants` Kustomization in `flux/clusters/home/` (P13) | `hello` comes up with namespace, quota, LimitRange, policies and Alert, and answers on the internal Gateway over the tailnet |
| 12 | Alerts | ntfy `Provider` and `Alert`s, the backup-status CronJob (P14, P15); the balance check as decided | A broken test Kustomization sends an ntfy message |
| 13 | `nix/`: ZFS pool alert | systemd timer in `nix/features/alerts.nix` (P15) | Raising the threshold below current use sends an alert |

PR 13 and PR 1 don't depend on the cluster and can go first. Phase 9 repeats the ban test from outside.

Confidence: medium. The order follows the dependencies found above (cert-manager before the plugin and the Gateways' certificates, Longhorn before CrowdSec's PVCs, multi-tenancy before tenants); the checks are the spec's *Done when* split per PR.
