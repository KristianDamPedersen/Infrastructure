# Phase 7 research: tofu/cluster and tofu/platform

Checked 2026-12-24 against primary sources: GitHub release tags, provider and project source at those tags, and upstream docs. Nothing has been tested in a cluster unless an item says so. Each item lists its sources and a confidence level.

> These notes record the research behind phase 7 as it stood on 2026-12-24. The spec (section 10, phase 7, and section 13) holds the decisions; where the two differ, the spec wins. Examples are untested sketches, and Talos stays on v1.14.x (see the appendix).

Owner decisions recorded during the research: **A1 = Flux Operator**, and **A2 = two roots**: `cluster` (image, VMs, Talos, kubeconfig output) and `platform` (Cilium, Flux Operator and FluxInstance, the `sops-age` Secret, Secrets from `edge`).

## Versions checked

| Component | Version | Notes |
|---|---|---|
| Talos 1.14 line | v1.14.9 (2026-12-22) | Kubernetes 1.37. Still patched. |
| Talos latest | v1.15.0 (2026-12-23) | Kubernetes 1.38. See the appendix. |
| siderolabs/talos provider | v0.12.0 stable (Talos machinery v1.14.0); v0.13.0-beta.1 for 1.15 | Stay on Talos 1.14.x with provider 0.12.0 for now. |
| lxc/incus provider | v1.2.1 (2026-10-14) | `main` has unreleased changes (`timeouts`, `target` moves instead of replacing). |
| Incus | v7.8.0 (2026-12-18) | |
| OpenTofu | v1.13.13 (2026-12-22) | No deferred actions. |
| Cilium | v1.20.6 (2026-12-17) | Spikes used 1.20.5. |
| Longhorn | v1.13.1 (2026-12-15) | |
| Flux | v2.10.2 (helm-controller v1.7.3 with Helm v4.3.3; kustomize-controller v1.10.3 with age v1.3.2, sops v3.13.3) | |
| Flux Operator | v0.65.0; charts `flux-operator` and `flux-instance` 0.65.0; bootstrap module v0.11.0 | |
| fluxcd/flux provider | v1.10.2 | |
| hashicorp/helm provider | v3.3.0 (embeds Helm v3.20.2) | |
| hashicorp/kubernetes provider | v3.6.0 | |
| cloudflare provider | v5.30.0 | |

## Where findings differ from the plan or the spikes

1. **qemu-guest-agent does nothing under Incus (C3).** It waits for the virtio-serial port `org.qemu.guest_agent.0`, which Incus never creates. Incus only exposes its own `org.linuxcontainers.incus` channel and vsock. The extension is harmless but useless. The owner should decide whether to drop it.
2. **Longhorn on Talos 1.14 needs no kubelet `extraMounts` (B1).** That field has no equivalent in the 1.14 format, and Talos mounts `/var/mnt` into the kubelet already. The Longhorn docs page is out of date on this. `/var/mnt/longhorn` (a user volume named `longhorn`) is still the right path. `longhorn-system` needs `pod-security.kubernetes.io/enforce=privileged`.
3. **Static IPs (C2):** there is no `StaticAddress` or `RouteConfig` document. Addresses and routes go inside `LinkConfig`, DNS in `ResolverConfig`, the hostname in `HostnameConfig`. Mixing these documents with the old `machine.network` fields is rejected.
4. **Incus provider (B2/B3):** `content_type = "iso"` doesn't exist. An ISO is imported with `incus_storage_volume.source_file` ending in `.iso`. The provider can't download a URL, so CI needs a `curl` plus sha256 step. `wait_for_network` is gone (use `wait_for`, and leave it out for Talos). `8.5GiB` is rejected: write `8704MiB`. Pick `320GiB` or `320GB` on purpose.
5. **CI cert in the Incus preseed breaks the preseed unit (A3).** `certificates` is a valid preseed key, but a second apply returns 409. `incus-preseed.service` re-runs on every switch and boot, so it would fail every time after the first. Use an idempotent oneshot instead.
6. **Flux Operator from OpenTofu (A1):** upstream now recommends the `controlplaneio-fluxcd/flux-operator-bootstrap/kubernetes` module, not a pair of `helm_release` resources for `flux-operator` and `flux-instance`. Upstream calls the pair the previous approach, because OpenTofu would fight Flux over the FluxInstance.
7. **Cilium hand-over (B4, A2):** helm-controller adopts an existing release and takes ownership of objects Helm didn't create by default. The HelmRelease needs explicit `releaseName: cilium` and `storageNamespace: kube-system`, or Flux installs a second Cilium. Its values must match exactly. Keep `helm_release.cilium` with `lifecycle { ignore_changes = all }` rather than a `removed` block, so a rebuild from scratch still gets a CNI. Drop `externalIPs.enabled` (C6): it's obsolete since Cilium 1.18.
8. **Post-quantum age key works with Flux (C5).** kustomize-controller v1.9.0+ (sops v3.12+, age v1.3) decrypts `age1pq1…`. No need to fall back to X25519.
9. **State encryption across roots (B5):** the label in `remote_state_data_source "edge"` is the data source name, not its full address. PBKDF2 metadata is stored under the key provider's name, so `cluster` must name the provider that reads `edge` `key_provider.pbkdf2.passphrase`, or set `encrypted_metadata_alias`. The alias string is taken from source and untested. The `platform` root reading `cluster` has the same issue. PR plan jobs need both passphrases.
10. **GitHub Environment (B6):** the repo has no environments yet (`total_count: 0`). Self-approval works while "Prevent self-review" is off. Any job that references the environment waits for approval, `pull_request` included, so plan jobs must not reference it. The apply job's OIDC `sub` becomes `…:environment:cluster`, which the Tailscale credential's ref-based subject won't match.
11. **Cloudflare token from OpenTofu (A4)** is possible (`cloudflare_account_token`). It would give the CI token rights to create tokens, and the new token's value would sit in state. That is a decision for the owner. The spec currently has the cert-manager token made by hand.
12. **ZFS disks are thin (C4).** Every zvol is created sparse (`zfs create -s`). `zfs.reserve_space` doesn't apply to zvols. 365 GB on 454 GB free reserves nothing, so add a quota or alert on the pool.
13. **Talos provider (C1):** pin `talos_version = "v1.14"`. Put the Image Factory installer image in `UnattendedInstallConfig`: `ghcr.io/siderolabs/installer` is no longer published. `apply_mode = "staged_if_needing_reboot"` resolves to `auto` on 1.14+. The new `talos_machine`/`talos_cluster` resources are worth a look.

## B1. Talos + Longhorn

### Answer
- The extension names for 1.14.9 have not changed: `siderolabs/iscsi-tools` (v0.2.0), `siderolabs/util-linux-tools` (2.42.2) and `siderolabs/qemu-guest-agent` (11.1.1). I confirmed all three in the Image Factory list for v1.14.9.
- Give the second disk a `UserVolumeConfig` document named `longhorn`. Talos mounts it at `/var/mnt/longhorn`. Both the Longhorn docs and the Talos docs expect that path, set through `defaultSettings.defaultDataPath`.
- **Talos 1.14 has no kubelet `extraMounts`.** The v1alpha1 field `.machine.kubelet.extraMounts` is deprecated and has no equivalent in the multi-document config. The Longhorn docs page (1.13.1, and the 1.14.0-dev page) still shows the old `machine.kubelet.extraMounts` snippet. That snippet is out of date for a 1.14 multi-document config. You don't need it: Talos bind-mounts `/var/mnt` into the kubelet automatically (`rbind,rslave,ro`, in kubelet.go since user volumes arrived in 1.10). The Talos Longhorn guide and Talos's own 1.14 CI Longhorn suite use no extra mounts.
- Pod Security: `longhorn-system` needs `enforce: privileged`. There are two ways to get it. One is the namespace label `pod-security.kubernetes.io/enforce=privileged`, which both the Talos and Longhorn docs use. The other is a PodSecurity exemption in `KubeAdmissionControlConfig`, which Talos CI uses.
- Longhorn current version: **v1.13.1**.

### Details

UserVolumeConfig for the whole 320 GB second disk (apiVersion `v1alpha1`, kind `UserVolumeConfig`):

```yaml
apiVersion: v1alpha1
kind: UserVolumeConfig
name: longhorn                 # mount: /var/mnt/longhorn, partition label u-longhorn
provisioning:
  diskSelector:
    match: '!system_disk && disk.size > 300u * GB'
  grow: true                   # with no maxSize: take the whole disk
  minSize: 100GB
filesystem:
  type: xfs                    # default
```

- `volumeType` defaults to `partition`. The Talos docs say: "If you want to consume the entire disk with partitioning support, use a `partition` user volume instead and set `grow: true` without specifying `maxSize`." Use `volumeType: disk` only when the selector picks one device stably; it also forbids `minSize`/`maxSize`/`grow`.
- Selector options. The `disk.size` form is the documented CEL syntax (`disk.size > 120u * GB`). Incus names the QEMU disk serial `incus_<device-name>` (from `qemuDev["serial"]` in Incus `driver_qemu.go`). That means `disk.serial == "incus_longhorn"` should also work if the Incus disk device is named `longhorn` (medium confidence; check with `talosctl get disks`). The Talos guide's `disk.transport == 'nvme'` does not fit, because Incus attaches disks as `virtio-scsi` by default.
- Mount options: user volumes mount `nosuid,nodev,noexec` by default (`mount.secure: true`). Talos CI runs Longhorn V1 with the default setting. Longhorn's engine binaries stay under `/var/lib/longhorn` on EPHEMERAL, which is executable in 1.14 ("fix: drop noexec for KUBELET, EPHEMERAL and CRI").
- What Talos CI uses for Longhorn on release-1.14 (`hack/test/patches/longhorn*.yaml`, `longhorn-engine-values.yaml`): a `UserVolumeConfig name: longhorn` (`volumeType: directory` in CI), Helm `defaultSettings.defaultDataPath: /var/mnt/longhorn`, and this control-plane patch:

```yaml
apiVersion: v1alpha1
kind: KubeAdmissionControlConfig
name: PodSecurity
configuration:
  exemptions:
    namespaces:
      - longhorn-system
```

  If you go this way, list `kube-system` too. I did not verify whether list merging in the `Unstructured` `configuration` replaces the default list or appends to it. The namespace label avoids the question.
- Helm values for one worker: `defaultSettings.defaultDataPath=/var/mnt/longhorn`, `persistence.defaultClassReplicaCount=1`, `defaultSettings.defaultReplicaCount=1`. The default of 3 replicas cannot be scheduled on one storage node.
- Longhorn's page says a `VolumeConfig` that caps EPHEMERAL is "recommended", because then you don't need to set `storageReservedPercentageForDefaultDisk`. That advice matters less here, because Longhorn data lives on its own disk.
- Talos 1.14 workload isolation (`SecurityProfileConfig workloadIsolation: true` is generated by default) breaks the in-tree kubelet iSCSI volume plugin. Longhorn is a CSI driver, and Talos 1.14 CI runs it, so this does not affect Longhorn.
- One open Longhorn issue: #14097, "Validate configurable Longhorn host path on Talos v1.14", is still open. It is about moving `/var/lib/longhorn` (engine binaries) to `/var/mnt`. The default layout does not depend on it.

### Differs from plan
- Don't add kubelet `extraMounts`, even though the Longhorn docs show them. Talos 1.14 multi-document config has no such field.
- Setting the Pod Security label (or exemption) is a required step, because the plan enforces `baseline`.
- Longhorn version: use 1.13.1.

### Confidence
High for extension names, the UserVolumeConfig format, the path, the missing extraMounts and the PSA requirement. Medium for the exact `diskSelector` against Incus disks and for the `noexec` data path (it matches CI behaviour, but I did not test it).

### Sources
- https://factory.talos.dev/version/v1.14.9/extensions/official
- https://github.com/siderolabs/docs/blob/main/public/kubernetes-guides/csi/longhorn.mdx (docs.siderolabs.com/kubernetes-guides/csi/longhorn)
- https://github.com/siderolabs/docs/blob/main/public/talos/v1.14/configure-your-talos-cluster/storage-and-disk-management/disk-management/user.mdx
- https://github.com/siderolabs/talos/blob/release-1.14/website/content/v1.14/reference/configuration/block/uservolumeconfig.md
- https://github.com/siderolabs/docs/blob/main/public/talos/v1.14/configure-your-talos-cluster/lifecycle-management/upgrading-talos.mdx ("`.machine.kubelet.extraMounts` has no equivalent in the new documents")
- https://github.com/siderolabs/talos/blob/release-1.14/internal/app/machined/pkg/system/services/kubelet.go (UserVolumeMountPoint bind)
- https://github.com/siderolabs/talos/issues/14411 (smira: "With Talos 1.14, there is no way to do kubelet's extra mounts")
- https://github.com/siderolabs/talos/tree/release-1.14/hack/test/patches (longhorn.yaml, longhorn-cp.yaml)
- https://github.com/longhorn/website/blob/master/content/docs/1.13.1/advanced-resources/os-distro-specific/talos-linux-support.md
- https://github.com/longhorn/longhorn/releases/tag/v1.13.1
- https://github.com/longhorn/longhorn/issues/14097
- https://github.com/siderolabs/talos/releases/tag/v1.14.0 (workload isolation, in-tree volume plugins)

## B2. Creating Talos VMs: ISO volume plus empty root disk

### Answer

Yes. The provider can reproduce the spike as it is:

1. `incus_storage_volume` with `source_file = "<local path>.iso"` imports the ISO as a custom volume. When the path ends in `.iso`, the provider calls `CreateStoragePoolVolumeFromISO`. Do not set `content_type = "iso"`: the validator accepts only `filesystem` or `block`, and `content_type` conflicts with `source_file`. Incus sets the content type to `iso` itself, and the provider reads it back as computed.
2. `incus_instance` with `type = "virtual-machine"` and no `image`. `image` is optional. With no `image`, `source_file` or `source_instance`, the provider creates the instance with `source.type = "none"`. This is the API equivalent of `incus init --empty`. `running = true` works for VMs: issue #343 / PR #346 removed the old "running must be false" check. Containers still need `running = false`.
3. Attach the ISO volume as a `disk` device with `boot.priority = "10"`. Override `root` with `boot.priority = "20"`. A higher value boots first, so the empty root disk falls through to the ISO, as in the spike.

The provider cannot download a URL. `source_file` (on both `incus_storage_volume` and `incus_image`) is opened with `os.Open` on the machine running `tofu`. In CI the ISO must already be on the runner. Use a workflow step before `tofu apply`:

```yaml
- name: Fetch Talos ISO
  run: |
    curl -fsSLo talos-v1.14.9-metal-amd64.iso \
      "https://factory.talos.dev/image/${SCHEMATIC}/v1.14.9/metal-amd64.iso"
    echo "${TALOS_ISO_SHA256}  talos-v1.14.9-metal-amd64.iso" | sha256sum -c -
```

Do not use the `http` data source for this. The response body (about 100+ MB, base64) would be stored in state.

`incus_image` cannot pull from Image Factory either. `source_image` needs an Incus, simplestreams or OCI remote, and `source_file` needs an Incus unified or split image, not a raw disk.

### Example HCL

```hcl
variable "talos_version" { default = "v1.14.9" }

resource "incus_storage_volume" "talos_iso" {
  name        = "talos-${var.talos_version}-iso"
  pool        = "local"
  source_file = "${path.root}/talos-${var.talos_version}-metal-amd64.iso"

  lifecycle {
    create_before_destroy = true
  }
}

resource "incus_instance" "talos_cp_1" {
  name    = "talos-cp-1"
  type    = "virtual-machine"   # default is "container"
  running = true
  # no image: creates an empty VM (source type "none")

  config = {
    "limits.cpu"          = "2"
    "limits.memory"       = "2GiB"
    "security.secureboot" = "false"
  }

  device {
    name = "talos-iso"
    type = "disk"
    properties = {
      pool            = "local"
      source          = incus_storage_volume.talos_iso.name
      "boot.priority" = "10"
    }
  }

  device {
    name = "root"
    type = "disk"
    properties = {
      path            = "/"
      pool            = "local"
      size            = "20GiB"
      "boot.priority" = "20"
    }
  }

  device {
    name = "eth0"
    type = "nic"
    properties = {
      network        = "labbr0"
      "ipv4.address" = "10.30.0.10"
    }
  }
}
```

Notes:

- `source_file` is `RequiresReplace`. A new path replaces the volume. Put the Talos version in both the file name and the volume name, and use `create_before_destroy`. Incus will not delete a volume that an instance still uses, so the new volume must exist and be attached first. The provider does not track file content: a new ISO at the same path changes nothing.
- The ISO is used only for the first install. After install, Talos upgrades through `talosctl upgrade`, so the ISO device can stay attached (the root disk boots first) or be removed later.

### Image Factory formats and nocloud

- Talos v1.15.0 `pkg/machinery/platforms/platforms.go` has no Incus or LXD platform, and Image Factory offers no Incus image format. The URLs `metal-amd64.iso`, `nocloud-amd64.raw.xz` and `metal-amd64.raw.zst` all return HTTP 200 for v1.15.0. The metal disk image is `.raw.zst`, not `.raw.xz`.
- The Incus cluster-api provider (capn) Talos template uses this flow: download `nocloud-amd64.raw.xz`, `unxz`, `qemu-img convert` to qcow2, write a `metadata.yaml` tarball, then `incus image import metadata.tar.gz rootfs.qcow2`. In OpenTofu that becomes `incus_image { source_file = { data_path, metadata_path } }`, with the conversion done in a CI step.
- Talos nocloud reads a disk with the label `cidata`/`CIDATA`. `user-data` is the Talos machine config, and `network-config` (version 1 in the docs example) sets networking. An Incus `cloud-init:config` disk device (`source = "cloud-init:config"`) builds that seed from `cloud-init.user-data` and `cloud-init.network-config`. This should work with Talos, but I have not tested it. It would let OpenTofu inject the machine config and a static IP at first boot. It is a larger change than the spike: image conversion in CI, and machine config in instance config, where it is visible to anyone who can read the instance. Not recommended for now. Stay with the ISO plus the DHCP reservation from `ipv4.address`.

### Differs from plan

- `content_type = "iso"` is not a valid argument. ISO import comes from `source_file` ending in `.iso`.
- The provider cannot fetch the Image Factory URL. CI needs a download step.
- Talos v1.15.0 is out (2026-12-23). The plan says v1.14.x.
- The metal raw image suffix is `.raw.zst`. Nocloud is still `.raw.xz`.

### Confidence

High for the provider behaviour (read from source). Medium for nocloud with `cloud-init:config` (not tested).

### Sources

- https://github.com/lxc/terraform-provider-incus/releases/tag/v1.2.1
- https://github.com/lxc/terraform-provider-incus/blob/v1.2.1/docs/resources/instance.md
- https://github.com/lxc/terraform-provider-incus/blob/v1.2.1/docs/resources/storage_volume.md
- https://github.com/lxc/terraform-provider-incus/blob/v1.2.1/docs/resources/image.md
- https://github.com/lxc/terraform-provider-incus/blob/v1.2.1/internal/instance/resource_instance.go (`Create`, `createInstanceWithoutImage`)
- https://github.com/lxc/terraform-provider-incus/blob/v1.2.1/internal/storage/resource_storage_volume.go (`importStoragePoolVolume`)
- https://github.com/lxc/terraform-provider-incus/issues/343, https://github.com/lxc/terraform-provider-incus/pull/346, https://github.com/lxc/terraform-provider-incus/pull/257
- https://github.com/siderolabs/talos/blob/v1.15.0/pkg/machinery/platforms/platforms.go
- https://capn.linuxcontainers.org/reference/templates/talos.html
- https://docs.siderolabs.com/talos/v1.13/platform-specific-installations/cloud-platforms/nocloud.md

## B3. NIC address, root size, second disk, config keys

### Answer

- **Profile device override works.** The provider sends `device` blocks as instance-local devices. Incus merges them over profile devices by name, and a local device with the same name replaces the profile device completely, keys included. The provider reads back only local devices (`instance.Devices`, not `ExpandedDevices`), so profile devices cause no drift. The override must be a full definition: `eth0` needs `type = "nic"` and `network = "labbr0"` as well as `ipv4.address`, and `root` needs `path = "/"` and `pool = "local"` as well as `size`. This is what `incus config device override` does when it copies the profile device.
- **`ipv4.address`** on a NIC on the managed bridge `labbr0` creates a DHCP reservation. Talos uses DHCP by default, so it gets 10.30.0.10.
- **Second disk:** create `incus_storage_volume` with `content_type = "block"` and `config = { size = "320GiB" }`. Attach it as a `disk` device with `pool` and `source` and no `path`: block volumes attach to VMs as raw disks. Use `320GiB` or `320GB` on purpose. They differ by about 7%.
- **Config keys** are a `map(string)`: `limits.cpu`, `limits.memory`, `security.secureboot`. Incus parses sizes as integers only (`units.ParseByteSizeString` uses `strconv.ParseInt`). **`8.5GiB` is invalid: use `8704MiB`.**
- **Waiting:** `wait_for_network` does not exist in provider v1.x. It was replaced by repeatable `wait_for { type = "agent" | "cloud-init" | "delay" | "ipv4" | "ipv6" | "ready" }` blocks. With no `wait_for` block the provider only starts the VM and returns. Talos has no Incus agent, so omit `wait_for` (or at most use `type = "delay"`).
- **`running`** defaults to `true`. Keep it. If Talos is shut down from inside, the next apply starts the VM again.

### Example HCL (worker)

```hcl
resource "incus_storage_volume" "talos_w_1_longhorn" {
  name         = "talos-w-1-longhorn"
  pool         = "local"
  content_type = "block"
  config = {
    size = "320GiB"
  }
}

resource "incus_instance" "talos_w_1" {
  name = "talos-w-1"
  type = "virtual-machine"

  config = {
    "limits.cpu"          = "4"
    "limits.memory"       = "8704MiB"   # 8.5 GiB; "8.5GiB" is rejected
    "security.secureboot" = "false"
  }

  device {
    name = "root"
    type = "disk"
    properties = {
      path            = "/"
      pool            = "local"
      size            = "20GiB"
      "boot.priority" = "20"
    }
  }

  device {
    name = "eth0"
    type = "nic"
    properties = {
      network        = "labbr0"
      "ipv4.address" = "10.30.0.11"
    }
  }

  device {
    name = "longhorn"
    type = "disk"
    properties = {
      pool   = "local"
      source = incus_storage_volume.talos_w_1_longhorn.name
    }
  }

  device {
    name = "talos-iso"
    type = "disk"
    properties = {
      pool            = "local"
      source          = incus_storage_volume.talos_iso.name
      "boot.priority" = "10"
    }
  }
}
```

### Issues with overriding profile devices

None found in v1.2.1. Points to watch:

- `profiles` defaults to `["default"]` when null. `[]` means no profile.
- `device` is a set. Changing one property shows a remove plus an add of that device in the plan, but it is a single in-place `UpdateInstance` call.
- Set `type = "virtual-machine"`. The default is `container`.

### Differs from plan

- `wait_for_network` is not an argument. Omit `wait_for` for Talos.
- 8.5 GiB must be written as `8704MiB`.

### Confidence

High (provider and Incus source). Medium that the block volume shows up in Talos as a plain virtio/SCSI disk Longhorn can use. That is standard for Incus VMs, but I did not test it.

### Sources

- https://github.com/lxc/terraform-provider-incus/blob/v1.2.1/docs/resources/instance.md
- https://github.com/lxc/terraform-provider-incus/blob/v1.2.1/internal/instance/resource_instance.go (`Update`, `SyncState`)
- https://github.com/lxc/incus/blob/v7.8.0/shared/units/units.go (`ParseByteSizeString`)
- https://linuxcontainers.org/incus/docs/main/reference/devices_nic/
- https://linuxcontainers.org/incus/docs/main/reference/devices_disk/

## B4. Adopting a pre-installed Cilium with a Flux HelmRelease

### Answer

Yes. helm-controller adopts an existing Helm release when the HelmRelease resolves to the same release name and storage namespace. On the first reconcile the HelmRelease has no `.status.history`, so the controller classifies the release as `Unmanaged` ("found existing release in storage"), clears history and runs a Helm **upgrade**. It does not check the chart name, it does not look for `helm.toolkit.fluxcd.io/*` labels on the release, and there is no "release was not created by helm-controller" error.

Resources that Helm did not create (no `meta.helm.sh/release-name` annotations, e.g. from Talos `inlineManifests`) are also adopted: current helm-controller passes Helm's take-ownership flag on install and upgrade by default. The opt-out fields are `.spec.install.disableTakeOwnership` and `.spec.upgrade.disableTakeOwnership` (default `false`). There is no `takeOwnership: true` field to set; it is on unless you disable it. `.spec.install.strategy` exists but controls retry/remediation (`RemediateOnFailure` or `RetryOnFailure`), not ownership.

helm-controller uses Helm v4 (v4.3.3 in Flux v2.10.2).

### Details

Code path (helm-controller v1.7.3):

- `internal/reconcile/state.go`, `DetermineReleaseState`: if a release exists in storage and `req.Object.Status.History.Len() == 0`, it returns `ReleaseStatusUnmanaged`.
- `internal/reconcile/atomic_release.go`: `case ReleaseStatusUnmanaged:` logs "release not managed by controller", calls `ClearHistory()`, returns `NewUpgrade(...)`.
- `internal/action/verify.go`, `ReleaseTargetChanged`: compares storage namespace, release namespace, release name and chart name only against `status.history`. With empty history it returns "no change", so a chart-name mismatch does not trigger an uninstall on adoption. After adoption, a chart-name change uninstalls and reinstalls unless `.spec.upgrade.chartNameChangeStrategy: InPlaceUpdate`.
- `internal/action/upgrade.go`: `upgrade.TakeOwnership = !obj.GetUpgrade().DisableTakeOwnership`; `upgrade.ResetValues = !obj.GetUpgrade().PreserveValues`. Values come only from the HelmRelease; whatever OpenTofu set is dropped unless repeated.
- `internal/action/install.go`: `install.TakeOwnership = !obj.GetInstall().DisableTakeOwnership`. When no release exists (the inlineManifests case), the install adopts the existing objects.
- Upgrade apply method is `ServerSideApply = "auto"`: it follows the previous release's apply method. A release created by the OpenTofu helm provider (Helm 3 library, client-side apply) stays client-side on upgrade. New releases default to server-side apply unless the `UseHelm3Defaults` feature gate is on.

Name and namespace traps (from the HelmRelease v2 spec):

- `.spec.releaseName` defaults to `[<targetNamespace>-]<name>`. A HelmRelease `cilium` with `targetNamespace: kube-system` would look for `kube-system-cilium` and install a second Cilium. Set `releaseName: cilium` explicitly.
- `.spec.storageNamespace` defaults to the HelmRelease's namespace. If the HelmRelease lives in `flux-system`, set `storageNamespace: kube-system`.
- Changing release name, target namespace or storage namespace after install uninstalls the old release first. For a CNI that means an outage.

Example:

```yaml
apiVersion: helm.toolkit.fluxcd.io/v2
kind: HelmRelease
metadata:
  name: cilium
  namespace: flux-system
spec:
  interval: 30m
  releaseName: cilium
  targetNamespace: kube-system
  storageNamespace: kube-system
  chartRef:
    kind: OCIRepository
    name: cilium            # oci://quay.io/cilium/charts/cilium, tag 1.20.6
  values: {}                # must match the values OpenTofu used, or Cilium is reconfigured on hand-over
```

Talos `inlineManifests` behaviour (Sidero docs): Talos reconciles them "on every boot, on every failure to apply, and on every change", but "only creates new resources. Once created, Talos never edits or deletes resources." So after Flux takes over, Talos will not fight Flux, but it will recreate any inlined object that Flux later deletes or renames. Take Cilium out of `inlineManifests` once Flux owns it.

### Differs from plan

- No special adoption field is needed. Take-ownership is on by default.
- The HelmRelease must set `releaseName` and `storageNamespace` explicitly, or it installs a duplicate release.
- HelmRelease values replace the OpenTofu values on the first upgrade (`ResetValues`). Copy them exactly.
- Talos v1.14 Cilium docs: disable Flannel with a `KubeFlannelCNIConfig` document using `$patch: delete`. Before v1.14 you used `cluster.network.cni.name: none`. Check the spec uses the v1.14 form.

### Confidence

High for the adoption logic and field names (read from v1.7.3 source and spec). Medium for the inlineManifests hand-over (not tested; based on code plus Talos docs).

### Sources

- https://github.com/fluxcd/helm-controller/blob/v1.7.3/docs/spec/v2/helmreleases.md (sections Release name, Storage namespace, Install configuration, Upgrade configuration)
- https://github.com/fluxcd/helm-controller/blob/v1.7.3/internal/reconcile/state.go
- https://github.com/fluxcd/helm-controller/blob/v1.7.3/internal/reconcile/atomic_release.go
- https://github.com/fluxcd/helm-controller/blob/v1.7.3/internal/action/upgrade.go
- https://github.com/fluxcd/helm-controller/blob/v1.7.3/internal/action/install.go
- https://github.com/fluxcd/helm-controller/blob/v1.7.3/internal/action/verify.go
- https://github.com/fluxcd/helm-controller/blob/v1.7.3/go.mod
- https://github.com/fluxcd/flux2/releases/tag/v2.10.2
- https://docs.siderolabs.com/kubernetes-guides/advanced-guides/inlinemanifests
- https://docs.siderolabs.com/kubernetes-guides/cni/deploying-cilium

## B5. OpenTofu state encryption with `terraform_remote_state`

### Answer

- Latest release is **v1.13.13** (2026-12-22); v1.12.15 shipped the same day. 1.14.0 is unreleased on `main`.
- Block syntax: `remote_state_data_sources { default { method = ... } remote_state_data_source "<name>" { method = ... } }`. Both `default` and the named block also accept a `fallback { method = ... }` block.
- **The label is not the full address.** OpenTofu takes the resource address, strips `data.terraform_remote_state.`, then strips one leading `module.`:
  - `data.terraform_remote_state.edge` → label `"edge"`
  - `data.terraform_remote_state.edge[0]` → `"edge[0]"`
  - `module.net.data.terraform_remote_state.edge` → `"net.edge"`
  - `module.net[1].data.terraform_remote_state.edge` → `"net[1].edge"`
  - With `for_each`, the label takes the rendered address key, for example `edge["a"]`. I infer this from the code and have not tested it. Nested modules keep their inner `module.` segment, so the label is `a.module.b.edge`, also untested.
- PBKDF2 needs only the passphrase to decrypt. Edge writes salt, iterations, key length and hash function into the state's encryption metadata, and the decrypting side reads them from there. The reader's own `iterations` or `salt_length` settings do not affect decryption.
- **There is a catch: metadata is stored under a key named after the key provider.** That key defaults to `key_provider.<type>.<name>`. Edge's provider is `key_provider "pbkdf2" "passphrase"`, so edge's state stores metadata under `key_provider.pbkdf2.passphrase`. When cluster reads edge, its key provider must match that metadata key. There are two ways to do that:
  1. Name cluster's provider for edge `pbkdf2.passphrase` too. Cluster's own provider then needs a different name, such as `pbkdf2.cluster`.
  2. Give the edge-reading provider any name and set `encrypted_metadata_alias = "key_provider.pbkdf2.passphrase"`. I built this from the source, not the docs. Test it on a plan before relying on it.
  The alias can also be fixed on edge's side, but changing edge's metadata key now needs a migration with a `fallback` block. Option 1 is the simplest.
- Variables in the encryption block work as of **1.8.0** ("Allow variables and other static values to be used in encryption configuration", #1728). The values must resolve at `tofu init`, so they cannot reference state, data sources or provider-defined functions.
- Encryption changes in 1.11–1.13:
  - 1.11.0: input variable values can be given again during `apply` "as long as any non-ephemeral variables have the same values as during the planning phase", for configuring encryption (#1998). This matters for CI apply with a saved plan: pass the passphrase vars to apply as well.
  - 1.11/1.12: JSON-syntax fixes, Azure key provider arguments, an OpenBao hardening fix.
  - 1.12: `key_provider "external"` now consistently receives `null` when only an encryption key is requested.
  - 1.13: new arguments for gcp_kms (`additional_authenticated_data`), aws_kms (`encryption_context`) and openbao (`associated_data`). `tofu init -backend=false` skips reading local encrypted state.
  - 1.12.15 and 1.13.13: a fix for a panic on invalid encryption config.
  - The `external` key provider is documented without the "experimental" label (the old anchor is kept).
  - Nothing changed for pbkdf2, `aes_gcm`, `enforced` or `remote_state_data_sources`.

### Example: `tofu/cluster`

```hcl
variable "state_passphrase" {        # cluster's own
  type      = string
  sensitive = true
}
variable "edge_state_passphrase" {   # edge's passphrase, read-only use
  type      = string
  sensitive = true
}

terraform {
  encryption {
    # Cluster's own state and plan
    key_provider "pbkdf2" "cluster" {
      passphrase = var.state_passphrase
    }
    method "aes_gcm" "cluster" {
      keys = key_provider.pbkdf2.cluster
    }

    # Reading edge. The name must equal edge's provider name ("passphrase"),
    # or set encrypted_metadata_alias = "key_provider.pbkdf2.passphrase".
    key_provider "pbkdf2" "passphrase" {
      passphrase = var.edge_state_passphrase
    }
    method "aes_gcm" "edge" {
      keys = key_provider.pbkdf2.passphrase
    }

    state {
      method   = method.aes_gcm.cluster
      enforced = true
    }
    plan {
      method   = method.aes_gcm.cluster
      enforced = true
    }
    remote_state_data_sources {
      remote_state_data_source "edge" {   # label = "edge", not "data.terraform_remote_state.edge"
        method = method.aes_gcm.edge
      }
    }
  }
}

data "terraform_remote_state" "edge" {
  backend = "s3"
  config = {
    bucket = "tofu-state"
    key    = "edge/terraform.tfstate"
    # same endpoint, region and credential settings as the backend block
  }
}
```

Cluster's PR plan job also needs `edge_state_passphrase`, because plan reads the data source.

### Differs from plan

- The spec does not cover the metadata-key collision. If cluster also names its own provider `pbkdf2.passphrase`, it would share the name with the edge reader. Cluster cannot define two providers with the same name, so one of them must be renamed or aliased.
- CI needs both passphrases in `secrets/ci.sops.yaml` for the cluster jobs.

### Confidence

High for the syntax, the label format for plain and indexed data sources, PBKDF2 metadata handling and versions. Medium for the `for_each` and nested-module label strings and for the alias string `key_provider.pbkdf2.passphrase`, which I derived from code and have not run.

### Sources

- https://github.com/opentofu/opentofu/blob/main/website/docs/language/state/encryption.mdx (sections "Remote state data sources", "PBKDF2"); examples `terraform_remote_state*.tf` in `website/docs/language/state/examples/encryption/`
- https://github.com/opentofu/opentofu/blob/main/internal/builtin/providers/tf/provider.go (label derivation, about lines 104–119)
- https://github.com/opentofu/opentofu/blob/main/internal/encryption/keyprovider.go (metaKey, `encrypted_metadata_alias`); `internal/encryption/keyprovider/addr.go` (`key_provider.%s.%s`)
- https://github.com/opentofu/opentofu/blob/main/internal/encryption/keyprovider/pbkdf2/provider.go (decrypts with salt and parameters from metadata)
- https://github.com/opentofu/opentofu/releases (v1.13.13); CHANGELOG.md at tags v1.8.0, v1.11.14, v1.12.15, v1.13.13

## B6. GitHub Environments on a public Free-plan repo

### Answer

- **Required reviewers work on public repos on every plan**, Free included. On Free, Pro and Team they are only available for public repos. Wait timers and deployment branch/tag policies have the same availability.
- **A lone maintainer can approve their own run while "Prevent self-review" is off.** That is the default (`prevent_self_review: false`). With it on, "users who initiate a deployment cannot approve the deployment job, even if they are a required reviewer", which would deadlock a one-person repo. Leave it off. Only one listed reviewer needs to approve, and the limit is six users or teams.
- **Any job that references an environment waits for its protection rules, whatever the trigger, `pull_request` included.** So the PR plan jobs must not use `environment: cluster`, or each PR waits for approval. Environment secrets are only available to jobs that reference the environment, and only after approval. That is fine here: the age key is a repository secret and the plan jobs do not need environment secrets.
- Deployment branch policies are "No restriction", "Protected branches only" or "Selected branches and tags". Set `cluster` to `main` only. A PR job that did reference the environment would then be rejected, not queued.
- If a workflow references an environment that does not exist, GitHub creates it with no protection rules. Create and configure `cluster` before merging the workflow that uses it.
- **The OIDC `sub` changes when a job uses an environment.** For this repo (immutable-ID format) it becomes `repo:KristianDamPedersen@83007788/Infrastructure@1492724618:environment:cluster`. The environment form replaces the `ref:` form, and on PRs it also replaces `pull_request`. A Tailscale credential that matches `...:ref:refs/heads/main` will reject the cluster apply job. Either add a second credential for `...:environment:cluster`, or use a prefix wildcard such as `repo:KristianDamPedersen@83007788/Infrastructure@1492724618:*`. The wildcard is broader: it also matches PR runs.
- API fields for `PUT /repos/{owner}/{repo}/environments/{name}`: `wait_timer`, `prevent_self_review`, `reviewers: [{type: "User", id: <user id>}]`, and `deployment_branch_policy: {protected_branches, custom_branch_policies}` (the two booleans must be opposite).

### Read-only check

`nix run nixpkgs#gh -- api repos/KristianDamPedersen/Infrastructure/environments` returned:

```json
{"total_count":0,"environments":[]}
```

The repo has no environments yet, which matches spec phase 6 ("comes with `tofu/cluster` in phase 7").

### Differs from plan

No conflict. Constraints the spec does not state yet: keep self-review off; keep `environment:` off plan jobs; set a `main`-only branch policy; create the environment before the workflow runs; adjust the Tailscale credential subject for the environment-based `sub`.

### Confidence

High.

### Sources

- https://docs.github.com/en/actions/reference/workflows-and-actions/deployments-and-environments
- https://docs.github.com/en/actions/how-tos/deploy/configure-and-manage-deployments/manage-environments
- https://docs.github.com/en/actions/how-tos/deploy/configure-and-manage-deployments/review-deployments
- https://docs.github.com/en/actions/how-tos/deploy/configure-and-manage-deployments/control-deployments
- https://docs.github.com/en/rest/deployments/environments
- https://docs.github.com/en/actions/reference/security/oidc (environment `sub`, immutable-ID format for repos created after 2026-07-15)
- https://tailscale.com/kb/1581/workload-identity-federation (subject `*` suffix wildcard)

## C1. Talos OpenTofu provider (siderolabs/talos)

### Answer
- Current stable is **v0.12.0**. Its `go.mod` pins `github.com/siderolabs/talos/pkg/machinery v1.14.0`, and the release notes say "Talos sdk: v1.14.0". **It supports Talos 1.14.** For Talos 1.15 there is only v0.13.0-beta.1 (machinery v1.15.0-beta.1); `main` already has v1.15.0.
- v0.12.0 adds two new resources, **`talos_machine`** and **`talos_cluster`**. They are worth a look as alternatives to `talos_machine_configuration_apply` plus `talos_machine_bootstrap`.
- All the names in the plan exist:
  - resources: `talos_image_factory_schematic`, `talos_machine_secrets`, `talos_machine_configuration_apply`, `talos_machine_bootstrap`, `talos_cluster_kubeconfig`, plus the new `talos_machine` and `talos_cluster`
  - data sources: `talos_image_factory_urls`, `talos_image_factory_extensions_versions`, `talos_image_factory_versions`, `talos_image_factory_overlays_versions`, `talos_machine_configuration`, `talos_client_configuration`, `talos_cluster_health`, `talos_cluster_kubeconfig`, `talos_machine_disks`
  - ephemeral resources: `talos_machine_secrets`, `talos_machine_configuration`, `talos_client_configuration`, `talos_cluster_kubeconfig`, `talos_cluster_health`
- `talos_machine_configuration` generates the multi-document config for whichever version contract `talos_version` selects. That is the same code path as `talosctl gen config` (`generate.WithVersionContract`, `bundle.NewBundle`). With `talos_version = "v1.14"` you get 1.14 multi-document output, including `UnattendedInstallConfig`.
- `config_patches` go through Talos `configpatcher.LoadPatches`. Each list element can be a multi-document YAML string, a JSON patch or an RFC6902 YAML patch. `$patch: delete` is accepted (`configloader.WithAllowPatchDelete()`).

### Details

**talos_machine_configuration (data source)**
- Required: `cluster_name`, `cluster_endpoint`, `machine_type` (`controlplane`/`worker`), `machine_secrets`.
- Optional: `config_patches` (list of string), `talos_version`, `kubernetes_version`, `docs`, `examples`.
- When `talos_version` is unset, it defaults to the provider's SDK major.minor (v1.14 for v0.12.0). The docs recommend pinning it, and treat it as a "version contract", separate from the installed Talos version.
- When `kubernetes_version` is unset, it defaults to the SDK's `constants.DefaultKubernetesVersion`. Set it explicitly (for example `1.37.x`).
- Defaults baked in by the provider: install disk `/dev/sda`, installer image from `GenerateInstallerImage()`, cluster discovery on. On 1.14, install settings belong in `UnattendedInstallConfig`, so patch `installer.image` there with the Factory installer URL for your schematic.

**talos_machine_configuration_apply (resource)**
- Required: `node`. Optional: `endpoint`, `client_configuration` (or `client_configuration_wo`), `machine_configuration_input` (or `_wo`), `config_patches`, `apply_mode`, `on_destroy {graceful, reboot, reset}`, `timeouts {create, update, delete}`.
- Read-only: `machine_configuration`, `machine_configuration_hash`, `resolved_apply_mode`.
- `apply_mode` validator: `auto`, `reboot`, `no_reboot`, `staged`, `staged_if_needing_reboot`. Talos 1.14 removed `--mode=reboot` from `talosctl apply-config`. The provider code warns that `staged_if_needing_reboot` "will always resolve to 'auto' on Talos 1.14+ nodes". Use `auto` (the default) or `staged`.
- Maintenance mode: every call first tries an **insecure** TLS client (maintenance mode). If `Disks()` fails, it falls back to the cert-based client (`talosClientOp` in `util.go`). The same `node`/`endpoint` therefore works before and after install. `endpoint` defaults to `node`.
- `on_destroy.reset` wipes STATE and EPHEMERAL. Changes to `on_destroy` need an apply before a destroy picks them up.

**talos_machine (new in v0.12.0, alternative)**
- `node`, `endpoint`, `machine_configuration` (or `_wo`), `client_configuration` (or `_wo`), `image` (installer image; when set, the resource upgrades the OS on change), `drain_on_upgrade`, `kubeconfig` (or `_wo`), `reboot_mode` (`DEFAULT`/`POWERCYCLE`), `ignore_kubernetes_upgrade_drift`, `on_destroy`.
- Unlike `talos_machine_configuration_apply`, whose `Read` is a no-op, it detects drift on refresh: Talos version and config hash.

**talos_machine_bootstrap**: `node` (required), `endpoint`, `client_configuration` (or `_wo`), `timeouts.create`. Can be imported.

**talos_cluster (new, alternative to bootstrap)**: `node` (must be an IP), `kubernetes_version` (required; changing it runs `upgrade-k8s`), `control_plane_nodes`, `endpoint`, `client_configuration`. It completes once etcd, apid and kubelet are healthy. It does not wait for Kubernetes; use `talos_cluster_health` for that.

**talos_cluster_kubeconfig**
- Resource: `client_configuration`, `node` (required); `endpoint`, `certificate_renewal_duration` (default 720h). Outputs `kubeconfig_raw` and `kubernetes_client_configuration {host, ca_certificate, client_certificate, client_key}`.
- Data source: still present; only its `wait` argument is deprecated. Neither the resource nor the data source is deprecated.
- Ephemeral: generates a kubeconfig from `machine_secrets` without a node call, and keeps it out of state. Use it if secrets in state are a concern (OpenTofu 1.11+ supports ephemeral resources).

**talos_cluster_health (data source)**: `client_configuration`, `control_plane_nodes` (IPs), `endpoints` (required); `worker_nodes`, `skip_kubernetes_checks`, `timeouts.read`.

**Image factory**
- `talos_image_factory_schematic`: argument `schematic` (YAML string); output `id`.
- `talos_image_factory_extensions_versions`: `talos_version` (required), `filters.names` or `exact_filters.names`; output `extensions_info[*].name/ref/digest`.
- `talos_image_factory_urls`: `talos_version`, `schematic_id` (required), `platform` (`metal`) or `sbc`, `architecture`, plus `disk_image_format`, added in 0.12.0 (`raw`, `qcow2`, `vhd`, `ova` with an optional `.zst`/`.xz`/`.gz`/`.tar.gz` suffix).
- `urls` attributes: `disk_image`, `disk_image_secureboot`, `iso`, `iso_secureboot`, `installer`, `installer_secureboot`, `initramfs`, `kernel`, `kernel_command_line`, `pxe`, `uki`.
- For Talos 1.14 and later, `ghcr.io/siderolabs/installer` is no longer published. Use `urls.installer` (`factory.talos.dev/metal-installer/<schematic>:<ver>`).

**config_patches with multi-document configs (HCL)**

```hcl
data "talos_machine_configuration" "cp" {
  cluster_name       = "lab"
  cluster_endpoint   = "https://10.30.0.10:6443"
  machine_type       = "controlplane"
  machine_secrets    = talos_machine_secrets.this.machine_secrets
  talos_version      = "v1.14"
  kubernetes_version = "1.37.0"   # pick the patch you test with
  config_patches = [
    yamlencode({ apiVersion = "v1alpha1", kind = "KubeFlannelCNIConfig", "$patch" = "delete" }),
    yamlencode({ apiVersion = "v1alpha1", kind = "KubeProxyConfig", enabled = false }),
    yamlencode({
      apiVersion = "v1alpha1"
      kind       = "UnattendedInstallConfig"
      installer  = { image = data.talos_image_factory_urls.this.urls.installer }
    }),
    file("${path.module}/patches/cp-network.yaml"),   # a multi-doc string ("---" separated) also works
  ]
}
```

- `yamlencode` produces one document per call, so use one list element per document. Or `join("---\n", [...])` them, or pass a file.
- In HCL, quote the `"$patch"` key.

### Differs from plan
- The provider version is 0.12.0. Pin `~> 0.12.0` and don't use the 0.13 betas unless you move to Talos 1.15.
- The new `talos_machine` and `talos_cluster` resources are not in the plan. They take over OS upgrades and k8s upgrades (`upgrade-k8s`) and add drift detection. Raise this with the owner as an option; I have not swapped them in.
- `apply_mode = "staged_if_needing_reboot"` does nothing useful on 1.14.
- `machine.install` patches (as in the provider's own examples) are the legacy format. Use `UnattendedInstallConfig` with a 1.14 contract.

### Confidence
High. Everything above comes from the docs and source at tag v0.12.0.

### Sources
- https://github.com/siderolabs/terraform-provider-talos/releases/tag/v0.12.0
- https://github.com/siderolabs/terraform-provider-talos/releases/tag/v0.13.0-beta.1
- https://github.com/siderolabs/terraform-provider-talos/blob/v0.12.0/go.mod
- https://github.com/siderolabs/terraform-provider-talos/tree/v0.12.0/docs (resources/, data-sources/, ephemeral-resources/)
- https://github.com/siderolabs/terraform-provider-talos/blob/v0.12.0/pkg/talos/talos_machine_configuration_apply_resource.go (apply_mode validator, 1.14 warning)
- https://github.com/siderolabs/terraform-provider-talos/blob/v0.12.0/pkg/talos/util.go (generate, talosClientOp)
- https://github.com/siderolabs/talos/blob/release-1.14/pkg/machinery/config/configpatcher/load.go
- https://github.com/siderolabs/talos/releases/tag/v1.14.0 ("Apply Configuration Modes", "Default Installer Image", "Unattended Install Configuration")

## C2. Static IPs in Talos 1.14 multi-document networking

### Answer
- `.machine.network` is deprecated in its entirety. The interfaces, address, route and DHCP settings move to `LinkConfig` (physical NIC: `addresses`, `routes`, `mtu`, `up`). The other settings move to `DHCPv4Config`/`DHCPv6Config`, `ResolverConfig` (DNS), `HostnameConfig`, `StaticHostConfig` (/etc/hosts) and `LinkAliasConfig` (select a NIC by CEL and give it a stable alias). Logical links have their own kinds: `BondConfig`, `BridgeConfig`, `VLANConfig`, `DummyLinkConfig`, `VethConfig`, `WireguardConfig`, `Layer2VIPConfig`.
- **There is no separate `StaticAddress` or `RouteConfig` document kind.** `RouteConfig` and `AddressConfig` are the item types inside `LinkConfig.routes[]` and `LinkConfig.addresses[]`.
- All of these use `apiVersion: v1alpha1`.
- DHCP: "Default Talos Linux behavior to run DHCP on any physical link is disabled automatically when any link is configured explicitly in the machine configuration." You don't need to disable it yourself. Don't add a `DHCPv4Config`.

### Details

Control-plane network patch (multi-document YAML):

```yaml
apiVersion: v1alpha1
kind: LinkConfig
name: enp5s0
addresses:
  - address: 10.30.0.10/24
routes:
  - gateway: 10.30.0.1          # no destination = default route
---
apiVersion: v1alpha1
kind: ResolverConfig
nameservers:
  - address: 10.30.0.1
---
apiVersion: v1alpha1
kind: HostnameConfig
hostname: talos-cp-1
auto: off                       # needed when patching the default config, which has auto: stable
```

To match the NIC by selector instead of by name, create an alias and use it as the `LinkConfig.name`. The alias must not look like a system name such as `eth0` or `enp…`:

```yaml
apiVersion: v1alpha1
kind: LinkAliasConfig
name: lan0
selector:
  match: mac(link.permanent_addr) == "10:66:6a:00:00:10"
---
apiVersion: v1alpha1
kind: LinkConfig
name: lan0
addresses:
  - address: 10.30.0.10/24
routes:
  - gateway: 10.30.0.1
```

- `HostnameConfig`: `auto` and `hostname` conflict by schema. The Talos hostname doc nevertheless says that when patching the default config you should set both `hostname: …` and `auto: off`.
- Mixing old and new: Talos 1.14's upgrade guide says "a deprecated field and its replacement document are mutually exclusive: a configuration which sets both is rejected." Don't add `machine.network.*` alongside these documents.
- Maintenance-mode tip: before the first apply, the VM gets its address over DHCP from Incus dnsmasq. Incus bridged NICs accept `ipv4.address` ("An IPv4 address to assign to the instance through DHCP"). Setting `ipv4.address=10.30.0.10` on the Incus NIC device makes the maintenance-mode IP equal the final static IP, so one `node` value works for the whole lifecycle. The alternative is a kernel arg `ip=` through `extraKernelArgs` in the schematic, but that requires a schematic per node.
- Check status with `talosctl get addressspecs` / `routespecs --namespace network-config`, and `talosctl get links`.

### Differs from plan
- Any plan wording that assumes `StaticAddress` or a standalone `RouteConfig` kind is wrong: addresses and routes live inside `LinkConfig`.
- If the plan uses `machine.network.interfaces`, it is deprecated in 1.14 and cannot be mixed with the new documents.

### Confidence
High for kinds, fields and the DHCP behaviour. Medium for the `HostnameConfig` `auto: off` plus `hostname` combination: the docs say so, but it contradicts the schema text, so validate it with `talosctl validate`.

### Sources
- https://github.com/siderolabs/talos/tree/release-1.14/website/content/v1.14/reference/configuration/network (linkconfig.md, linkaliasconfig.md, resolverconfig.md, hostnameconfig.md, dhcpv4config.md)
- https://github.com/siderolabs/docs/blob/main/public/talos/v1.14/networking/configuration/static.mdx
- https://github.com/siderolabs/docs/blob/main/public/talos/v1.14/networking/configuration/overview.mdx
- https://github.com/siderolabs/docs/blob/main/public/talos/v1.14/networking/configuration/dynamic.mdx
- https://github.com/siderolabs/docs/blob/main/public/talos/v1.14/networking/configuration/hostname.mdx
- https://github.com/siderolabs/docs/blob/main/public/snippets/config-evolution-data-v1.14.jsx (`.machine.network` deprecated, replaced by multi-doc types)
- https://github.com/lxc/incus/blob/main/doc/config_options.txt (`ipv4.address` on bridged NIC)

## C3. Talos under Incus

### Answer
- **The qemu-guest-agent extension does nothing under Incus.** The extension's service depends on `/dev/virtio-ports/org.qemu.guest_agent.0`. Incus's QEMU template creates only the virtio-serial ports `org.linuxcontainers.incus` (and `org.linuxcontainers.lxd`) plus `vhost-vsock-pci`; it has no `org.qemu.guest_agent.0` channel. The service will sit in `Waiting` forever. It is harmless, but it adds nothing.
- Incus expects `incus-agent`, which Talos does not ship. `incus exec`/`file` will not work, and Incus will report "VM agent isn't currently running".
- Graceful `incus stop` works anyway: Incus sends an ACPI power-button event, and Talos handles `button/power` (machined `acpi.go`).
- Secure boot: Incus defaults to `security.secureboot=true`, "enforced with the default Microsoft keys". Plain Talos images are not signed with those keys. The Talos SecureBoot ISO auto-enrolls its keys only when the firmware is in **setup mode**, and Incus's default NVRAM already holds the Microsoft keys. Simplest: set `security.secureboot=false` and use the plain image. To use SecureBoot, enroll the Sidero Labs signing cert through Incus `initial.secureboot.db` (and possibly `pk`/`kek`), or give Incus empty OVMF vars (a forum workaround using `raw.qemu`), then use the `*_secureboot` Factory assets.
- There is no Talos docs page for Incus or LXD, and no Incus docs page for Talos. The closest pages are the Talos Proxmox and KVM guides.

### Details
Recommended Incus VM config, derived from the Talos Proxmox guide plus Incus options:
- `security.secureboot=false` (unless you choose to do SecureBoot as above).
- CPU: Incus passes through the host CPU model, which meets Talos's x86-64-v2 requirement.
- Memory: 4 GB+ for the control plane and 8 GB+ for workers, minimum 2 GB, per the Proxmox guide. Talos "does not support memory hotplug" (Proxmox ballooning warning). Incus enables `limits.memory.hotplug` by default for VMs; set it to `false` to be safe (medium confidence that this matters).
- Disks: Incus defaults to `io.bus=virtio-scsi`. The Proxmox guide warns against "VirtIO SCSI Single". Incus uses a plain virtio-scsi controller, so I see no conflict.
- NIC: `virtio` (default). Predictable naming gives `enp5s0`, as the spike saw.
- Remove `siderolabs/qemu-guest-agent` from the schematic, or keep it only for portability. The Proxmox guide warns that enabling the agent without the extension "will only generate log spam"; under Incus the opposite happens (extension present, no channel).
- Image: `talos_image_factory_urls` can produce `iso`, `disk_image` (`disk_image_format = "qcow2"` or `raw.zst`) or the secureboot variants. All of these returned HTTP 200 from factory.talos.dev for v1.14.9 and v1.15.0.

### Differs from plan
- The plan's `siderolabs/qemu-guest-agent` extension does not work with Incus. There is no guest-agent integration for Talos on Incus; Incus will show the VM agent as not running. Raise this with the owner (drop the extension, or keep it knowing it is inert).
- Secure boot needs an explicit decision. The Incus default (`true`) will not boot a non-SecureBoot Talos image.

### Confidence
High that Incus has no qemu-ga channel (from the Incus source) and that the extension depends on it. High for the secure boot default. Medium for the `initial.secureboot.*` enrollment path, which I have not tested. Medium for the memory hotplug advice.

### Sources
- https://github.com/lxc/incus/blob/main/internal/server/instance/drivers/driver_qemu_templates.go (virtserialport names, vsock)
- https://github.com/lxc/incus/blob/main/doc/config_options.txt (`security.secureboot` default true, `initial.secureboot.*`, `limits.memory.hotplug`, `io.bus`)
- https://github.com/siderolabs/extensions/blob/v1.14.9/guest-agents/qemu-guest-agent/qemu-guest-agent.yaml
- https://github.com/siderolabs/talos/blob/release-1.14/internal/app/machined/pkg/runtime/v1alpha1/acpi/acpi.go
- https://github.com/siderolabs/docs/blob/main/public/talos/v1.14/platform-specific-installations/bare-metal-platforms/secureboot.mdx
- https://github.com/siderolabs/docs/blob/main/public/talos/v1.14/platform-specific-installations/virtualized-platforms/proxmox.mdx
- https://discuss.linuxcontainers.org/t/vm-with-secureboot-doesnt-work/22965 (Talos SecureBoot on Incus: needed empty OVMF vars)

## C4. Incus VM disks on ZFS: thin or thick?

**Answer.** Thin. Incus creates every zvol with `zfs create -s -V <size>`, so VM root disks and custom block volumes are sparse: no `refreservation` is set and `volsize` only caps the size. Space is taken from the pool as the guest writes. The planned 15 + 30 + 320 GB (365 GB) does not reserve anything up front on the pool's 454 GB free.

**Details (Incus `main`, latest release v7.8.0, checked 2026-12-24).**

- `internal/server/storage/drivers/driver_zfs_utils.go`, `createVolume()`: `args := []string{"create", "-s", "-V", fmt.Sprintf("%d", size)}`. `-s` makes the zvol sparse. This path creates VM block volumes (including `--empty` VMs) and custom volumes with `content_type = "block"`.
- A VM created from an image is a ZFS clone of the image's zvol snapshot (`zfs.clone_copy`, default `true`), which is also thin. The spike's `--empty` VM plus ISO doesn't use an image volume.
- A disk device `size` override on the root disk, or `size` on a custom block volume, goes through `SetVolumeQuota()`. For block content it only sets `volsize` (grow, or shrink with checks) and then returns. It never reaches the `reservation`/`refreservation` code.
- `zfs.reserve_space` / `volume.zfs.reserve_space` (default `false`) and `zfs.use_refquota` / `volume.zfs.use_refquota` (default `false`) only affect **filesystem datasets**: container roots and the small filesystem config volume each VM has. Setting them doesn't make a zvol thick. The docs describe them under "Quotas" as `quota`/`refquota` with optional `reservation`/`refreservation`, which only applies to datasets.
- `zfs.blocksize` / `volume.zfs.blocksize`: 512 B to 16 MiB, power of 2. For block volumes Incus caps it at 128 KiB. If unset, ZFS picks its default `volblocksize`, 16 KiB on OpenZFS 2.2 and later.
- `zfs.block_mode` only matters for filesystem-content volumes: it backs them with a formatted zvol. It isn't needed for VM disks.
- Incus attaches VM disks to QEMU with `"discard": "unmap"` (`driver_qemu.go`), so TRIM from the guest frees blocks in the sparse zvol. Talos runs `fstrim` on its own volumes. Longhorn's replica files on the user volume only shrink back after a Longhorn volume trim (manual, or the recurring `filesystem-trim` job) on top of the guest's fstrim.

**What it means for the plan.**

- 365 GB thin on 454 GB free is fine at the start, but nothing stops the pool from filling up. The danger is Longhorn's 320 GB disk growing with the photo library while ZFS snapshots of `tank/incus` (if any) keep old blocks around. A full ZFS pool stops every VM's writes at once.
- Guards to consider: a ZFS `quota` on the `tank/incus` parent dataset, set by hand or in Nix (Incus doesn't manage it), an alert on pool usage over about 80 %, and Longhorn's own `storage-over-provisioning-percentage` / `storage-minimal-available-percentage` settings, which see the 320 GB disk as full size. If guaranteed space is wanted for the Longhorn disk only, run `zfs set refreservation=320G` by hand on its zvol. Incus has no option for it, and a later Incus resize won't update it.
- No contradiction with the spike. The `root size=20GiB` override there was thin as well.

**Confidence:** high (read from source and the generated config docs).

**Sources**

- https://github.com/lxc/incus/blob/main/internal/server/storage/drivers/driver_zfs_utils.go (`createVolume`)
- https://github.com/lxc/incus/blob/main/internal/server/storage/drivers/driver_zfs_volumes.go (`SetVolumeQuota`)
- https://github.com/lxc/incus/blob/main/internal/server/instance/drivers/driver_qemu.go (`discard: unmap`)
- https://github.com/lxc/incus/blob/main/doc/reference/storage_zfs.md (Quotas)
- https://github.com/lxc/incus/blob/main/doc/config_options.txt (`storage_volume_zfs-common`: `zfs.reserve_space`, `zfs.use_refquota`, `zfs.blocksize`, `zfs.block_mode`)
- https://github.com/lxc/incus/releases/tag/v7.8.0

## C5. Flux SOPS decryption with a post-quantum age key

### Answer

Yes, current Flux decrypts with hybrid post-quantum age keys. kustomize-controller v1.10.3 (Flux v2.10.2) builds with `filippo.io/age v1.3.2` and `github.com/getsops/sops/v3 v3.13.3`. SOPS parses `age1pq1…` recipients with `age.ParseHybridRecipient` and `AGE-SECRET-KEY-PQ-1…` identities with `age.ParseHybridIdentity`. Support arrived in kustomize-controller v1.9.0 / Flux v2.9 ("Update Age and SOPS for Age post-quantum cypher", PR #1601) and in SOPS v3.12.0 ("Age: support hybrid post-quantum identities", PR #2033).

No need to fall back to X25519, provided the cluster runs Flux ≥ 2.9 and the local `sops` is ≥ 3.12.0 (current 3.13.3) and `age` ≥ 1.3 (current 1.4.0). The separate Flux cluster key can also be post-quantum.

### Details

Decryption Secret: kustomize-controller reads every key in the referenced Secret and imports any key whose name ends in `.agekey` (`DecryptionAgeExt = ".agekey"` in `internal/decryptor/decryptor.go`). The value is the identity line (`AGE-SECRET-KEY-PQ-1…` or `AGE-SECRET-KEY-1…`). Several identities may sit in one value, one per line; `#` comments are ignored.

```yaml
apiVersion: v1
kind: Secret
metadata:
  name: sops-age
  namespace: flux-system
type: Opaque
stringData:
  age.agekey: <the Flux age identity, from secrets/ci.sops.yaml>
```

Kustomization:

```yaml
spec:
  decryption:
    provider: sops
    secretRef:
      name: sops-age
```

`.sops.yaml` lists both public recipients (admin and Flux cluster key) so either can decrypt.

### Differs from plan

Nothing to change if the plan already assumes PQ keys. If the plan says "Flux cannot use PQ keys, use X25519", that is out of date. Minimum versions: Flux v2.9, sops v3.12.0, age v1.3.0.

### Confidence

High (read from go.mod, SOPS `age/keysource.go` and both changelogs at the release tags). Not tested end to end; add an early smoke test that decrypts one PQ-encrypted Secret in the cluster.

### Sources

- https://github.com/fluxcd/kustomize-controller/blob/v1.10.3/go.mod
- https://github.com/fluxcd/kustomize-controller/blob/v1.10.3/internal/decryptor/decryptor.go
- https://github.com/fluxcd/kustomize-controller/blob/v1.10.3/CHANGELOG.md (1.9.0: "Age and SOPS have also been updated to support Age hybrid post-quantum encryption", PR #1601)
- https://github.com/getsops/sops/blob/v3.13.3/age/keysource.go
- https://github.com/getsops/sops/blob/v3.13.3/CHANGELOG.md (3.12.0, PR #2033)
- https://github.com/FiloSottile/age/releases/tag/v1.4.0

## C6. Cilium on Talos

### Answer
- The Talos "Deploy Cilium CNI" guide (kube-proxy-free, Helm variants) uses these values:
  - `ipam.mode=kubernetes`
  - `kubeProxyReplacement=true`
  - `securityContext.capabilities.ciliumAgent={CHOWN,KILL,NET_ADMIN,NET_RAW,IPC_LOCK,SYS_ADMIN,SYS_RESOURCE,DAC_OVERRIDE,FOWNER,SETGID,SETUID}`
  - `securityContext.capabilities.cleanCiliumState={NET_ADMIN,SYS_ADMIN,SYS_RESOURCE}`
  - `cgroup.autoMount.enabled=false`
  - `cgroup.hostRoot=/sys/fs/cgroup`
  - `k8sServiceHost=localhost`
  - `k8sServicePort=7445`

  The optional Gateway API variant adds `gatewayAPI.enabled=true`, `gatewayAPI.enableAlpn=true` and `gatewayAPI.enableAppProtocol=true`, and needs the Gateway API CRDs first.
- For Talos 1.14 the guide pairs this with `KubeFlannelCNIConfig` `$patch: delete` and `KubeProxyConfig enabled: false`, which matches the spike.
- The latest 1.20 patch is **v1.20.6** (2026-12-17).
- The spike values match the guide. Extras in the spike: `l2announcements.enabled`, `externalIPs.enabled`, `operator.replicas=1`.

### Details / differences
- **`externalIPs.enabled` is obsolete.** Cilium 1.18 deprecated `--enable-external-ips`, saying "kube-proxy replacement features will be only enabled when `--kube-proxy-replacement` is set to `true`". The key was removed from the chart in 1.18 and is absent from the 1.20.6 `values.yaml`. Helm ignores it; drop it. ExternalIPs work through `kubeProxyReplacement=true`.
- `l2announcements.enabled=true` is valid in 1.20.6 (still "Beta"). The Cilium docs also ask for `k8sClientRateLimit.qps` and `k8sClientRateLimit.burst` to be sized up. If `devices` is set explicitly, it must include `enp5s0`; leaving `devices` unset (auto-detect) is fine. You also need a `CiliumL2AnnouncementPolicy` and a `CiliumLoadBalancerIPPool` (CRDs, applied after install).
- Cilium 1.20's default `ciliumAgent` capability list now includes **`SYSLOG`** as well as `SYS_MODULE`. The Talos list (and the spike) override the list and so drop both. Dropping `SYS_MODULE` is required on Talos. Dropping `SYSLOG` only affects dmesg reading. Optionally add `SYSLOG` back.
- `bpf.hostLegacyRouting` defaults to `~` (auto) in 1.20.6. The Talos guide does not set it. Its known-issues list says CoreDNS breaks with `bpf.masquerade=true` while Talos `forwardKubeDNSToHost=true` (the default); the workaround is `forwardKubeDNSToHost=false` in `ResolverConfig.hostDNS`. The spike does not set `bpf.masquerade`.
- The Talos guide still pins `--version 1.18.0` in its examples, which is out of date. Its "Hosted manifest" tab still uses the old `cluster.network.cni` format. Use the 1.20.6 chart and the 1.14 documents.
- After bootstrap and before Cilium runs, Talos waits at "node not ready". The guide says you have about 10 minutes before it retries.
- `cilium connectivity test` needs a namespace labelled `pod-security.kubernetes.io/enforce=privileged`, because of the baseline PSA.

### Differs from plan
- Chart version: 1.20.5 to 1.20.6.
- Remove `externalIPs.enabled`.
- Add `k8sClientRateLimit` sizing for L2 announcements.
- Optionally add back `SYSLOG`.

### Confidence
High.

### Sources
- https://github.com/siderolabs/docs/blob/main/public/kubernetes-guides/cni/deploying-cilium.mdx (docs.siderolabs.com/kubernetes-guides/cni/deploying-cilium)
- https://github.com/cilium/cilium/releases/tag/v1.20.6
- https://github.com/cilium/cilium/blob/v1.20.6/install/kubernetes/cilium/values.yaml
- https://github.com/cilium/cilium/blob/v1.18.0/Documentation/operations/upgrade.rst (external-ips deprecation)
- https://github.com/cilium/cilium/blob/v1.20.6/Documentation/network/l2-announcements.rst

## C7. Safeguards against replacing Talos VMs

### Answer

**`incus_instance` attributes that force replacement (v1.2.1 source):**

| Attribute | Plan modifier |
|---|---|
| `type` | `RequiresReplace` |
| `image` | `RequiresReplace`, including null to set. Never add `image` to an imageless VM. |
| `ephemeral` | `RequiresReplace` |
| `project` | `RequiresReplace` |
| `remote` | `RequiresReplace` |
| `target` | `RequiresReplaceIfConfigured`. On unreleased `main`, a change moves the instance instead. |
| `source_instance`, `source_file` | `RequiresReplace` |
| `architecture` | `RequiresReplace` (computed, `UseStateForUnknown`) |

**In place:** `name` is a rename, but the provider **stops the VM**, renames it, then starts it again. `config`, `device`, `profiles`, `description` and `running` are one `PUT` to the instance.

**Live on a running VM (Incus `driver_qemu.go` `Update`):** `limits.cpu` (CPU hotplug), `limits.memory`, `security.secureboot`, `boot.*`, `cloud-init.*`, `user.*`, `security.protection.*`. Any other key that changes on a running VM returns `Key "<key>" cannot be updated when VM is running`, and the apply fails without replacing anything. Set `running = false` for that apply to stop the VM first.

**Root disk `size`:** growing works live. Incus resizes the zvol and tells QEMU. If the disk is busy, Incus defers the change to the next start (`volatile.apply_quota`). Shrinking a block volume fails (`Block volumes cannot be shrunk`).

**`incus_storage_volume`:** `name`, `pool`, `type`, `content_type`, `project`, `remote`, `source_volume` and `source_file` force replacement. `target` is `RequiresReplaceIfConfigured`. `config.size` changes in place (`UpdateStoragePoolVolume`). Growing works and shrinking fails, so a typo can never shrink and destroy data. It fails the apply instead.

**Recommended guards:**

```hcl
resource "incus_instance" "talos_w_1" {
  # ...
  config = {
    # ...
    "security.protection.delete" = "true"   # Incus refuses delete, even from the CLI
  }
  lifecycle {
    prevent_destroy = true
  }
}

resource "incus_storage_volume" "talos_w_1_longhorn" {
  # ...
  lifecycle {
    prevent_destroy = true
  }
}
```

- `prevent_destroy` fails any plan that would destroy or replace the resource. It does not help if the resource block itself is deleted from the code, because the setting goes with it. Add a CI check that fails on `delete` actions in `tofu show -json plan.out` (for example `jq '.resource_changes[] | select(.change.actions | index("delete"))'`).
- `security.protection.delete = "true"` is a server-side guard and is live-updatable. A real decommission then needs two applies: unset it, then destroy.

### Differs from plan

Nothing contradicts the plan. Additions: renaming stops the VM, `image` must stay unset, and `security.protection.delete` is a second guard.

### Confidence

High (read from source).

### Sources

- https://github.com/lxc/terraform-provider-incus/blob/v1.2.1/internal/instance/resource_instance.go (schema, `Update`, rename at about line 1142)
- https://github.com/lxc/terraform-provider-incus/blob/v1.2.1/internal/storage/resource_storage_volume.go
- https://github.com/lxc/incus/blob/v7.8.0/internal/server/instance/drivers/driver_qemu.go (`liveUpdateKeys`)
- https://github.com/lxc/incus/blob/v7.8.0/internal/server/device/disk.go (`Update`, `applyQuota`)
- https://github.com/lxc/incus/blob/v7.8.0/internal/server/storage/drivers/driver_zfs_volumes.go (shrink checks)
- https://opentofu.org/docs/language/meta-arguments/lifecycle/

## A1. Bootstrapping Flux

### Answer

Three options work. For a single maintainer with a public repo and a protected `main`, the **Flux Operator** (option 3) fits best: it needs no Git write access, never pushes to `main`, needs no credentials for a public HTTPS repo, and upgrades Flux through a semver range. The owner has picked this option. `flux_bootstrap_git` pushes commits straight to the branch, so it collides with the ruleset unless its credential is a bypass actor.

### Option 1: `flux_bootstrap_git` (fluxcd/flux provider v1.10.2)

- Commits `gotk-components.yaml`, `gotk-sync.yaml` and `kustomization.yaml` under `<path>/flux-system/` (`path` is immutable), then installs them into the cluster. The read-only `repository_files` attribute lists the managed files.
- Credentials live in the provider `git` block: `git.url`, `git.branch` (default `main`), and either `git.http = { username, password }` (PAT) or `git.ssh = { username, private_key, password }`. It does not create a GitHub deploy key; the examples use `tls_private_key` plus `github_repository_deploy_key` (`read_only = false`).
- It writes the same credentials into the `flux-system` Secret in the cluster for syncing, unless `disable_secret_creation = true` (then you provide that Secret). I found no documented "authenticate for push, sync anonymously" mode. With a PAT, the PAT ends up in the cluster.
- Protected branch: it pushes directly to `git.branch`. A ruleset that requires PRs and status checks rejects the push unless the credential is a bypass actor. GitHub has supported deploy keys as ruleset bypass actors since 2024-04-30 (changelog). The current "creating rulesets" docs page lists roles, teams, GitHub Apps and Dependabot but no longer mentions deploy keys, so verify in the ruleset UI before relying on it. A PAT works when its owner is in the bypass list (e.g. Repository admin role).
- Customisation: `embedded_manifests = true` (manifests from the provider binary, no download), `components_extra` (e.g. image automation), `kustomization_override` (replaces the generated `kustomization.yaml`). Add SOPS decryption to the `flux-system` Kustomization like this:

```yaml
apiVersion: kustomize.config.k8s.io/v1beta1
kind: Kustomization
resources:
  - gotk-components.yaml
  - gotk-sync.yaml
patches:
  - patch: |
      - op: add
        path: /spec/decryption
        value:
          provider: sops
          secretRef:
            name: sops-age
    target:
      kind: Kustomization
      name: flux-system
```

- Flux docs still list it under "Bootstrap with Terraform".

### Option 2: commit the manifests yourself

`flux install --export > clusters/<name>/flux-system/gotk-components.yaml`, plus a hand-written `GitRepository` (public HTTPS URL, no `secretRef`) and a `Kustomization` with `spec.decryption`. Apply once, via OpenTofu or Talos `extraManifests`/`inlineManifests`, then Flux manages itself because those files sit in the synced path. You change everything by PR, nothing pushes to `main`, and the cluster holds no Git credential. The cost: every Flux upgrade means regenerating `gotk-components.yaml` and opening a PR. If applied via `inlineManifests`, Talos recreates deleted objects on every boot (see B4).

### Option 3: Flux Operator (controlplaneio-fluxcd/flux-operator v0.65.0)

- Status: open source, AGPL-3.0, still 0.x, API `fluxcd.controlplane.io/v1`. ControlPlane develops it ("developed by CNCF Flux core maintainers part of the ControlPlane team"). It is not a CNCF project in its own right. The Flux docs list "Bootstrap with Flux Operator" next to CLI and Terraform bootstrap and describe it as "part of the Flux ecosystem". They present it as an alternative, not the recommended default.
- Install: `helm install flux-operator oci://ghcr.io/controlplaneio-fluxcd/charts/flux-operator --namespace flux-system --create-namespace`.
- Operator pod defaults (chart values): requests `cpu: 100m, memory: 64Mi`, limits `cpu: 2000m, memory: 1Gi`.
- `FluxInstance` fields:
  - `spec.distribution.version` (required, semver range or exact, e.g. `"2.10.x"` for patch upgrades, `"2.x"` for minors), `registry: ghcr.io/fluxcd`, `artifact: oci://ghcr.io/controlplaneio-fluxcd/flux-operator-manifests`.
  - `spec.components` list.
  - `spec.cluster.type` (`kubernetes` default; `openshift`, `azure`, `aws`, `gcp`), `size` (`small`: concurrency 5, 1000m/512Mi limits; `medium`: 10, 2000m/1Gi; `large`: 20, 3000m/3Gi), `networkPolicy` (default true), `multitenant`, `domain`.
  - `spec.sync`: `kind` (`GitRepository`, `OCIRepository`, `Bucket`), `url`, `ref` (e.g. `refs/heads/main`), `path`, optional `pullSecret`, `interval` (default 1m), optional `name` (default: the namespace name, so `flux-system`, matching `flux bootstrap`).
  - `spec.kustomize.patches` applies to the controllers and to the generated sync objects.
- A public repo over HTTPS needs no `pullSecret`.

```yaml
apiVersion: fluxcd.controlplane.io/v1
kind: FluxInstance
metadata:
  name: flux
  namespace: flux-system
spec:
  distribution:
    version: "2.10.x"
    registry: ghcr.io/fluxcd
    artifact: oci://ghcr.io/controlplaneio-fluxcd/flux-operator-manifests
  components:
    - source-controller
    - kustomize-controller
    - helm-controller
    - notification-controller
  cluster:
    type: kubernetes
    size: small
    networkPolicy: true
  sync:
    kind: GitRepository
    url: https://github.com/KristianDamPedersen/Infrastructure.git
    ref: refs/heads/main
    path: clusters/<name>
  kustomize:
    patches:
      - target:
          kind: Kustomization
        patch: |
          - op: add
            path: /spec/decryption
            value:
              provider: sops
              secretRef:
                name: sops-age
```

The SOPS patch is the documented "Cluster sync SOPS decryption" example from the operator's instance-customization guide (it uses `flux-sops` as the Secret name; any name works).

### Installing the Flux Operator from OpenTofu (owner decision)

Upstream now documents the Terraform module `controlplaneio-fluxcd/flux-operator-bootstrap/kubernetes` (v0.11.0). It replaced the earlier pattern of two `helm_release` resources (`flux-operator` and `flux-instance` charts), which the project now calls "the previous approach" and ships a migration guide away from.

What the module does: OpenTofu manages only a bootstrap namespace, RBAC, mounted manifests and a bootstrap `Job`. The Job installs the operator Helm release and applies the `FluxInstance` with create-if-missing semantics, waits for readiness and cleans up. Once Flux adopts a resource (it carries `kustomize.toolkit.fluxcd.io/name` or `helm.toolkit.fluxcd.io/name`), the Job leaves it alone. The README says it "does not require cluster connectivity during planning". `managed_resources.secrets_yaml` Secrets are reconciled on every run with server-side apply, and the README states "Secrets are not stored in the Terraform state". The caller configures the helm and kubernetes providers.

```hcl
module "flux_operator_bootstrap" {
  source  = "controlplaneio-fluxcd/flux-operator-bootstrap/kubernetes"
  version = "0.11.0"

  revision = 1   # bump to force a re-run

  gitops_resources = {
    instance_yaml = file("${path.root}/../../clusters/homelab/flux-system/flux-instance.yaml")
    operator_chart = {
      version     = "0.65.0"
      values_yaml = file("${path.root}/../../clusters/homelab/flux-system/flux-operator-values.yaml")
    }
  }

  managed_resources = {
    secrets_yaml = <<-YAML
      apiVersion: v1
      kind: Secret
      metadata:
        name: sops-age
      type: Opaque
      stringData:
        age.agekey: ${var.flux_age_key}
    YAML
  }

  depends_on = [helm_release.cilium]
}
```

Flux then manages the operator from Git. The reference repo d2-fleet wraps the operator HelmRelease in a `ResourceSet` and shares `flux-operator-values.yaml` between OpenTofu and Git. The FluxInstance file in Git is the one Flux reconciles afterwards.

The previous pattern, if preferred: `helm_release "flux_operator"` (`repository = "oci://ghcr.io/controlplaneio-fluxcd/charts"`, `chart = "flux-operator"`, `version = "0.65.0"`, `namespace = "flux-system"`, `create_namespace = true`), then `helm_release "flux_instance"` (`chart = "flux-instance"`, same repo and version) with values under `instance:`. The values file has `instance.distribution.{version,registry,artifact}`, `instance.components`, `instance.cluster.{type,size,domain,networkPolicy,multitenant}`, `instance.sync.{interval,kind,url,ref,path,pullSecret,name,provider}` and `instance.kustomize.patches`. The catch: OpenTofu then owns the FluxInstance, and if Git also contains a FluxInstance, both fight over it. That is why upstream moved to the module.

Ordering in `platform`:

1. Cilium (`helm_release`, `wait = true`) so nodes go Ready and pods get networking. The bootstrap Job is a normal pod and needs the CNI.
2. Flux Operator bootstrap module (`depends_on = [helm_release.cilium]`). It applies `managed_resources` Secrets (including `sops-age`) before the FluxInstance, so the Secret exists before the first sync.
3. The FluxInstance comes up and syncs `clusters/<name>`; the Cilium HelmRelease in Git adopts the release (B4).

If the `sops-age` Secret were late, the `flux-system` Kustomization would fail decryption and retry each interval, so ordering is a soft requirement, not a hard one.

The module also offers `gitops_resources.prerequisites.charts` with `flux_adoption_check` plus `job.host_network = true` "required when the job must install a CNI plugin (e.g. Cilium)". That could install Cilium too, but prerequisite charts must be OCI (`quay.io/cilium/charts/cilium` works), and the Job must be schedulable on NotReady nodes (tolerations for `node.kubernetes.io/not-ready` and the control-plane taint). With kube-proxy disabled it must also reach the API server without the `kubernetes` ClusterIP, e.g. `job.env` overriding `KUBERNETES_SERVICE_HOST=localhost`, `KUBERNETES_SERVICE_PORT=7445` for KubePrism. That last part is my inference and untested; treat it as a risk spike if chosen.

### Recommendation

Flux Operator via the bootstrap module, sync from the public HTTPS URL with no `pullSecret`, `distribution.version: "2.10.x"` (or `"2.x"`), SOPS via a `kustomize.patches` entry. Nothing writes to `main`, the ruleset stays intact, and the cluster holds no Git credential. Accept that the operator is 0.x, AGPL-3.0 and vendor-led.

### Differs from plan

- The plan bootstraps with `flux_bootstrap_git`; the owner switched to the Flux Operator.
- Upstream's Terraform path is the bootstrap module, not two `helm_release` resources for `flux-operator` and `flux-instance`.
- `flux_bootstrap_git` would need a ruleset bypass for its credential. Deploy-key bypass is announced in the changelog but missing from the current docs page.

### Confidence

High for provider schema, operator fields, chart names/versions and module inputs (read at release tags). Medium for the ruleset deploy-key bypass (changelog vs current docs) and for the no-auth-sync limitation of `flux_bootstrap_git`. Low for running the module's prerequisite-chart path for Cilium without a CNI (untested).

### Sources

- https://github.com/fluxcd/terraform-provider-flux/blob/v1.10.2/docs/resources/bootstrap_git.md
- https://github.com/fluxcd/terraform-provider-flux/blob/v1.10.2/docs/index.md
- https://github.com/fluxcd/terraform-provider-flux/tree/v1.10.2/examples (github-via-pat, github-with-customizations, github-self-managed-ssh-keypair)
- https://github.com/fluxcd/website/blob/main/content/en/flux/installation/_index.md ("Bootstrap with Terraform", "Bootstrap with Flux Operator")
- https://blog.github.com/changelog/2024-04-30-repository-updates-april-30th-2024/ (deploy keys as ruleset bypass actors)
- https://docs.github.com/en/repositories/configuring-branches-and-merges-in-your-repository/managing-rulesets/creating-rulesets-for-a-repository
- https://github.com/controlplaneio-fluxcd/flux-operator/blob/v0.65.0/README.md
- https://github.com/controlplaneio-fluxcd/flux-operator/blob/v0.65.0/docs/api/v1/fluxinstance.md
- https://github.com/controlplaneio-fluxcd/flux-operator/blob/v0.65.0/docs/guides/instance/instance-customization.md ("Cluster sync SOPS decryption")
- https://github.com/controlplaneio-fluxcd/flux-operator/blob/v0.65.0/docs/guides/operator/operator-install.md
- https://github.com/controlplaneio-fluxcd/flux-operator/tree/v0.65.0/config/terraform
- https://github.com/controlplaneio-fluxcd/charts/tree/main/charts/flux-operator (values.yaml resources)
- https://github.com/controlplaneio-fluxcd/charts/tree/main/charts/flux-instance (values.yaml)
- https://github.com/controlplaneio-fluxcd/terraform-kubernetes-flux-operator-bootstrap (README v0.11.0, docs/migration-from-previous-approach.md)

## A2. Providers in one root, the two-root split, and Talos inline manifests

The owner chose two roots: `cluster` (image, VMs, Talos, kubeconfig output) and `platform` (Cilium, Flux Operator and FluxInstance, the `sops-age` Secret, Secrets from `edge`). Part 1 covers the OpenTofu providers and how `platform` gets its credentials. Part 2 covers Talos inline manifests and `helm_template`.

### A2 part 1: providers configured from same-root attributes, and the two-root split

#### Answer

OpenTofu 1.13 has no deferred actions and no special handling for unknown provider configuration. Issue #4697 ("Complete the 'deferred actions' concept in the new runtime", opened 2026-10-12) is still open; nothing about it is in the 1.13 changelog. The helm provider v3.3.0 can return `Deferred` with `DeferralAllowed`, but only when the client advertises deferral support, which Terraform does and OpenTofu does not.

In a single root, a fresh apply usually works for `helm_release` and `kubernetes_secret_v1`. Planning a new `helm_release` only loads the chart and makes no API call unless the `manifest` experiment is on, and creating a secret needs no read. It breaks later: whenever the kubeconfig attributes become unknown (cluster replaced, cert rotated), refreshing existing objects runs against an unconfigured client. The kubernetes provider docs warn against this ("SHOULD NOT be created in the same Terraform module … intermittent and unpredictable errors"). `kubernetes_manifest` fails outright because it "requires API access during planning time", and it also needs the CRD present at plan time, so it cannot create a `FluxInstance` in the same run that installs the operator.

The owner chose two roots (`cluster` and `platform`), which matches upstream guidance.

#### Passing credentials from `cluster` to `platform`

Recommendation: `terraform_remote_state` with OpenTofu state encryption. Re-deriving in `platform` gains nothing: `talos_cluster_kubeconfig` needs `client_configuration` from `talos_machine_secrets`, which lives in `cluster`'s state anyway.

`cluster` outputs (from `talos_cluster_kubeconfig.this.kubernetes_client_configuration`, whose read-only fields are `host`, `ca_certificate`, `client_certificate`, `client_key`; the PEM values are base64-encoded as in a kubeconfig):

```hcl
output "kube_host" {
  value = talos_cluster_kubeconfig.this.kubernetes_client_configuration.host
}

output "kube_ca_certificate" {
  value     = talos_cluster_kubeconfig.this.kubernetes_client_configuration.ca_certificate
  sensitive = true
}

output "kube_client_certificate" {
  value     = talos_cluster_kubeconfig.this.kubernetes_client_configuration.client_certificate
  sensitive = true
}

output "kube_client_key" {
  value     = talos_cluster_kubeconfig.this.kubernetes_client_configuration.client_key
  sensitive = true
}
```

`platform`:

```hcl
terraform {
  encryption {
    # key_provider + method as in the cluster root
    remote_state_data_sources {
      default {
        method = method.aes_gcm.main
      }
    }
  }
}

data "terraform_remote_state" "cluster" {
  backend = "..."            # same backend type as cluster
  config  = { /* cluster's state location */ }
}

locals {
  k = data.terraform_remote_state.cluster.outputs
}

provider "kubernetes" {
  host                   = local.k.kube_host
  cluster_ca_certificate = base64decode(local.k.kube_ca_certificate)
  client_certificate     = base64decode(local.k.kube_client_certificate)
  client_key             = base64decode(local.k.kube_client_key)
}

provider "helm" {
  kubernetes = {
    host                   = local.k.kube_host
    cluster_ca_certificate = base64decode(local.k.kube_ca_certificate)
    client_certificate     = base64decode(local.k.kube_client_certificate)
    client_key             = base64decode(local.k.kube_client_key)
  }
}
```

Notes:

- If the two roots name their key providers differently, set `encrypted_metadata_alias` to the same value in both (OpenTofu example `terraform_remote_state_full_b.tf`).
- `platform` can read all of `cluster`'s state, including Talos machine secrets. Acceptable here because the same CI job holds both keys anyway.
- `talos_cluster_kubeconfig` renews the client certificate within `certificate_renewal_duration` (default 720h) of expiry, but only when `cluster` is applied. Run `cluster` before `platform` in CI so `platform` never reads an expired cert.
- Helm provider v3 syntax: `kubernetes = { ... }`, `registries = [ ... ]`, `experiments = { ... }` are nested objects, and `set`/`set_list`/`set_sensitive` are lists of objects (breaking change in 3.0.0). The kubernetes provider keeps top-level arguments. Kubernetes provider 3.0.0 deprecated unversioned resources: use `kubernetes_secret_v1`, `kubernetes_namespace_v1`. `kubernetes_secret_v1` has write-only `data_wo` / `data_wo_revision`, and `helm_release` has `set_wo`; both keep secret values out of state (OpenTofu supports write-only attributes; check the version you pin).

#### Installing Cilium in `platform` and handing it to Flux

```hcl
resource "helm_release" "cilium" {
  name       = "cilium"
  repository = "oci://quay.io/cilium/charts"   # Cilium docs recommend OCI; https://helm.cilium.io also works
  chart      = "cilium"
  version    = "1.20.6"
  namespace  = "kube-system"
  wait       = true
  values     = [file("${path.root}/../../clusters/homelab/infrastructure/cilium/values.yaml")]
}
```

Keep the values in one file that both `helm_release` and the Flux HelmRelease read (e.g. a `configMapGenerator` feeding `valuesFrom`), because helm-controller replaces values on adoption (B4).

Hand-over options:

1. **`removed` block** (supported in OpenTofu 1.13; docs under "Removing Resources"):

   ```hcl
   removed {
     from = helm_release.cilium
     lifecycle {
       destroy = false
     }
   }
   ```

   This drops the release from state and leaves it in the cluster; Flux adopts it. Drawback: once the `helm_release` block is gone, a fresh `platform` apply on a rebuilt cluster installs no CNI, Flux never starts, and you have to restore the block by hand.

2. **Keep `helm_release` with `lifecycle { ignore_changes = all }`**. OpenTofu creates Cilium on a fresh cluster and never changes it again; Flux upgrades it from then on. Rebuilds work with no code edits. Drawbacks: `tofu destroy` of `platform` uninstalls Cilium (harmless when the cluster is going away anyway), and the state stays a stale copy.

3. **Module prerequisite chart** with `flux_adoption_check` and `job.host_network` (see A1). Rebuild-safe and Flux-aware by design, but untested on Talos without a CNI.

If both own it without `ignore_changes`: each `tofu plan` diffs the stored version/values against what helm-controller deployed and proposes an upgrade back to OpenTofu's version and values. helm-controller then sees a release revision it did not make, marks it `Unmanaged` and upgrades again. The two keep flipping Cilium, and each flip can restart the agents.

My recommendation for a rebuildable homelab: option 2. Use option 1 only if `platform` will never build a cluster from scratch again.

#### Differs from plan

- The plan's single `tofu/cluster` root is now `cluster` plus `platform` (owner decision).
- Use `kubernetes_secret_v1`, not `kubernetes_secret`.
- Do not use `kubernetes_manifest` for the `FluxInstance`; use the bootstrap module (or the `flux-instance` chart).
- OpenTofu does not defer anything; do not expect it to.

#### Confidence

High for OpenTofu having no deferral (changelog, open issue), for the helm provider code paths, for the docs warnings, for the `removed` block syntax and for the remote state encryption syntax. Medium for the base64 encoding of the Talos `kubernetes_client_configuration` values (consistent with kubeconfig usage; check with `tofu output` once). Medium for the dual-ownership flip-flop description (derived from code, not observed).

#### Sources

- https://github.com/opentofu/opentofu/blob/v1.13.13/CHANGELOG.md
- https://github.com/opentofu/opentofu/issues/4697 (deferred actions, open)
- https://github.com/opentofu/opentofu/pull/3593 (deferral handled only for opening ephemeral resources)
- https://github.com/opentofu/opentofu/issues/1685 (providers failing on unknown configuration)
- https://github.com/opentofu/opentofu/blob/v1.13.13/website/docs/language/resources/syntax.mdx ("Removing Resources")
- https://github.com/opentofu/opentofu/tree/v1.13.13/website/docs/language/state/examples/encryption (terraform_remote_state.tf, terraform_remote_state_full_b.tf)
- https://github.com/hashicorp/terraform-provider-helm/blob/v3.3.0/helm/provider.go (Configure: `DeferralAllowed`)
- https://github.com/hashicorp/terraform-provider-helm/blob/v3.3.0/helm/resource_helm_release.go (ModifyPlan)
- https://github.com/hashicorp/terraform-provider-helm/blob/v3.3.0/docs/index.md
- https://github.com/hashicorp/terraform-provider-helm/blob/v3.3.0/docs/resources/release.md
- https://github.com/hashicorp/terraform-provider-helm/blob/v3.3.0/CHANGELOG.md (3.0.0 breaking changes)
- https://github.com/hashicorp/terraform-provider-kubernetes/blob/v3.6.0/docs/index.md ("Stacking with managed Kubernetes cluster resources")
- https://github.com/hashicorp/terraform-provider-kubernetes/blob/v3.6.0/docs/resources/manifest.md
- https://github.com/hashicorp/terraform-provider-kubernetes/blob/v3.6.0/docs/resources/secret_v1.md
- https://github.com/hashicorp/terraform-provider-kubernetes/blob/v3.6.0/CHANGELOG.md (3.0.0 deprecations)
- https://github.com/siderolabs/terraform-provider-talos/blob/v0.12.0/docs/resources/cluster_kubeconfig.md
- https://github.com/cilium/cilium/blob/v1.20.6/Documentation/installation/k8s-install-helm.rst
- https://github.com/controlplaneio-fluxcd/terraform-kubernetes-flux-operator-bootstrap (README v0.11.0)

### A2 part 2: Talos inline manifests and `helm_template`

#### Answer
- Talos 1.14 deprecates `cluster.inlineManifests` in favour of the **`KubeInlineManifestConfig`** document (`name`, `manifest`; one document per manifest, and the manifest can contain several YAML docs). It deprecates `cluster.extraManifests` and `extraManifestHeaders` in favour of **`KubeExternalManifestConfig`** (`name`, `url`, `headers`). Old and new forms are mutually exclusive.
- Behaviour, from the Talos docs: "Talos reconciles manifests on every boot, on every failure to apply, and on every change to the manifests in the machine config", using "a conservative, additive-only approach … Once created, Talos never edits or deletes resources, even if they are modified or removed from the machine configuration."
  - To update or prune, run the Kubernetes upgrade flow (`talosctl upgrade-k8s` with the same version). Pruning is supported from Talos 1.13.
  - So a manifest is not applied only at bootstrap: missing resources are recreated later. But changes never roll out on their own.
- Put the Cilium inline manifest **only on control-plane nodes**, with identical config on each.
- `helm_template` (hashicorp/helm **v3.3.0**) renders without a cluster. The code sets `client.ClientOnly = !validate`, `validate` defaults to `false`, and kube client config is deferred (`NewNonInteractiveDeferredLoadingClientConfig`), so nothing connects at render time.

#### Details

```hcl
data "helm_template" "cilium" {
  name         = "cilium"
  repository   = "https://helm.cilium.io"
  chart        = "cilium"
  version      = "1.20.6"
  namespace    = "kube-system"
  kube_version = "1.37.0"          # set it: otherwise Helm's built-in default KubeVersion is used
  values       = [file("${path.module}/cilium-values.yaml")]
}

# control-plane only
locals {
  cilium_patch = yamlencode({
    apiVersion = "v1alpha1"
    kind       = "KubeInlineManifestConfig"
    name       = "cilium"
    manifest   = data.helm_template.cilium.manifest
  })
}
```

- **Non-deterministic render.** The Cilium chart defaults to `hubble.enabled: true` with `hubble.tls.auto.method: helm`, which generates new certificates on every render. The rendered manifest, and so the machine config hash, then changes on every plan, which means an endless diff on `talos_machine_configuration_apply`. Talos won't update the existing Secret either, because inline manifests are additive only. Fix it in one of these ways:
  - set `hubble.tls.auto.method=cronJob`
  - set `hubble.enabled=false`
  - render once and commit the output
- Upgrading Cilium later means changing the inline manifest and running `talosctl upgrade-k8s --to <current version>`. With the provider's `talos_cluster`, `upgrade-k8s` runs only when `kubernetes_version` changes. The alternative is to hand Cilium to Helm or GitOps after bootstrap.
- Talos applies manifests in this order: Namespaces, then CRDs, then everything else alphabetically by `metadata.name`.
- The helm provider config: `kubernetes` is an attribute (object) in v3. `helm_template` does not need it, but `helm_release` does.

#### Differs from plan
- Use `KubeInlineManifestConfig`, not `cluster.inlineManifests`, with a 1.14 contract.
- Handle Hubble certificate churn, or plans will never settle.
- Cilium upgrades through inline manifests are not automatic.

#### Confidence
High for document kinds and Talos behaviour (docs). High for `helm_template` being client-only (source). Medium for how much plan churn the Hubble certificates actually cause, inferred from the chart default.

#### Sources
- https://github.com/siderolabs/docs/blob/main/public/kubernetes-guides/advanced-guides/inlinemanifests.mdx
- https://github.com/siderolabs/talos/blob/release-1.14/website/content/v1.14/reference/configuration/kubernetes/kubeinlinemanifestconfig.md
- https://github.com/siderolabs/talos/blob/release-1.14/website/content/v1.14/reference/configuration/kubernetes/kubeexternalmanifestconfig.md
- https://github.com/siderolabs/docs/blob/main/public/kubernetes-guides/cni/deploying-cilium.mdx (inline manifest tab)
- https://github.com/hashicorp/terraform-provider-helm/releases/tag/v3.3.0
- https://github.com/hashicorp/terraform-provider-helm/blob/v3.3.0/docs/data-sources/template.md
- https://github.com/hashicorp/terraform-provider-helm/blob/v3.3.0/helm/data_helm_template.go
- https://github.com/hashicorp/terraform-provider-helm/blob/v3.3.0/helm/kubeconfig.go

## A3. Trusting the CI client certificate from NixOS, and provider auth

### Answer

**Preseed supports `certificates`, but only creates them.** `api.InitLocalPreseed` in Incus v7.8.0 has `Certificates []CertificatesPost` (`yaml:"certificates"`, API extension `init_preseed_certificates`). The fields are `name`, `type`, `restricted`, `projects`, `certificate` (PEM), `description`, plus `token`/`trust_token`. `doc/howto/initialize.md` does not show this key.

`ApplyServerPreseed` (client/incus_server.go) calls `CreateCertificate` for each entry with no check for an existing one. On the second run the server returns `409 Certificate already in trust store`, and preseed fails with `Failed to create certificate "ci"`. Storage pools, networks, projects and profiles are created or updated. Certificates are not.

**The NixOS module passes the key through.** `virtualisation.incus.preseed` is a freeform YAML submodule. `incus-preseed.service` runs `incus admin init --preseed` and is `partOf`/`bindsTo` `incus.service`, so it runs again on every Incus restart and every boot. With `certificates` in the preseed, the unit would fail on every run after the first. The cluster group step that comes after it would also be skipped. **Do not put the certificate in the preseed.**

**Use an idempotent oneshot instead.** The CI client certificate is public, so it can live in the repo. The private key goes in a GitHub secret (or `*.sops.yaml`), never in Nix.

```nix
{ config, pkgs, ... }:
let
  ciCert = ./certs/ci-client.crt;   # public cert only
in {
  systemd.services.incus-trust-ci = {
    description = "Trust the CI client certificate in Incus";
    wantedBy = [ "multi-user.target" ];
    after = [ "incus.service" "incus-preseed.service" ];
    requires = [ "incus.service" ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
    };
    path = [ config.virtualisation.incus.package pkgs.openssl pkgs.coreutils ];
    script = ''
      fp=$(openssl x509 -in ${ciCert} -noout -fingerprint -sha256 \
             | cut -d= -f2 | tr -d : | tr 'A-F' 'a-f')
      if ! incus config trust show "$fp" >/dev/null 2>&1; then
        incus config trust add-certificate ${ciCert} \
          --name ci --type client --restricted --projects default
      fi
    '';
  };
}
```

Flags checked in `cmd/incus/config_trust.go`: `add-certificate` takes `--name`, `--type|-t` (default `client`), `--restricted`, `--projects`, `--description`. Rotating the certificate adds a new entry. The old one must be removed by hand (`incus config trust remove <fp>`), or the script can be extended to remove other certificates named `ci`.

The alternative is to manage trust with `incus_certificate` in OpenTofu. That needs an already-trusted client, which is the bootstrap problem, so it fits only for additional certificates.

**Restricted certificates:** `restricted = true` plus `projects = [...]` limits the client to those projects. It can manage instances, custom volumes and profiles there. It cannot change server config, the trust store, cluster membership or other projects. `projects = ["default"]` is the simplest choice and covers everything B2/B3 needs. The default project holds the `default` profile and uses the `local` pool and `labbr0`. A separate `talos` project gives tighter isolation, but a new project with `features.profiles=true` gets its own empty `default` profile, so OpenTofu or the preseed (`profiles` entries take `project`) would need to define it. I am not sure a restricted client can see global pool and network details. Test that the provider works in a plan with the restricted certificate.

**Provider authentication with a client certificate:** the provider has no attributes for cert or key content. The Incus client library reads files from `config_dir` (or `INCUS_CONF`, default `~/.config/incus`):

- `client.crt`, `client.key`: client identity
- `servercerts/<remote-name>.crt`: pinned server certificate

```hcl
provider "incus" {
  config_dir                   = "${path.root}/.incus"   # or INCUS_CONF env var
  generate_client_certificates = false
  accept_remote_certificate    = false
  default_remote               = "node-1"

  remote {
    name     = "node-1"
    address  = "https://100.83.136.90:8443"
    protocol = "incus"
  }
}
```

CI step before `tofu`:

```bash
mkdir -p .incus/servercerts
printf '%s' "$INCUS_CLIENT_CRT" > .incus/client.crt
printf '%s' "$INCUS_CLIENT_KEY" > .incus/client.key && chmod 600 .incus/client.key
cp certs/incus-node-1-server.crt .incus/servercerts/node-1.crt   # public, can be committed
```

**Pinning the server certificate:** in `createIncusServerClient`, if `servercerts/<name>.crt` exists, the provider uses it and never fetches. If it is missing and `accept_remote_certificate = false`, the provider tries an early connection and then fails with "Unable to communicate with remote server". So commit the server certificate and leave `accept_remote_certificate` off. Node-1 runs as a one-member cluster, so the HTTPS endpoint presents the **cluster** certificate (`/var/lib/incus/cluster.crt`), not `server.crt`. Pin the certificate that `openssl s_client -connect 100.83.136.90:8443` actually shows. It is also in `incus info | yq .environment.certificate`.

**Environment-variable remote:** the provider also builds one remote from `INCUS_REMOTE`, `INCUS_ADDR`, `INCUS_PROTOCOL`, `INCUS_AUTHENTICATION_TYPE`, `INCUS_TOKEN`. `INCUS_ACCEPT_SERVER_CERTIFICATE`, `INCUS_GENERATE_CLIENT_CERTS` and `INCUS_CONF` map to the matching provider arguments. The `remote` block has no `default` field: use top-level `default_remote`. `scheme` from older provider versions is gone.

**Token-based trust:** `remote { token = "..." }` exists. If the server says the client is untrusted, the provider calls `CreateCertificate` with `trust_token` and adds its own client certificate. Tokens are one-time and expire. An ephemeral runner with a new key each run would need a new token per run, and every run would leave another trusted certificate behind. Not suitable for CI. Use a long-lived restricted client certificate.

### Differs from plan

- Preseed accepts `certificates`, but it is create-only and breaks the `incus-preseed` unit on every run after the first. Use a separate idempotent oneshot, not the preseed.
- The provider has no cert/key attributes. Use `config_dir` files.
- Pin the cluster certificate, not `server.crt`.
- Token trust is not suitable for ephemeral CI.

### Confidence

High for the preseed behaviour, the NixOS module, and the provider config and file layout (all read from source). Medium for the exact rights of a restricted client on global pools and networks, and for cluster.crt versus server.crt in a one-member cluster (standard Incus behaviour, but check with `openssl s_client`).

### Sources

- https://github.com/lxc/incus/blob/v7.8.0/shared/api/init.go
- https://github.com/lxc/incus/blob/v7.8.0/shared/api/certificate.go
- https://github.com/lxc/incus/blob/v7.8.0/client/incus_server.go (`ApplyServerPreseed`)
- https://github.com/lxc/incus/blob/v7.8.0/cmd/incusd/certificates.go ("Certificate already in trust store")
- https://github.com/lxc/incus/blob/v7.8.0/cmd/incus/config_trust.go
- https://github.com/lxc/incus/blob/v7.8.0/doc/howto/initialize.md
- https://github.com/lxc/incus/blob/v7.8.0/doc/api-extensions.md (`init_preseed_certificates`)
- https://github.com/NixOS/nixpkgs/blob/nixos-26.11/nixos/modules/virtualisation/incus.nix
- https://github.com/lxc/terraform-provider-incus/blob/v1.2.1/docs/index.md
- https://github.com/lxc/terraform-provider-incus/blob/v1.2.1/internal/provider/provider.go
- https://github.com/lxc/terraform-provider-incus/blob/v1.2.1/internal/provider-config/config.go
- https://github.com/lxc/terraform-provider-incus/blob/v1.2.1/docs/resources/certificate.md
- https://linuxcontainers.org/incus/docs/main/authentication/

## A4. Creating a scoped Cloudflare token from OpenTofu (provider v5)

### Answer

- Latest provider is **v5.30.0** (2026-12-05). `~> 5.0` picks it up. The v4 line is still patched (v4.52.12).
- Resources:
  - `cloudflare_api_token`: user-owned. The creating token needs **"API Tokens Write"**, labelled User > API Tokens > Edit in the dashboard, which the "Create additional tokens" template grants.
  - `cloudflare_account_token`: account-owned. Needs **"Account API Tokens Write"**, labelled Account > Account API Tokens > Edit. Requires `account_id`.
- Arguments (both resources): `name` (required); `policies` (required list of `{ effect = "allow"|"deny", permission_groups = [{ id }], resources = <string> }`); optional `condition = { request_ip = { in = [...], not_in = [...] } }`, `expires_on`, `not_before` (RFC 3339) and `status`.
- **`resources` is a String holding a JSON object.** Use `jsonencode({...})`. The current docs examples do this. Older issues show map literals, which the schema no longer matches.
- Token value: `value` (String, Sensitive, read-only). The API returns it only on create, and the provider keeps it in state. There is no write-only `value_wo`; issue #6964, asking for one, is open. Edge's state encryption covers this.
- Permission-group lookups. The `name` and `scope` filters must be **URL-encoded**.
  - `cloudflare_api_token_permission_groups_list`: args `name`, `scope`, `max_items`; output `result[*].{id,name,scopes,category,is_selectable}`. Needs "API Tokens Read" or "API Tokens Write".
  - `cloudflare_account_api_token_permission_groups_list`: the same plus `account_id`. Needs "Account API Tokens Read" or "Account API Tokens Write".
  - Single-object variant: `cloudflare_account_api_token_permission_groups`, with output `permission_groups`.
  - The DNS edit group is named `DNS Write` with scope `com.cloudflare.api.account.zone`.
- Resource key formats:
  - One zone: `"com.cloudflare.api.account.zone.<ZONE_ID>" = "*"`
  - All zones of an account: `"com.cloudflare.api.account.<ACCOUNT_ID>" = { "com.cloudflare.api.account.zone.*" = "*" }` (a nested object inside the `jsonencode`)

### Example: account-owned token for cert-manager, DNS Write on one zone

```hcl
data "cloudflare_account_api_token_permission_groups_list" "dns_write" {
  account_id = var.cloudflare_account_id
  name       = "DNS%20Write"                         # URL-encoded
  scope      = "com.cloudflare.api.account.zone"
}

resource "cloudflare_account_token" "cert_manager" {
  account_id = var.cloudflare_account_id
  name       = "cert-manager-dns01"

  policies = [{
    effect            = "allow"
    permission_groups = [{ id = data.cloudflare_account_api_token_permission_groups_list.dns_write.result[0].id }]
    resources = jsonencode({
      "com.cloudflare.api.account.zone.${var.zone_id}" = "*"
    })
  }]
}

output "cert_manager_token" {
  value     = cloudflare_account_token.cert_manager.value
  sensitive = true
}
```

For a user-owned token, use `cloudflare_api_token`, drop `account_id`, and use `cloudflare_api_token_permission_groups_list`.

### Known issues

- #7241 (closed as an API-side matter): for account tokens scoped to a **single zone**, the API runs a "common permission check", and the creator must itself hold each permission group on that zone. Otherwise it returns 400, code 1001. Your OpenTofu token holds DNS Edit on all zones, so this passes once the token also has Account API Tokens Write.
- Older v5 bugs, all closed: perpetual drift (#5548), empty `value` after recreate (#5967), recreate on every apply for `cloudflare_account_token` (#5848), inconsistent result after renaming (#6092), permission-group changes failing (#7125), `expires_on` not unsettable (#7131), slow plans in 5.13+ (#6917). Pin a recent 5.x and watch the first plans for drift.
- The token value is known only after create. Rotating means `-replace`, and the old token is deleted.

### Differs from plan

- Spec line 203 says you create the cert-manager token by hand. Creating it in OpenTofu would be a change: raise it as a decision before switching.
- **The current OpenTofu token (Zone:Zone:Edit and Zone:DNS:Edit) cannot create tokens.** It would need Account API Tokens Write (for `cloudflare_account_token`) or User API Tokens Edit (for `cloudflare_api_token`). Both are powerful: a token with them can mint tokens with any of the owner's access. That widens the CI secret's blast radius considerably.
- The token value would sit in edge (or cluster) state. That state is encrypted, so the risk is acceptable, but it is a second copy beyond the Kubernetes Secret.

### Confidence

High for resource and argument names, the `value` attribute, data source names and filters, versions and required permissions. Medium on whether a token-creating token is worth the extra privilege; that is a judgement call for the owner.

### Sources

- https://github.com/cloudflare/terraform-provider-cloudflare/blob/main/docs/resources/api_token.md (identical to the v5.30.0 tag)
- https://github.com/cloudflare/terraform-provider-cloudflare/blob/main/docs/resources/account_token.md
- https://github.com/cloudflare/terraform-provider-cloudflare/blob/main/docs/data-sources/api_token_permission_groups_list.md
- https://github.com/cloudflare/terraform-provider-cloudflare/blob/main/docs/data-sources/account_api_token_permission_groups_list.md
- https://github.com/cloudflare/terraform-provider-cloudflare/releases (v5.30.0)
- https://developers.cloudflare.com/fundamentals/api/how-to/create-via-api/
- Issues #7241, #6964, #5548, #5967, #5848 at https://github.com/cloudflare/terraform-provider-cloudflare/issues

## Appendix: Talos 1.15 vs 1.14
- v1.15.0 shipped 2026-12-23 with Kubernetes 1.38.0. Talos 1.14 is still getting patches (v1.14.9 on 2026-12-22).
- No stable OpenTofu provider supports 1.15 yet (v0.13.0-beta.1 only). Its notes say "a 1.15 node rejects a config with an older Kubernetes version" (supported range 1.33–1.38). Staying on 1.14.x with provider 0.12.0 is the consistent choice for now.
- Extension names are unchanged on the Factory for 1.15.0. The Factory serves `metal-amd64.raw.zst`, `.raw.xz`, `.qcow2` and `.iso` for both 1.14.9 and 1.15.0.
- 1.15 adds `MacVLANConfig` and `VXLANConfig`, `system_disk`/`boot_disk` variables in volume selectors, and deprecates `.cluster.etcd` and `.machine.seccompProfiles`. The networking documents used above (`LinkConfig`, `ResolverConfig`, `HostnameConfig`) carry over.
- Sources: https://github.com/siderolabs/talos/releases/tag/v1.15.0, https://github.com/siderolabs/terraform-provider-talos/releases/tag/v0.13.0-beta.1
