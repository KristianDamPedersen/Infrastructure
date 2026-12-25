# Homelab handover spec

Dec 11, 2026 · @Kristian · last updated Dec 16, 2026

**Status (Dec 25, 2026):** phase 1 mostly done (the offline copy of the age key is still open). Phases 2 to 7 done: node-1 deploys `main` through comin, is on the tailnet, runs Incus as a one-member cluster with `labbr0`, and sends ntfy alerts, including from a Wi-Fi watchdog; `tofu/seed` has created the object storage in Frankfurt; OpenTofu runs in GitHub Actions (ADR-0005); `tofu/edge` manages the Cloudflare zone, the backup buckets and the tailnet policy, and node-1 is tagged `tag:node` and routes `10.30.0.0/24` into the tailnet. `tofu/cluster` runs two Talos v1.14.9 VMs (Kubernetes v1.37.1) behind an approval gate, and `tofu/platform` has installed Cilium and the Flux Operator (ADR-0006, ADR-0007); Flux reconciles `flux/clusters/home` from `main`. Spikes 1 to 3 passed. The developer platform is designed (ADR-0008 to ADR-0012): projects as tenants in one tenant list, public and internal Gateways, and one Authentik for workforce and customers. Phase 8's research is done and its plan is a sequence of 13 PRs (section 10); next is PR 8.1. Architecture decision records live in `docs/decisions/`, and the decision log links to them. Section 13 holds every *verify* outcome so far.

## 1. Summary

The lab runs on one 16 GB laptop today and is designed so a second node, and later a third, can join without a redesign. Both laptops connect over Wi-Fi only, so each one routes traffic for its own VMs. The first service is Immich, replacing Google Photos for two people. Deploying it touches every layer: NixOS on the metal, VMs built by OpenTofu, Talos Kubernetes, Flux, CloudNativePG databases, Longhorn storage, public HTTPS from the home IP and encrypted off-site backups to UpCloud. GitHub Actions runs OpenTofu, and Authentik provides single sign-on from day one.

This document is a handover for implementation in Claude Code. Sections 2 to 8 record decisions and constraints. Section 9 specifies Immich, section 10 gives the build order with acceptance criteria, and section 13 lists facts to check against current docs before writing code. Anything marked *verify* was true when researched but depends on versions that move.

**Working through it in Claude Code.** One phase per session, in order. Run the phase's *Done when* check before moving on, run each risk spike at the point section 10 names, and write every *verify* outcome back into this spec, including anywhere reality differed from the plan.

**Goals**

- Everything declarative in one Git repo, reconciled by pulling: comin for NixOS machines, Flux for the cluster.
- Every layer has exactly one owner, so no two tools fight over the same resource.
- A hard ceiling on cloud spend: UpCloud prepaid credit with automatic top-up off.
- Portfolio quality: CI on every change, written decisions, and restore drills that are actually run.

**Not in phase 1:** high availability, GPU machine learning, a CDN, and monitoring. Section 12 covers when each comes in.

## 2. Decision log

Each row is settled unless section 13 reopens it. Rows with an architecture decision record link to it; the record holds the context, the options considered and the consequences. Implementation should follow these choices and raise any conflict rather than quietly swapping a tool.

| Area | Decision | Why | Rejected |
| --- | --- | --- | --- |
| Host OS | NixOS flake on the metal, installed with nixos-anywhere and disko | Declarative, and the owner already works in Nix | Proxmox (not declarative); Proxmox on NixOS (experimental) |
| Nix layout | The dendritic pattern: flake-parts plus import-tree over `nix/`. Every file is a flake-parts module; features define `flake.nixosModules.<name>`, each host defines `<host>Configuration` across several files and builds `nixosConfigurations.<host>` | Matches the owner's personal NixOS repo; node-2 reuses the same features | A plain flake with a module list |
| Dev environment | devenv (`devenv.nix`) provides the workstation tools; `flake.nix` holds only `nixosConfigurations` | The owner's familiar stack | A flake devShell |
| Disk encryption | None on node-1 | Unattended reboots (comin kernel updates, power cuts, the Wi-Fi-loss drill) must not wait at a passphrase prompt. Secrets are SOPS-encrypted and backups are encrypted | LUKS with a boot prompt (the laptop's previous setup); ZFS native encryption with remote unlock; TPM unlock |
| Install method | `nixos-anywhere` with a custom kexec installer that joins the Wi-Fi, built locally and never committed (section 10, phase 3) | The laptop has no cable to the router and no USB stick is needed | A temporary network cable; the USB installer |
| Hypervisor | Incus, set up as a one-member cluster now. Each member's cluster address is its tailnet IP (node-1: `100.83.136.90:8443`), and the API is only reachable over Tailscale | Has a NixOS module and an OpenTofu provider; nodes join as they arrive. The tailnet address survives a new router or subnet, and leaves room for a hybrid setup | libvirt (no clustering); Proxmox; the LAN address (tied to the home network); a MagicDNS name (adds a DNS dependency to cluster traffic, and the IP can be pinned in the Tailscale admin console instead) |
| Host deploys | comin on every NixOS machine pulls `main` over HTTPS (the repo is public, so no deploy key); `nixos-rebuild --target-host` only for break-glass and for installing comin the first time | Pull-based like Flux; CI never gets SSH into the lab | colmena pushed from CI |
| Provisioning | OpenTofu with four separate states: `seed`, `edge`, `cluster` and `platform` ([ADR-0006](decisions/0006-split-cluster-into-cluster-and-platform.md)). `cluster` builds the image, VMs and Talos; `platform` installs Cilium, Flux and the Secrets inside the cluster | Small blast radius; a cluster change can never touch the bootstrap state, and every plan has known provider configuration | One state; Terraform; one `cluster` root with the kubernetes and helm providers fed from Talos resources (unknown on the first plan and after a rebuild) |
| Kubernetes | Talos Linux in Incus VMs: one control plane that runs no apps, and one worker | Immutable and API-driven, with an OpenTofu provider | k3s on NixOS |
| Cluster GitOps | Flux, installed by the Flux Operator: `tofu/platform` runs the operator's bootstrap module once, and Flux then manages itself and the operator from a `FluxInstance` in `flux/clusters/home/`, syncing the public repo over HTTPS with no credential ([ADR-0007](decisions/0007-bootstrap-flux-with-the-flux-operator.md)). The operator itself is managed from Git with `multitenancy.enabled: true`, sharing its values file with the bootstrap module (without it, a tenant with `admin` in its namespace could create a `ResourceSet` the operator applies as cluster-admin); its web UI stays off until Authentik guards it. Platform Flux objects run as `kustomize-controller` and `helm-controller` | The owner's existing tool; nothing commits to `main` and the cluster holds no Git credential | Argo CD; `flux_bootstrap_git` (commits to `main`, so its key needs a ruleset bypass); Flux manifests committed by hand (large regenerated diffs on every upgrade) |
| Database | CloudNativePG in the cluster: one small Postgres `Cluster` per app (Immich, Authentik), with roles, databases and extensions declared in Git | No Nix needed at apply time; Immich can have superuser on its own cluster; a streaming replica arrives with node 2; Immich's chart recommends it | A NixOS VM (pg-1) installed by nixos-anywhere, which needs Nix in the OpenTofu runner; ext-postgres-operator |
| Block storage | Longhorn on a dedicated Talos user volume; 1 replica now, 2 once node 2 joins | Replicated storage that grows with nodes and fits in 16 GB | Rook-Ceph (too heavy); NFS from host ZFS |
| Backups | CloudNativePG's Barman Cloud plugin for Postgres and the VolSync restic mover for volumes, both to UpCloud Object Storage | One encrypted off-site copy, as the owner chose | A second local backup repository |
| Public ingress | Straight to the home IP; the router forwards 80 and 443 to node-1, which hands them to one LoadBalancer IP on its private lab network | Full home upload bandwidth for video, no relay quota | UpCloud relay VPS (0.5 TiB fair-transfer allowance on the smallest plan); Cloudflare proxy (its terms bar video on free plans) |
| Gateway | Envoy Gateway (Gateway API) with cert-manager; Gateway API CRDs (experimental channel) from Envoy Gateway's chart with `CreateReplace`; two Gateways: public on `10.30.0.200` (port-forwarded) and internal on `10.30.0.201` (tailnet only), with `<name>.kristianpedersen.dk` and `<name>.int.kristianpedersen.dk` ([ADR-0012](decisions/0012-public-and-internal-gateways.md)) | Gateway API is the standard; CrowdSec can plug into Envoy (*verify*); an internal service stays off the internet even if its route is wrong | ingress-nginx; one Gateway with internal routes behind sign-in; the Tailscale Kubernetes operator |
| Protection | CrowdSec agents, a bouncer at the gateway and the community blocklist; lab network isolated from the home LAN by nftables on the host | Free, with shared threat data | Cloudflare |
| CNI | Cilium with kube-proxy replacement, LB-IPAM and L2 announcements | LoadBalancer IPs on bare metal from one component | flannel plus MetalLB |
| Secrets | SOPS with age everywhere: sops-nix on hosts, Flux decryption in the cluster, and secretspec (SOPS provider) for workstation secrets inside devenv. The admin age key is post-quantum (`age1pq1…`), stored only in 1Password and fetched with `SOPS_AGE_KEY_CMD` | One tool across every layer; no private key on disk | Vault; External Secrets; secretspec's keyring provider |
| OpenTofu state | `edge`, `cluster` and `platform` keep their state in the `tofu-state` bucket through the `s3` backend with a lock file. `seed` creates that storage and keeps its own state encrypted in Git ([ADR-0001](decisions/0001-seed-state-encrypted-in-git.md)). OpenTofu state encryption is on everywhere | State lives outside everything it builds | `seed`'s state in the bucket it creates; unencrypted state in Git |
| Object storage | One UpCloud Managed Object Storage service in `europe-2`, Frankfurt ([ADR-0002](decisions/0002-object-storage-in-frankfurt.md)), on a public endpoint with one user and key per bucket, each limited to its own bucket ([ADR-0003](decisions/0003-one-object-storage-user-per-bucket.md)). `tofu-state` is versioned through the `aws` provider ([ADR-0004](decisions/0004-bucket-versioning-through-the-aws-provider.md)) | Copenhagen refused new services; a leaked key exposes one bucket; UpCloud's provider can't turn on versioning | `europe-4`, Copenhagen; a private endpoint behind a VPN; one key for every bucket |
| Admin network | Tailscale only, with ACLs managed in OpenTofu | The owner's existing network | SSH or APIs open to the LAN |
| Cloud spend | UpCloud prepaid credit, automatic top-up off, low-balance alert from a scheduled GitHub Actions job with the UpCloud token CI already holds (UpCloud tokens can't be scoped, so none goes into the cluster) | A real ceiling on spend | Pay-as-you-go billing |
| DNS | Cloudflare, DNS only (proxy off on every record). `tofu/edge` manages the zone plus an apex and a wildcard record pointing at the static home IP. The domain stays registered at Hostinger; only its nameservers point at Cloudflare | Official OpenTofu provider and native cert-manager DNS-01; no per-app DNS changes | Hostinger DNS (no OpenTofu provider or cert-manager webhook found); deSEC (community provider and webhook); external-dns |
| Machine learning | Immich ML on CPU in phase 1 | Passing a laptop's discrete GPU into a VM is fragile | GTX 1050 passthrough (later, section 12) |
| Host networking | Wi-Fi only, with iwd joining the network and systemd-networkd doing DHCP. The interface keeps iwd's name `wlan0` (section 13). Each host routes for its VMs on a private Incus network (labbr0) with NAT out, and nftables DNATs 80 and 443 to the Gateway | A Wi-Fi client can't bridge other MAC addresses, and no wired connection is available | Bridging the VMs onto the LAN; a lab VLAN on the router (both need Ethernet) |
| OpenTofu runs | GitHub Actions on GitHub-hosted runners: plan on PRs from this repository, apply on merge, and `cluster` applies only after approval in a GitHub Environment; `platform` applies on merge like `edge`, because it can't replace a VM or delete data. Jobs that need the lab join the tailnet as ephemeral `tag:ci` nodes limited to the API ports. One age key, the only GitHub secret, decrypts `secrets/ci.sops.yaml`. `seed` stays on the workstation ([ADR-0005](decisions/0005-run-opentofu-in-github-actions.md)) | No service on a host with about 1 GB to spare; `edge` still runs when node-1 is down | Terrakube on node-1 (2 GB and seven containers); Atlantis on node-1; a self-hosted runner (GitHub advises against them on public repositories); workstation runs |
| cert-manager's DNS token | `tofu/edge` creates it as a `cloudflare_account_token` with `DNS Write` and `Zone Read` on this zone only (cert-manager finds no zone without `Zone Read`), and outputs it as sensitive; `platform` writes it as a Kubernetes Secret. `edge`'s own Cloudflare token gains `Account API Tokens Edit` | No hand-made token to rotate; the scope is reviewed in a PR | A token made by hand in the dashboard and kept in SOPS (the plan until phase 7) |
| OpenTofu code for the VMs | One `local.nodes` map in `tofu/cluster` (role, CPU, memory, root size, IP, Longhorn size) and `for_each` over it for VMs, machine configs and applies; Talos patches as YAML files (`patches/*.yaml`, `.tftpl` where values are filled in) rendered with `templatefile()` | One caller, so modules would add indirection without reuse; node-2's worker is one more map entry. YAML reads like the Talos docs, and machine configs are sensitive in plans anyway | `tofu/modules/incus-vm` and `talos-node` (the plan until phase 7); Talos patches written in HCL with `yamlencode()` |
| Secrets from `edge` in the cluster | `tofu/platform` writes each one as a `kubernetes_secret_v1` with write-only `data_wo`, in the phase that creates its namespace: cert-manager's token in phase 8, the `pg-backups` keys with CloudNativePG, the `immich-restic` key with VolSync and Immich | Flux owns every namespace and OpenTofu only the Secrets in it, so no namespace has two owners; each Secret lands with the app that reads it | Creating the namespaces in `platform` during phase 7 (two owners, with Flux's labels showing as drift) |
| Tailscale login from CI | Workload identity federation: a Tailscale trust credential exchanges the job's GitHub OIDC token for an ephemeral `tag:ci` node. Its client ID and audience are repository variables, not secrets | No Tailscale secret to store or rotate, and the age key stays the only GitHub secret | An OAuth client secret in `secrets/ci.sops.yaml` |
| Tailnet policy as code | One `tailscale_acl` in `tofu/edge`, written in HCL with `jsonencode()`. OpenTofu's Tailscale provider signs in with its own workload identity federation credential, which carries `tag:tofu`; `tag:tofu` owns `tag:node`, so OpenTofu can tag nodes | Plan comments show the policy diff field by field, and tags are shared values in one file | A HuJSON file read with `file()` (HuJSON isn't JSON, so every change shows as a whole replaced string); Tailscale's gitops-acl-action (a second tool owning the same resource) |
| node-1's Tailscale login | node-1 is tagged `tag:node` and keeps its node key, which never expires. The hand-made auth key in its SOPS file is read only when node-1 registers from scratch; refresh it, tagged `tag:node`, before a reinstall | No secret flows from OpenTofu state into a host's SOPS file | An OAuth client from `tofu/edge` in node-1's SOPS file (revisit when node-2 is installed) |
| Identity | Authentik in the cluster, deployed by Flux, its database in its own CloudNativePG cluster; apps sign in over OIDC, configured by Authentik blueprints in Git. Workforce users (the owner with an Authentik account, the second user with Google through an allowlisted OAuth source) are `internal` users; customers of public apps are `external` users who sign up per app, with one account across apps. Components choose `none`, `sso`, `b2c` or `gateway`; the admin interface is internal only ([ADR-0011](decisions/0011-workforce-and-customers-in-one-authentik.md)) | Single sign-on for both users from the start; no Redis needed since Authentik 2025.10; one instance serves workforce and customers | Authelia (lighter, but fewer protocols); local accounts per app; open Google enrollment (any Google account could sign up); a second Authentik for customers; an identity provider per app |
| App delivery | Own projects are tenants: one entry per project in one tenant list (`flux/tenants/tenants.yaml`), expanded by a Flux `ResourceSet` and read by OpenTofu. A project is one namespace and boundary (size preset with overrides, database, egress, secrets) with components that each ship a signed OCI chart from their own repo in `kristianpedersen-lab`, pulled by semver range; the platform generates each `HelmRelease`. Private repos through one read-only GitHub App ([ADR-0008](decisions/0008-projects-as-tenants-in-one-tenant-list.md)). Third-party apps stay platform-managed under flux/apps/ | App configuration lives with the app; the platform keeps control of exposure, access and resources; onboarding is one reviewed entry | App configuration copied into this repo; exact pins bumped by Renovate (more review, more noise); a folder per tenant; `HelmRelease`s shipped by the apps; automatic repo discovery |
| Project backups | Projects with a database back up to the shared `pg-backups` bucket, with one user per project limited to `pg-backups/<project>/` ([ADR-0009](decisions/0009-backup-users-limited-to-a-project-prefix.md)) | Keeps ADR-0003's intent without a bucket per project | A bucket per project; one key for every project |
| Project secrets | A project's own secrets are SOPS files in its repos, encrypted to an age key per project, delivered as a signed artifact and decrypted by a `Kustomization` per project ([ADR-0010](decisions/0010-app-secrets-with-a-key-per-project.md)) | Secrets live with the code, and one project's key can't read another's | SOPS files per project in this repo; External Secrets; Sealed Secrets |
| Developer platform | The organisation `kristianpedersen-lab` for app repos (this repo moves there later); `platform-kit` with a Helm library chart and reusable workflows; a .NET template repo; `catalog-info.yaml` in every repo from the start; Backstage after node 2, once the golden path is proven by hand | Portfolio-quality structure that still earns its place day to day; catalog files make Backstage cheap later | Backstage before the first app; templates without a shared library chart |
| Alerts | ntfy.sh Supporter plan ($5/month, see README) for a reserved topic only your account can use, plus access tokens. Senders: Flux Alerts, a backup-status CronJob, an UpCloud balance CronJob, the nightly OpenTofu drift plan in GitHub Actions, and on node-1 the `ntfy-send` script used by `notify@` OnFailure units, comin's build and deployment hooks and the Wi-Fi watchdog | One channel to the phone; hosted outside the lab, so it still works when the cluster is down | Self-hosted ntfy (it would go down with what it reports on); email; Discord |

## 3. Hardware and phase-1 sizing

Phase 1 runs on one laptop: an AMD Ryzen 5 3550H (4 cores, 8 threads), 16 GB RAM of which 15 GiB is usable because the integrated GPU reserves about 1 GiB, a GTX 1050, a 512 GB Micron 2200V NVMe disk and a Realtek RTL8821CE Wi-Fi 5 card (one antenna). It hosts two Talos VMs: a control plane that runs no apps, and a worker for Authentik, Immich, their databases and everything else. Everything requested fits with about 3 GB of RAM to spare (the table below assumes 16 GB). Moving OpenTofu runs from Terrakube on the host to GitHub Actions freed 2 GB; every component still gets an explicit memory limit rather than its default. A second laptop with similar specs arrives later. The existing Hostinger VPS is being decommissioned and plays no part.

**Laptop requirements before installing**

- Wi-Fi only, with a strong 5 GHz signal where the laptop sits. VMs sit on a routed network behind the host (section 7), and the Wi-Fi link caps upload and streaming speed.
- Virtualization (VT-x or AMD-V) enabled in the BIOS. IOMMU is only needed for the later GPU experiment.
- Closing the lid does nothing (`services.logind.settings.Login.HandleLidSwitch = "ignore"`, plus the external-power and docked variants), and the machine never sleeps (`systemd.sleep.settings.Sleep.Allow* = "no"`).
- Kept on mains power. The battery doubles as a small UPS.

**Resource budget (planned; take a baseline after phase 9, without apps, and the real measurement after phase 11 with Immich running)**

| Machine | vCPU | RAM | Disk |
| --- | --- | --- | --- |
| node-1 host: NixOS, Incus, ZFS with ARC capped at 512 MB | shared | 1.5 GB | 30 GB |
| talos-cp-1: control plane, no apps | 2 | 2 GB | 15 GB |
| talos-w-1: worker for every app and database | 4 | 8.5 GB | 30 GB system, 320 GB Longhorn |
| Headroom, backed by zram swap on the host |  | 4 GB planned, about 3 GB real | about 60 GB free in the ZFS pool |

The vCPU counts assume at least 6 CPU threads; the laptop has 8. CPU can be overcommitted safely, memory can't, so the memory limits below are what matters. They add up to 1.9 of 2 GB on the control plane and 7.9 of 8.5 GB on the worker. Flux runs on the control plane (it tolerates the taint, added in phase 8; phase 7 left it on the worker) to keep the worker within its limit:

| Workload | Node | Memory limit | If memory runs short |
| --- | --- | --- | --- |
| Talos, etcd and the Kubernetes control plane | cp-1 | 1.3 GB | Fixed; 2 GB is the smallest sensible control-plane VM |
| Flux controllers | cp-1 | 0.3 GB | Fixed |
| Cilium agent | both | 0.3 GB each | Fixed |
| Talos and kubelet | w-1 | 0.6 GB | Fixed |
| Authentik server and worker | w-1 | 1.5 GB | Below the documented 2 GB minimum on purpose. Alert on restarts caused by running out of memory; if it restarts, move 0.5 GB from Immich ML |
| Immich machine learning | w-1 | 1.5 GB | Models unload when idle (`MACHINE_LEARNING_MODEL_TTL`), so this is a peak; lower concurrency |
| Immich server | w-1 | 1 GB | Fixed |
| CloudNativePG `immich-db` | w-1 | 0.75 GB | `shared_buffers` 256 MB; lower it before anything else |
| Longhorn | w-1 | 0.7 GB | Fixed |
| CloudNativePG `authentik-db` | w-1 | 0.5 GB | `shared_buffers` 128 MB |
| Envoy Gateway, CrowdSec | w-1 | 0.3 GB each | Too low (phase 8 research): two Gateways mean two Envoy proxies, about 0.7 GiB of limits tuned; CrowdSec about 0.5 GiB tuned. Measured after phase 8's PR 8.8 before CrowdSec goes in |
| cert-manager, VolSync, CloudNativePG operator, Valkey | w-1 | 0.1 GB each | Fixed |

Turn on zram so a brief spike is compressed instead of killing a VM, take a baseline after phase 9 and the real measurement after phase 11 before changing any number. Node 2 is the real relief: Authentik and Immich ML move there, and the squeeze ends.

About 230 GB is left for the photo library once system disks, Longhorn overhead and snapshots are counted. The Google Photos export is about 50 GB, so the disk is no longer the tight limit; memory is.

## 4. Architecture

Nix builds the laptop; OpenTofu creates the VMs and every cloud resource; Flux runs everything inside Talos, including the databases. The router's port forward to node-1 is the only piece configured by hand.

&#91;embedded content: phase-1 architecture · one laptop, four owners\]

Outline colour shows each part's owner, and arrows show runtime traffic. The Gateway routes to both Immich and Authentik, each of which uses its own CloudNativePG cluster. The backup arrow carries CloudNativePG's WAL and base backups and VolSync's restic snapshots to UpCloud.

## 5. Repository layout and conventions

One repository, `Infrastructure` (public on GitHub), holds every layer. Its top-level folders match the four owners in section 4, and CI checks all of them on every pull request.

```
Infrastructure/
├── flake.nix, flake.lock    # inputs only; outputs = import-tree over nix/
├── devenv.nix, devenv.yaml  # workstation tools (sops, age, secretspec, ssh-to-age, later tofu,
│                            # talosctl, kubectl, flux, incus client, cilium-cli)
├── secretspec.toml          # declared workstation secrets, SOPS provider
├── .sops.yaml               # age recipients per path
├── .github/
│   ├── workflows/           # ci.yaml (checks), tofu.yaml (plan, apply, drift per root)
│   ├── actions/tofu/        # shared setup: OpenTofu, secrets per root, tailnet, Incus files, Talos ISO
│   └── scripts/             # plan-comment.sh (one comment per root), no-deletes.sh (VM guard)
├── secrets/                 # workstation.sops.yaml (secretspec's store), ci.sops.yaml (CI)
├── README.md                # running costs
├── nix/
│   ├── parts.nix            # flake-parts systems
│   ├── features/            # common, zfs, sops, wifi, wifi-watchdog, comin, tailscale,
│   │                        # incus, alerts
│   ├── hosts/node-1/        # default.nix, configuration.nix, hardware.nix, disks.nix, facter.json
│   └── secrets/             # node-1.sops.yaml
├── tofu/
│   ├── seed/                # object storage + state buckets; local encrypted state
│   ├── edge/                # DNS records, backup buckets and keys, Tailscale ACLs
│   ├── cluster/             # nodes.tf (node map), image, VMs, Talos (patches/), kubeconfig outputs
│   └── platform/            # Cilium, Flux Operator bootstrap, Secrets (ADR-0006)
├── flux/
│   ├── clusters/home/       # flux-system/flux-instance.yaml + ordered Kustomizations
│   ├── infra/controllers/   # cilium, cert-manager, envoy-gateway, longhorn, crowdsec,
│   │                        # cloudnative-pg + barman-cloud plugin, snapshot-controller, volsync
│   ├── infra/configs/       # issuer, gateway, LB pool, storage + snapshot classes,
│   │                        # admission policies, default network policies
│   ├── apps/{authentik,immich}/   # platform-managed: third-party charts configured here
│   └── tenants/tenants.yaml      # the tenant list: one entry per project (ADR-0008)
└── docs/                    # this spec, platform-contract.md, runbooks, decisions/ (ADRs),
                             # research/ (notes behind a phase's verify items)
```

**Conventions**

- Pin every version: `flake.lock`, OpenTofu provider lock files, HelmRelease chart versions and image tags. Renovate opens update PRs for Flux and OpenTofu; the update-flake-lock action opens weekly PRs for Nix.
- Flux Kustomizations apply in order with `dependsOn`: `infra-controllers`, then `infra-configs`, then `apps`.
- No plain-text secrets anywhere in the repo. Files named `*.sops.yaml` are encrypted, and CI fails if one isn't. The SOPS config file `.sops.yaml` matches that pattern too and is excluded from the check. gitleaks scans every PR for secrets elsewhere.
- Each OpenTofu root has its own backend key and never writes another root's state. Values pass between roots only as outputs: `platform` reads `cluster`'s and `edge`'s outputs with `terraform_remote_state`, decrypted through `remote_state_data_sources` in its encryption block (section 13), and anything a host needs is written to a SOPS file.
- comin applies `main`. A `testing-<host>` branch lets you try a host change before merging.
- Before merging a host change, check that `nixosConfigurations.<host>.config.system.build.toplevel` evaluates to a new path. A feature that is defined but not imported builds fine in CI and changes nothing.
- Network changes on node-1 (iwd, networkd, the firewall) run `nixos-rebuild dry-activate --target-host` first and must not restart the service that carries the connection. Arm a dead man's switch (`systemd-run --unit=deadman --on-active=15min systemctl reboot`) before testing one, and delete `testing-<host>` straight away if it cuts the connection, or comin deploys it again after the reboot.
- A oneshot service that failed is not started again by a switch; start it by hand after deploying the fix.
- Roll back from the systemd-boot menu. comin keeps its own profile (`system-profiles/comin`), so `nixos-rebuild --rollback` would use the stale `system` profile from the install.
- CI runs `nix flake check`, builds every `nixosConfiguration`, runs `tofu fmt -check` and `tofu validate` on each root, and renders `flux/` with flux-local or kubeconform. Each check is added in the phase that adds the code it checks (today: secrets and Nix). Apart from the OpenTofu workflow (section 6), CI never deploys anything. The `protect-main` ruleset requires a PR and the CI checks before merging to `main`.

**Projects from other repositories (tenants)**

Your own software is organised in **projects**. A project has one or more **components** (a frontend, an API, a worker), each in its own repository or in a project monorepo, in the GitHub organisation `kristianpedersen-lab`. Each component publishes a versioned, signed chart. This repo decides where a project runs, what it can reach and which hostnames it gets; each component's configuration stays in its own repo. Third-party apps configured here (Immich, Authentik) stay under `flux/apps/` as platform-managed apps, with the same namespace, quota and network-policy setup as tenants. ADR-0008 records the model.

**The tenant list.** `flux/tenants/tenants.yaml` holds one entry per project. Flux expands it with a `ResourceSet`; `tofu/edge` and `tofu/platform` read the same file with `yamldecode()`. Onboarding a project, adding a component or raising a limit is one pull request to that file.

```yaml
- project: shop
  size: medium              # small, medium or large: the namespace's quota
  limits:                   # optional overrides when the project outgrows its preset
    memory: 2Gi
  database: true            # one CloudNativePG cluster for the project
  egress: [api.stripe.com]  # internet access, filtered by domain name
  secrets: app              # project-owned secrets (ADR-0010)
  components:
    - name: web
      chart: oci://ghcr.io/kristianpedersen-lab/charts/shop-web
      version: ">=1.0.0 <2.0.0"
      exposure: public      # internal (default) or public (ADR-0012)
      hostnames: [shop.kristianpedersen.dk]
      auth: b2c             # none (default), sso, b2c or gateway (ADR-0011)
    - name: api
      chart: oci://ghcr.io/kristianpedersen-lab/charts/shop-api
      version: ">=1.0.0 <2.0.0"
```

**What each project gets**, generated from its entry:

- **Namespace** named after the project, with Pod Security `restricted`, the labels that let its components attach to the public or internal Gateway, and a `homelab/hostnames` annotation listing the hostnames its components may claim.
- **ResourceQuota and LimitRange** from the size preset and its overrides, which is where the memory budget in section 3 is enforced per project. A component scales freely inside that boundary; only a pull request here raises it.
- **ServiceAccount and a namespace-only RoleBinding.** Flux deploys every component as that account. Flux's multi-tenancy settings in the `FluxInstance` (no cross-namespace references, a default service account) and a policy that only allows sources from approved registries mean a tenant chart can't create cluster-wide resources, install CRDs or touch other namespaces.
- **Default-deny CiliumNetworkPolicy.** Inbound is allowed only from its Gateway and from its own namespace. Outbound is allowed to DNS and its own namespace (including its CloudNativePG pods). Internet access is opt-in through `egress`.
- **Platform-provided Secrets** with fixed names: `<project>-backup-s3` for database backups (ADR-0009), `<component>-oidc` from Authentik (ADR-0011), the GitHub App's pull Secret for private packages, and the project's `sops-age` key when it owns secrets (ADR-0010).
- **Per component, a source and a release:** an `OCIRepository` for its chart in GHCR with a semver range, so new minor and patch releases deploy on their own and a major version is a one-line change here. `verify` with cosign rejects anything not signed by that component repo's own workflow, so signing happens in the repo's own job, not inside a shared reusable workflow. The platform generates the `HelmRelease`; its values hold only what the platform knows: hostnames, Secret names and the service account.

**Building blocks for app repos.** `platform-kit` in the organisation holds a Helm library chart (Deployment, Service, HTTPRoute, CronJob, later more workload types) and reusable workflows for building and pushing; `template-dotnet-service` is the first golden-path template, a .NET web service with an optional database and `none`, `sso` or `b2c` sign-in prewired. The project name is the shared key everywhere: the namespace, `app.kubernetes.io/part-of` (set by the library chart), `spec.system` in each repo's `catalog-info.yaml`, and the `project-<name>` topic and `<project>-<component>` repo names on GitHub. Every repo carries a `catalog-info.yaml` from the start, so Backstage can build its catalog when it arrives. Until then, the tenant list is the overview of projects and their components.

**Routes.** The two Gateways, their wildcard certificates and their listeners belong to the platform (ADR-0012). Each listener only accepts routes from namespaces labelled for it, so a component's `exposure` decides whether it can be reached from the internet. Each component's chart ships its own `HTTPRoute`. A `ValidatingAdmissionPolicy` (built-in CEL) only accepts hostnames listed in the namespace's `homelab/hostnames` annotation, so no app can claim `auth.kristianpedersen.dk`. Apps may attach traffic policies, but admission policy caps timeouts and keeps rate limits on.

**Sign-in.** A component's `auth` field decides how it signs in (ADR-0011): `sso` and `b2c` get an OIDC client from an Authentik blueprint generated here, and `gateway` puts Authentik in front of an app with no login of its own through an Envoy Gateway `SecurityPolicy`. Either way, who may sign in is decided here, not in the app repo.

**The contract.** `docs/platform-contract.md` is what app repos code against: the Gateway name and namespace, hostname rules, Secret names, the CloudNativePG `ObjectStore` name, quota defaults, the labels the platform reads, and how to request internet access. A starter app template that follows it is a good first tenant.

## 6. Secrets and OpenTofu state

Every secret is encrypted with SOPS and age. Each one is created by exactly one tool and decrypted only where it's used. Age recipients:

- an admin key: yours, a post-quantum age key (`age1pq1…`) kept in 1Password (item `infrastructure-admin-key`, field `credential`), with an offline copy. It is separate from your SSH login key (`infrastructure-admin`), so replacing one never forces re-encrypting with the other
- the SSH host key of each NixOS machine, converted with `ssh-to-age`. Each host key is generated in 1Password before the install (node-1: item `node-1-ssh-host-key`) and copied onto the machine by `nixos-anywhere --extra-files`, so its secrets can be encrypted before it exists and decrypt on first boot
- one Flux cluster key
- one CI key, kept only as the GitHub Actions secret `SOPS_AGE_KEY`, which decrypts `secrets/ci.sops.yaml` for the OpenTofu workflow

`.sops.yaml` decides which recipients each path is encrypted for, using YAML anchors (`&admin`, `&node-1`) so each key is written once: `secrets/workstation.sops.yaml` goes to admin only, `secrets/ci.sops.yaml` goes to admin plus CI, `nix/secrets/node-1.sops.yaml` goes to admin plus node-1, `flux/**` will go to admin plus Flux, and so on.

| Secret | Created by | Stored as | Used by |
| --- | --- | --- | --- |
| UpCloud API token | You, by hand | secretspec, in `secrets/workstation.sops.yaml` (`UPCLOUD_TOKEN`), loaded per command with `secretspec run`; `secrets/ci.sops.yaml` for CI | OpenTofu |
| Object storage keys (tofu-state, pg-backups, immich-restic) | `tofu/seed`, `tofu/edge` | The `tofu-state` key in SOPS for your workstation and CI; app keys as Kubernetes Secrets written by the `platform` root in the phase that needs them | OpenTofu backends, CloudNativePG, VolSync |
| State passphrases for `edge`, `cluster` and `platform` | You, once | secretspec and `secrets/ci.sops.yaml`, with a copy in 1Password | OpenTofu state encryption |
| CI age key | You, once | The GitHub Actions secret `SOPS_AGE_KEY`; its recipient in `.sops.yaml` | The OpenTofu workflow |
| Tailscale trust credential for CI (workload identity federation, `tag:ci`, ephemeral nodes) | You, by hand in the admin console; `tofu/edge` owns the ACL from phase 6 | Not a secret: the client ID and audience are the repository variables `TS_OAUTH_CLIENT_ID` and `TS_AUDIENCE` | The OpenTofu workflow's `cluster` jobs |
| Tailscale trust credential for OpenTofu (workload identity federation, scopes `policy_file` and `devices:core`, `tag:tofu`) | You, by hand in the admin console. Trust credentials can't be edited, so a change means a new credential | Not a secret: the repository variables `TS_TOFU_CLIENT_ID` and `TS_TOFU_AUDIENCE` | The Tailscale provider in `tofu/edge` |
| Tailscale auth key, tagged `tag:node` (only for a reinstall) | You, by hand in the admin console; expires after at most 90 days, so refresh it before a reinstall | `nix/secrets/node-1.sops.yaml` | node-1, only when it registers from scratch |
| Flux age key (post-quantum works since Flux 2.9) | You, once | `secrets/ci.sops.yaml`; `tofu/platform` creates the `sops-age` Secret through the Flux Operator bootstrap module | kustomize-controller |
| Git deploy keys (read-only) | You, or the GitHub provider | Flux bootstrap | Flux only. comin pulls the public repo over HTTPS and needs none |
| Cloudflare API token for OpenTofu (`Zone · Zone · Edit`, `Zone · DNS · Edit`, and from phase 7 `Account API Tokens Edit`) | You | secretspec and `secrets/ci.sops.yaml` | `tofu/edge` |
| Cloudflare API token for cert-manager (`DNS Write` on this zone only) | `tofu/edge` (`cloudflare_account_token`) | `edge`'s encrypted state; a Kubernetes Secret written by `tofu/platform` | cert-manager DNS-01 |
| Incus client certificate for CI (restricted to the `default` project) | You, once | Key in `secrets/ci.sops.yaml`; the public certificate in the repo, trusted on node-1 by an idempotent systemd unit | The Incus provider in `tofu/cluster` |
| Immich database credentials | CloudNativePG | Kubernetes Secret in the `immich` namespace | Immich |
| restic repository password | You | SOPS in `flux/apps/immich/` | VolSync |
| Wi-Fi passphrase (`wifi-passphrase`) | You | `nix/secrets/node-1.sops.yaml`; sops-nix renders iwd's `/var/lib/iwd/khazad-dum.psk` from a template | iwd on node-1 |
| node-1 SSH host key | You, in 1Password | 1Password; on node-1's disk in `/etc/ssh/` | sshd, sops-nix |
| Authentik secret key and bootstrap admin password | You, once | SOPS in flux/apps/authentik/ | Authentik |
| Google OAuth client (ID and secret) | You, in Google Cloud Console; scopes `openid email profile` only | SOPS in flux/apps/authentik/ | Authentik's Google source |
| User list (both email addresses, the Google allowlist) | You | SOPS in flux/apps/authentik/, so no email address is public | Authentik blueprints |
| Immich OIDC client secret | You, once | SOPS, read by both the Authentik blueprint and the Immich release | Authentik, Immich |
| ntfy topic name and access tokens | You, once, in the ntfy.sh account | `NTFY_TOPIC`/`NTFY_TOKEN` in secretspec; `ntfy-topic`/`ntfy-token` in `nix/secrets/node-1.sops.yaml`; later flux/ and `secrets/ci.sops.yaml`. One token per sender, so each can be revoked alone | Every alert sender |

**OpenTofu state**

- `tofu/seed` uses a local state file, encrypted with OpenTofu state encryption (passphrase key provider) and committed to Git ([ADR-0001](decisions/0001-seed-state-encrypted-in-git.md)). It creates the UpCloud Managed Object Storage service in `europe-2` ([ADR-0002](decisions/0002-object-storage-in-frankfurt.md)), the versioned `tofu-state` bucket ([ADR-0004](decisions/0004-bucket-versioning-through-the-aws-provider.md)) and one user and key per bucket ([ADR-0003](decisions/0003-one-object-storage-user-per-bucket.md)). Nothing else ever manages these. It runs only from your workstation, with `secretspec run`.
- `edge`, `cluster` and `platform` use the `s3` backend in `tofu-state`, one key per root (`edge/terraform.tfstate`, `cluster/terraform.tfstate`, `platform/terraform.tfstate`), with `use_lockfile = true`. State encryption stays on; the passphrases live in secretspec and `secrets/ci.sops.yaml`.
- Break-glass when GitHub Actions is unavailable: apply from your workstation with `secretspec run`. The backend is the same, so nothing has to be switched. The restore drills in section 11 include this once.
- Keep every state passphrase in your password manager as well. Losing one makes that state unreadable.

**How infrastructure changes flow**

Every change under `tofu/edge/` or `tofu/cluster/` goes through a PR with its plan posted on it, and only a merge to `main` can apply it ([ADR-0005](decisions/0005-run-opentofu-in-github-actions.md)). The workflow runs on GitHub-hosted runners; nothing in the lab listens for GitHub.

1. A PR changes files under `tofu/edge/` or `tofu/cluster/`. Path filters pick the affected roots.
2. The workflow runs only for PRs from branches in this repository. PRs from forks get no secrets and run no plan.
3. The job decrypts `secrets/ci.sops.yaml` with the CI age key, runs `fmt -check`, `validate` and `plan`, and posts the plan as a PR comment, updated on later pushes. Only `cluster` jobs join the tailnet, as an ephemeral `tag:ci` node whose ACL allows the Incus, Talos and Kubernetes API ports and nothing else. `edge` talks only to public APIs.
4. After merge, `edge` applies automatically. `cluster` plans, then waits for approval in the `cluster` GitHub Environment, because a bad plan there can replace a Talos node.
5. A nightly scheduled plan per root uses `-detailed-exitcode` and posts to ntfy when the plan isn't empty.

A `concurrency` group per root keeps two runs from overlapping, on top of the backend's lock file. Plans and logs are public on a public repository, so every secret variable and output is marked `sensitive`. When a change needs `edge` before `cluster` (a new bucket the cluster uses), split it into two PRs and merge them in that order.

**Outputs that other layers need.** CI never commits to Git. The `cluster` root reads `edge`'s outputs and writes them as Kubernetes Secrets with the Kubernetes provider: bucket keys for CloudNativePG and VolSync, and the DNS token for cert-manager. Flux manifests reference those Secrets by name. node-1 is tagged `tag:node` by `tofu/edge`, so its node key never expires; the hand-made auth key in its SOPS file only matters for a reinstall (decision log). Anything else a host needs from OpenTofu goes through a small `just sync-secrets` command that writes the SOPS file and opens a PR.

## 7. Network and public ingress

Both laptops connect over Wi-Fi only, so the VMs can't join the home LAN directly: a Wi-Fi client can't pass on frames from other MAC addresses. Each host routes for its own VMs instead. They sit on a private Incus network behind it, the router forwards ports 80 and 443 to the host's Wi-Fi address, and nftables on the host hands them to one Cilium LoadBalancer IP where Envoy Gateway terminates TLS. Admin traffic only ever goes over Tailscale.

**Addressing** (home LAN values are real; the lab network values are still the plan)

| Network or host | Address | Notes |
| --- | --- | --- |
| Home LAN | 192.168.111.0/24 | Waoo Smart WiFi 4960XR at 192.168.111.1; its DHCP pool is .2 to .254 |
| node-1 Wi-Fi | 192.168.111.50 | DHCP reservation in the router for MAC 70:66:55:86:35:41 (the hardware address, not randomized); target of the port forward |
| Lab network `labbr0` | 10.30.0.0/24 | Incus-managed bridge on node-1; the host is 10.30.0.1 and NATs outbound traffic |
| talos-cp-1 | 10.30.0.10 | Fixed DHCP lease from Incus (`ipv4.address` on the NIC, set by OpenTofu) |
| talos-w-1 | 10.30.0.11 | Fixed lease, set the same way; the only node that announces LoadBalancer IPs |
| LB-IPAM pool | 10.30.0.200 to .220 | Cilium L2 announcements on `labbr0` |
| Envoy Gateway (public) | 10.30.0.200 | Where node-1 sends forwarded 80 and 443 |
| Envoy Gateway (internal) | 10.30.0.201 | Reachable only over the tailnet through node-1's subnet route; `*.int.kristianpedersen.dk` points here (ADR-0012) |

The Incus bridge exists only inside the host, so Cilium's L2 announcements work normally there, and the Wi-Fi link never sees a VM's MAC address. Incus's DHCP gives each VM its fixed address from first boot, which also covers Talos maintenance mode.

**nftables on node-1.** The NixOS firewall runs on nftables (`networking.nftables.enable`, which the Incus module requires). It opens 22 and Tailscale's 41641 everywhere, the Incus API (8443) only on `tailscale0`, and only DHCP and DNS (UDP 53 and 67, TCP 53) on `labbr0`, so lab VMs can't reach the host's SSH. The rules below live in their own table, `inet lab`, in `nix/hosts/node-1/lab-network.nix`, tested in spike 1:

- Port forward: TCP 80 and 443 arriving on the Wi-Fi interface are DNATed to 10.30.0.200. Don't SNAT this traffic. The VMs route through the host, so replies come back the same way and CrowdSec sees real client IPs.
- Outbound: lab traffic to the internet is masqueraded by Incus (`ipv4.nat`). Make sure that masquerade doesn't also catch the forwarded traffic.
- Isolation: drop new connections from `labbr0` to 192.168.111.0/24. From the home LAN, only the forwarded 80 and 443 reach the lab. Accept `ct state established,related` from `wlan0` to `labbr0` before the drop, or the replies to the lab's own (masqueraded) internet traffic are dropped too.
- Incus writes its own nftables rules for `labbr0`. The NixOS rules sit in a separate table, and NixOS's `flushRuleset` is off, so a reload only replaces NixOS's own tables (checked in spike 1). Tailscale still uses the iptables-nft interface, so its `ts-input` and `ts-forward` chains show up in the `ip filter` table.

**Wi-Fi on the hosts**

- iwd joins the network and systemd-networkd does DHCP (`networking.useNetworkd = true`). The passphrase comes from sops-nix through a template at `/var/lib/iwd/<SSID>.psk`. Prefer 5 GHz, with the laptop where the signal is strong (node-1 sees about -61 dBm).
- Wi-Fi power saving off: iwd `DriverQuirks.PowerSaveDisable = "*"`, plus `rtw88_pci disable_aspm=y` and `rtw88_core disable_lps_deep=y` for the Realtek card. This took ping from node-1 from 58–77 ms to 3–5 ms. The regulatory domain is set to DK. The machine never sleeps.
- A watchdog (`nix/features/wifi-watchdog.nix`) pings the router and 1.1.1.1 every minute and only counts a failure when neither answers. After 3 failed minutes it restarts iwd, after 6 it reloads the `rtw88_8821ce` driver, after 10 it reboots, and then once an hour. Its state lives in `/var/lib/wifi-watchdog`, so after recovery, even after a reboot, it sends an ntfy alert saying how long the Wi-Fi was down and what it did. It depends on the `alerts` feature for `ntfy-send`.
- The Wi-Fi link between laptop and router caps every upload and video stream. Measure it once with iperf3 so you know the ceiling.

**Request path for `photos.kristianpedersen.dk`**

1. DNS: the wildcard record resolves to the home IP.
2. The router forwards 443 to node-1 at 192.168.111.50.
3. nftables on node-1 DNATs it to 10.30.0.200 on `labbr0`, where Cilium answers from talos-w-1.
4. Envoy Gateway terminates TLS with a cert-manager Let's Encrypt certificate. Use a DNS-01 wildcard if the DNS provider is supported; otherwise HTTP-01 per host over port 80.
5. The CrowdSec bouncer checks the client IP against local decisions and the community blocklist.
6. The HTTPRoute sends the request to the `immich-server` Service.

At home, `photos.kristianpedersen.dk` resolves to the public IP. That only works if the router supports NAT loopback. If it doesn't, add a local DNS override pointing the domain at 192.168.111.50 so phones on home Wi-Fi still reach Immich.

**Gateway and CrowdSec settings**

- Immich uploads large videos, so give the Immich route a long request timeout (15 minutes or more) and no body size limit. Use Envoy Gateway's ClientTrafficPolicy and BackendTrafficPolicy.
- CrowdSec agents read Envoy's access logs. Exclude the Tailscale range and the home LAN, and watch for false positives from bursts of thumbnail requests in the Immich app. How the bouncer plugs into Envoy Gateway is the main item to *verify* here.
- Expose nothing on the public Gateway except routes meant to be public. Longhorn's UI, Flux's UI, Backstage, Authentik's admin interface and every component with `exposure: internal` attach to the internal Gateway, and Talos stays on Tailscale.

**Tailscale.** The tailnet is `KristianDamPedersen@github`; `tofu/edge` owns its policy since phase 6 (`tofu/edge/tailscale.tf`), and the admin console is read-only by convention. node-1 is tagged `tag:node` and is a subnet router for 10.30.0.0/24 (`nix/hosts/node-1/lab-network.nix`); the policy's `autoApprovers` approve that route for `tag:node`. The owner's login reaches everything, including the lab network. `tag:ci` reaches only the Incus API on node-1 (8443); phase 7 adds the Talos (50000) and Kubernetes (6443) API ports on the lab network. Any other user gets nothing until a grant names them. The policy's `tests` assert the `tag:ci` limits and the owner's access on every apply.

## 8. Storage and backups

Photos live on a Longhorn volume, and each app's database lives in its own CloudNativePG cluster, also on Longhorn. Everything is backed up nightly to UpCloud Object Storage, which is the one off-site copy. Until node 2 joins, Longhorn runs with a single replica, so that off-site copy is the only protection against losing the laptop's disk.

**Disk layout on node-1 (disko)**

- No disk encryption (decision log). The disk is addressed as `/dev/disk/by-id/nvme-eui.000000000000000100a07519238f128f`.
- 1 GB EFI partition (systemd-boot), plus one ZFS pool `tank` over the rest of the disk (472 GB), with `ashift=12`, `compression=zstd` and `atime=off`. `networking.hostId` is `9eb71d93` and must never change.
- Datasets `root` (/), `nix` (/nix) and `log` (/var/log). The dataset `tank/incus` has no mountpoint and is the Incus storage pool `local`, so VM disks are ZFS volumes. The pool is created by hand when bootstrapping (phase 3), because its `source` is member-specific in a cluster.
- ZFS ARC capped at 512 MB (`zfs.zfs_arc_max=536870912`) to protect VM memory, and monthly scrubs on.

**Longhorn**

- `talos-w-1` gets a second 320 GB disk. A Talos `UserVolumeConfig` mounts it at `/var/mnt/longhorn`, and Longhorn's default data path points there. Longhorn runs on workers only.
- The Talos image comes from the Image Factory with the `siderolabs/iscsi-tools` and `siderolabs/util-linux-tools` extensions. `siderolabs/qemu-guest-agent` was dropped in phase 7: it does nothing under Incus (section 13).
- The `longhorn-system` namespace gets the `privileged` pod security level.
- StorageClass `longhorn` is the default, with replica count 1 now and 2 after node 2 joins. A VolumeSnapshotClass for Longhorn, plus the snapshot-controller, lets VolSync take consistent snapshots.
- Immich volumes: `immich-library` (RWO, starting at 200 Gi, can grow) and `immich-ml-cache` (10 Gi). CloudNativePG volumes: immich-db (20 Gi) and authentik-db (5 Gi).

**Backups**

| Data | Tool | Schedule | Target bucket | Retention |
| --- | --- | --- | --- | --- |
| PostgreSQL (immich-db, authentik-db) | CloudNativePG Barman Cloud plugin: WAL archiving plus a daily base backup | Continuous | `pg-backups` | 14 days |
| Immich library volume | VolSync ReplicationSource with the restic mover, from a Longhorn snapshot | Nightly, 03:00 | `immich-restic` | 7 daily, 4 weekly, 6 monthly |
| OpenTofu state | Bucket versioning | On every write | `tofu-state` | 30 versions |
| Everything else | Git | On merge | GitHub | Full history |

Turn off Immich's built-in database dump. It needs superuser rights (it runs `pg_dumpall`), and CloudNativePG's backups already cover the database. The ML cache isn't backed up because it rebuilds itself.

**Cost guardrails.** UpCloud runs on prepaid credit with automatic top-up off, and a low-balance alert should fire well before the balance reaches zero. restic's retention prunes old snapshots, and the buckets have no public access.

## 9. First use case: Immich end to end

Immich replaces Google Photos for two people at `https://photos.kristianpedersen.dk`. The phone apps back up over that public URL. Metadata lives in Immich's own CloudNativePG cluster and originals on a Longhorn volume; both go to UpCloud every night. It's the first app because it touches every layer: Postgres with a vector extension, a large persistent volume, background workers, single sign-on, public HTTPS for mobile clients, and backups worth testing.

**Components**

| Part | Where it runs | Owner | Notes |
| --- | --- | --- | --- |
| immich-server | Deployment from the official `immich` chart | Flux | Pin `image.tag`; the chart doesn't follow Immich releases |
| immich-machine-learning | Deployment, CPU only | Flux | Memory limit 1.5 Gi; model cache on `immich-ml-cache` |
| Valkey | The chart's bundled Valkey (`valkey.enabled: true`) | Flux | No persistence needed |
| Database | CloudNativePG `Cluster` named `immich-db`, one instance, 20 Gi | Flux | Image with VectorChord; see below |
| Library | PVC `immich-library`, Longhorn | Flux | Passed to the chart as `immich.persistence.library.existingClaim` |
| Public route | HTTPRoute `photos.kristianpedersen.dk` on the shared Gateway | Flux | Long timeouts, no body limit |
| Sign-in | Authentik OIDC application | Flux | Defined by a blueprint in `flux/apps/authentik/` |
| Backups | Barman Cloud plugin for the database, VolSync for the library | Flux | Daily base backup plus continuous WAL; nightly restic |

**Database.** Immich expects superuser rights and needs the VectorChord extension. Because `immich-db` belongs to Immich alone, granting that is safe:

- Image: a CloudNativePG-compatible PostgreSQL image that includes VectorChord and pgvector, at a version the pinned Immich release supports (*verify* which image; Immich's chart repo has a CloudNativePG example).
- `postgresql.shared_preload_libraries: ["vchord.so"]`, `shared_buffers` 256 MB.
- `bootstrap.initdb` creates database `immich` owned by role `immich`, and `postInitApplicationSQL` runs `CREATE EXTENSION IF NOT EXISTS vchord CASCADE` and `earthdistance CASCADE`.
- The `immich` role is a managed role with `superuser: true`, so Immich can run its own extension upgrades.
- Immich reads its connection details from the `immich-db-app` Secret that CloudNativePG creates.
- Backups: an `ObjectStore` pointing at `pg-backups/immich/`, a daily `ScheduledBackup`, continuous WAL archiving, and 14 days of retention.
- Pin the database image together with the Immich image tag, so Renovate updates them in one PR. Immich refuses to start if VectorChord falls outside its supported range.

Authentik uses the same pattern without extensions: `authentik-db`, 5 Gi, `shared_buffers` 128 MB, backed up to `pg-backups/authentik/`.

**Flux layout for the app**

```
flux/apps/immich/
├── namespace.yaml
├── database.yaml            # CloudNativePG Cluster, ObjectStore, ScheduledBackup
├── pvc.yaml                 # immich-library, immich-ml-cache
├── helmrelease.yaml         # immich chart, pinned; valkey enabled; OIDC settings
├── httproute.yaml           # photos.kristianpedersen.dk + traffic policies
├── volsync.yaml             # ReplicationSource, restic
└── secrets.sops.yaml        # restic password, OIDC client secret
```

**Users and migration**

- Both people sign in through Authentik over OIDC, and Immich creates their accounts on first login. The owner uses an Authentik account; the second user signs in with Google through Authentik's Google source, limited to her address by an allowlist. An Authentik blueprint in `flux/apps/authentik/` defines the Immich provider and application, so nothing is clicked together by hand. Set storage quotas in Immich's admin settings. Turn off password login in Immich's config file so Authentik is the only way in; immich-admin can turn it back on in an emergency. The mobile apps use the same OIDC login, with the app's callback added as an extra redirect URI (verify).
- Google Photos: export with Takeout and upload with the community `immich-go` CLI, which understands Takeout's metadata files (*verify* the current flags). Run the upload from the LAN or over Tailscale, not the public URL. The export is about 50 GB, well inside the 230 GB budget.
- Phones: server URL `https://photos.kristianpedersen.dk`, background backup on. Test once over mobile data so the public path is actually exercised.

## 10. Implementation plan

Build the lab in twelve phases, bottom layer first. Each phase ends with a check that proves it works before the next one starts. Phase 4 needs only the internet, so it can run alongside phase 3.

**Risk spikes, run as early as possible.** Five assumptions could change the design if they fail. Each one gets a throwaway test at the earliest point it can run, before anything is built on top of it. Record each result in section 13.

| Spike | Proves | Run it | If it fails |
| --- | --- | --- | --- |
| 1. Routed lab network | A throwaway Talos VM on `labbr0` gets its fixed lease, Cilium announces a LoadBalancer IP there, and node-1's DNAT reaches a test page from another device on the home LAN | Right after phase 3, before any OpenTofu code. Built by hand together; afterwards a short bullet summary of the steps goes in section 13, not a maintained runbook. **Passed** Dec 12, 2026 | Route the LB pool from node-1 to the worker's IP instead of L2 announcements, or DNAT to a NodePort |
| 2. Memory budget | Both Talos VMs fit within the limits in section 3, with about 3 GB of real headroom | After spike 1, a baseline at the end of phase 9, and the real measurement after phase 11. **Passed** Dec 16, 2026 (about 3 GiB to spare) | Lower Immich ML and Authentik limits first, and turn on zram earlier |
| 3. CI on the tailnet | A GitHub-hosted runner joins the tailnet as an ephemeral `tag:ci` node, reaches node-1's Incus API on `100.83.136.90:8443`, is refused on SSH, and disappears from the tailnet when the job ends | Start of phase 5. **Passed** Dec 23, 2026 | Apply `cluster` from your workstation until it's fixed; `edge` doesn't need the tailnet |
| 4. CloudNativePG with VectorChord | A cluster boots from an image with VectorChord, the `immich` role is superuser, and Immich's version check passes against it | Phase 9, before Authentik and Immich | Build a small image in CI: CloudNativePG's Postgres image plus VectorChord, pinned with the Immich version |
| 5. Immich mobile sign-in | Both phone apps sign in through Authentik over mobile data | Start of phase 11, before migrating any photos | Leave password login on until it works; web sign-in is unaffected |

1. **Prerequisites.** Accounts: UpCloud (prepaid, automatic top-up off), GitHub, Tailscale and a DNS provider. Also a domain, a DHCP reservation for the laptop's Wi-Fi address, virtualization enabled in the BIOS, your admin age key created and backed up, and an ntfy topic with an access token, subscribed in the ntfy app on your phone.
   - *Done when:* everything in section 13 marked "before phase 1" is answered.
   - *Status:* all questions answered; UpCloud, Cloudflare and the admin age key exist. ntfy is set up (Supporter plan, reserved topic, tested from the workstation: a token publishes, no token gets 403). UpCloud runs on prepaid credit with automatic top-up off; the low-balance alert becomes a Flux CronJob in phase 8. Still open: an offline copy of the age key.
2. **Repository and CI.** devenv with secretspec, `.sops.yaml`, and the CI workflow with the secrets checks (SOPS encryption and gitleaks), plus a ruleset that protects `main`. The flake and the folder skeleton moved to later phases: Git doesn't store empty folders, and each CI check arrives with the code it checks.
   - *Done when:* CI passes on a PR that changes only docs, and fails on a PR containing an unencrypted secret.
   - *Status:* done (PRs #1–#3; test PR #2 failed both checks and was closed).
3. **node-1.** `nix/hosts/node-1` with disko, ZFS, Wi-Fi with its passphrase from SOPS, nftables port forwarding and isolation, Incus preseeded as a one-member cluster with the labbr0 network, Tailscale as a subnet router, comin, OnFailure alerts to ntfy for comin and the Wi-Fi watchdog. The alert for low UpCloud credit moved to phase 8, as a Flux CronJob, the nftables port forwarding and isolation moved to spike 1, when there's something on `labbr0`, and the subnet route moved to phase 6, after node-1 was tagged.
   - *Done when:* node-1 is on the tailnet, `incus cluster list` shows it, and a commit changing the message of the day reaches it through comin without a push.
   - *How it was installed* (Dec 12, 2026), with no cable and no USB stick:
     1. A minimal config first: disko and ZFS, sops-nix, Wi-Fi, SSH and the power settings. Everything else comes later through comin.
     2. The host key is generated in 1Password, its age recipient goes into `.sops.yaml`, and the Wi-Fi passphrase is encrypted for it.
     3. A custom kexec installer (`~/kexec-wifi`, local only because it contains the passphrase) based on `nixos-images.nixosModules.kexec-installer` and `noninteractive`, with iwd, `hardware.enableRedistributableFirmware = lib.mkForce true`, amdgpu and nouveau blacklisted, and the rtw88 power-saving options. The old system runs `/root/kexec/run` and unloads `rtw88_8821ce` 3 seconds later, before the kexec.
     4. `nixos-anywhere --phases disko,install,reboot --extra-files $X --flake .#node-1 --target-host root@192.168.111.50`, where `$X` holds `/etc/ssh/ssh_host_ed25519_key` from 1Password (copied files are owned by root).
     5. comin is installed once with `nixos-rebuild switch --target-host`, after `main` matched the running system exactly.
   - *Bootstrapping Incus* (once, by hand on node-1, after the Incus feature is deployed): `incus storage create local zfs source=tank/incus`, then `incus cluster enable node-1`. The preseed in Nix holds only cluster-wide settings (`core.https_address`, `labbr0`, the `default` profile) and is re-applied on every switch.
   - *Status:* done (Dec 12, 2026). comin deploys `main` (login-message PR), node-1 is on the tailnet (`100.83.136.90`, key expiry off, hand-made auth key), and `incus cluster list` shows node-1 as `database-leader`, ONLINE. ntfy alerts work for failed units and comin, and the Wi-Fi watchdog passed a drill: with iwd stopped, it restarted iwd at minute 3 and reported the outage once back online.
4. **tofu/seed.** The UpCloud Managed Object Storage service, the versioned `tofu-state` bucket and its key, and the `terrakube` bucket. Local state, encrypted, committed. The UpCloud balance alert moved to phase 8 as a Flux CronJob.
   - *Done when:* both buckets exist, and each key can write and read a test object.
   - *Status:* done (Dec 16, 2026, PR #23). The service is in `europe-2`, Frankfurt, because `europe-4` refused new services. Each key wrote, read and deleted an object in its own bucket and got 403 on the other bucket, and `tofu-state` reports versioning `Enabled`. The decisions are ADR-0001 to ADR-0004. The `terrakube` bucket lost its purpose with ADR-0005 and is removed in phase 5.
5. **OpenTofu in CI.** ([ADR-0005](decisions/0005-run-opentofu-in-github-actions.md))
   - In `tofu/seed`, remove the `terrakube` bucket and its user.
   - A CI age key: its recipient in `.sops.yaml` for `secrets/ci.sops.yaml`, the private key as the GitHub secret `SOPS_AGE_KEY`.
   - `secrets/ci.sops.yaml` with the UpCloud token, the `tofu-state` key, the state passphrases and an ntfy token; later the Cloudflare token.
   - By hand in the Tailscale admin console: `tag:ci`, its ACL (the Incus, Talos and Kubernetes API ports only) and a workload identity federation credential that creates ephemeral nodes with that tag. `tofu/edge` takes the ACL over in phase 6.
   - `.github/workflows/tofu.yaml`: `fmt -check` and `validate` on every root, plan on PRs with a comment, apply on merge, the `cluster` GitHub Environment with a required reviewer, a `concurrency` group per root, and the nightly drift plan to ntfy.
   - *Done when:* spike 3 passes; a PR adding a minimal `tofu/edge` root (backend and providers only) gets a plan comment; and its merge runs apply and writes `edge`'s state to `tofu-state`.
   - *Status:* done (Dec 24, 2026). Spike 3 passed (PR #29). The `terrakube` bucket and its user are gone (#30). `.github/workflows/tofu.yaml` (#32) plans `tofu/edge` on PRs from this repository and comments the plan, applies on merge to `main`, runs a drift plan nightly, and sends failed applies and drift to ntfy. The first apply wrote `edge/terraform.tfstate` to `tofu-state`. The `cluster` Environment with a required reviewer, and a run per root, come with `tofu/cluster` in phase 7.
6. **tofu/edge.** The Cloudflare zone (then point the nameservers at Hostinger to Cloudflare by hand), and apex and wildcard A records pointing at the static home IP with `proxied = false`; the `pg-backups` and `immich-restic` buckets, each with its own key; Tailscale ACLs, tags and auth keys. Keys stay as outputs that the `cluster` root reads. `tofu/edge` imports the `tag:ci` ACL made by hand in phase 5 and tightens the policy ([#28](https://github.com/KristianDamPedersen/Infrastructure/issues/28)).
   - *Done when:* `dig photos.kristianpedersen.dk` returns the home IP, and the edge outputs list a key for each bucket.
   - *Status:* done (Dec 24, 2026). The Cloudflare zone with apex and wildcard records (#34), nameservers moved at Hostinger by hand; `dig photos.kristianpedersen.dk @1.1.1.1` returns the home IP. `pg-backups` and `immich-restic` with one user and key each (#35); `bucket_access_key_ids` lists both, and the secret keys are sensitive outputs. The tailnet policy imported (#36) and tightened (#37), node-1 tagged `tag:node` (#38, #39), and node-1 advertising `10.30.0.0/24`, approved automatically (#40, #41, #42). What's left of [#28](https://github.com/KristianDamPedersen/Infrastructure/issues/28): narrow the credentials' subjects (a read-only credential for PRs), and the phase 7 ports.
7. **tofu/cluster and tofu/platform** ([ADR-0006](decisions/0006-split-cluster-into-cluster-and-platform.md), [ADR-0007](decisions/0007-bootstrap-flux-with-the-flux-operator.md)). Talos stays on v1.14.x with provider `siderolabs/talos` v0.12.0 until a stable provider supports 1.15. Section 13 has the details behind each bullet.
   - **7.1 Prerequisites.** An Incus client certificate for CI, restricted to the `default` project, trusted on node-1 by an idempotent systemd oneshot (not the preseed); its key in `secrets/ci.sops.yaml`, and node-1's cluster certificate committed so the provider can pin it. Passphrases for `cluster` and `platform`, and the Flux age key. `edge` creates cert-manager's Cloudflare token. The `tag:ci` grant extended to 10.30.0.10–11 on 50000 and 6443, with tests. The `cluster` GitHub Environment created before the workflow uses it, with you as reviewer, "Prevent self-review" off and `main` only. Lab jobs for `cluster` and `platform` in the workflow, joining the tailnet, with `platform` running after `cluster`. Only the `cluster` apply job references the Environment: any job that does waits for approval, so plan jobs and the `platform` apply never reference it.
   - **7.2 VMs.** The Image Factory schematic has two extensions, `iscsi-tools` and `util-linux-tools`. CI downloads its ISO with `curl` and checks its sha256, because the Incus provider can't fetch URLs. `incus_storage_volume` imports it (`source_file` ending in `.iso`). Each VM is an `incus_instance` with no `image`, the ISO at `boot.priority` 10 and `root` at 20, `security.secureboot=false`, `limits.memory = "8704MiB"` on the worker, a fixed lease through the NIC's `ipv4.address`, and the worker's 320 GB Longhorn disk as a block volume. Guards: `prevent_destroy`, `security.protection.delete`, and a CI check that fails on delete actions.
   - **7.3 Talos.** `talos_machine_secrets`, a machine configuration per role with multi-document patches: `LinkConfig` with the static address and route, `ResolverConfig`, `HostnameConfig`, `KubeFlannelCNIConfig` deleted, `KubeProxyConfig` disabled, the Image Factory installer image in `UnattendedInstallConfig`, and on the worker only a `UserVolumeConfig` named `longhorn`. Apply into maintenance mode, bootstrap etcd, and output the Kubernetes endpoint and credentials as sensitive outputs.
   - **7.4 Cilium** (in `platform`). `helm_release` for Cilium 1.20.x with `lifecycle { ignore_changes = all }`, so a rebuild still gets a CNI and Flux owns upgrades. The values live in one file that the phase 8 HelmRelease reads too, and that HelmRelease sets `releaseName: cilium` and `storageNamespace: kube-system`.
   - **7.5 Flux** (in `platform`). The Flux Operator bootstrap module with the `sops-age` Secret, after Cilium. The `FluxInstance` in `flux/clusters/home/` syncs the public repo over HTTPS, with a `kustomize.patches` entry adding SOPS decryption. `edge`'s outputs moved to phases 8–11, each written when Flux has created its namespace (decision log).
   - *Done when:* both nodes are Ready, `talos-w-1` joined through the worker config, no app pod is scheduled on `talos-cp-1`, and `flux get kustomizations` shows `flux-system` reconciled.
   - *Status:* done (Dec 25, 2026). 7.0 research and ADR-0006/0007 (#44); the CI certificate trusted by `incus-trust-ci` (#49, regenerated with a named curve in #50); secrets, lab grants and cert-manager's token (#51); the `cluster` Environment, the composite action and the per-root plan comments (#52); the VMs with the ISO checksum and the delete guard (#53); Talos, bootstrap and kubeconfig (#54, fixed in #55); `tofu/platform` with Cilium (#56); the Flux Operator and `FluxInstance` (#57). `talosctl` and `kubectl` show both nodes Ready on v1.37.1, etcd running, no kube-proxy, `/var/mnt/longhorn` mounted on the worker, and `flux-system` applied from `main`. node-1 had 7.7 GiB free afterwards, before the guests fill their memory (spike 2: about 3.3 GiB once the worker is full).
8. **flux/infra.** Controllers first: Cilium, cert-manager, Envoy Gateway, Longhorn, snapshot-controller, VolSync, CrowdSec, and CloudNativePG with its Barman Cloud plugin. Then configs: the LB pool and L2 policy, the ClusterIssuer, the shared Gateway, StorageClass and VolumeSnapshotClass, the CrowdSec bouncer, and the platform policies: Flux multi-tenancy lockdown, the hostname admission policy, and default-deny network policies for every app namespace. The tenant machinery (ADR-0008): the `tenants` `ResourceSet` with `flux/tenants/tenants.yaml`, quotas and LimitRanges from size presets, the source allowlist, Flux's multi-tenancy settings in the `FluxInstance`, and the internal Gateway on `10.30.0.201` with `*.int` DNS and certificate (ADR-0012). Flux Alerts and a small CronJob that checks CloudNativePG and VolSync backup status post to ntfy. The UpCloud balance check runs in GitHub Actions, and node-1's ZFS pool alert (about 80 %; the Incus zvols are thin) is a systemd timer on node-1 with `ntfy-send`.
   - **Plan** (owner decisions D1 to D8, Dec 25, 2026; details in section 13 and `docs/research/phase-8.md`). One PR each, in order, each with its own check:
     1. `tofu/edge`: the `*.int.kristianpedersen.dk` record to 10.30.0.201, and `Zone Read` on cert-manager's token.
     2. The Flux skeleton (`infra-controllers`, `infra-configs`, `tenants`, `apps`, each with its own SOPS `decryption` and a service account) and the Cilium HelmRelease adopting the release (`releaseName: cilium`, `storageNamespace: kube-system`, the shared values file, `prune: disabled`, drift detection in `warn` first).
     3. The Flux Operator from Git with `multitenancy.enabled: true` and the web UI off, the `FluxInstance` with multi-tenancy and a control-plane toleration.
     4. The Cilium LB pool (with a namespace selector) and L2 policy, pinned to `talos-w-1`.
     5. cert-manager; then a `tofu/platform` PR writing its token Secret.
     6. Envoy Gateway (CRDs from its chart), the public and internal Gateways with an `EnvoyProxy` each setting `lbipam.cilium.io/ips` and pinning the proxies to `talos-w-1`, and the two wildcard certificates.
     7. Longhorn (every replica count 1) and the snapshot-controller; `infra/configs` owns the `longhorn` StorageClass and a `VolumeSnapshotClass` with `type: snap`.
     8. VolSync, CloudNativePG and the Barman Cloud plugin (in `cnpg-system`).
     9. **Memory checkpoint**, then CrowdSec (or the alternative) sized to what's left: chart 0.24.3 unless 2.0.0 is final, the community Envoy bouncer, fail open with an alert. Routes' `SecurityPolicy` objects set `mergeType: StrategicMerge`, so a route's own policy can't drop the CrowdSec check.
     10. Policies: hostnames, the source allowlist, tenant RBAC for `HTTPRoute`, default-deny network policies (with the CloudNativePG rules).
     11. The `tenants` `ResourceSet` (the tenant list as a partial `ResourceSet` holding `spec.inputs`) and the throwaway `hello` project.
     12. Flux Alerts to ntfy (`generic` provider) and the backup status CronJob; the UpCloud balance check in GitHub Actions.
     13. `nix/`: the ZFS pool alert on node-1.
   - *Done when:* the public Gateway holds 10.30.0.200 and the internal one 10.30.0.201, a test HTTPRoute serves a page with a valid certificate when requested from node-1, a test PVC binds and snapshots, `cscli decisions list` works, and a throwaway `hello` project from a public image comes up from one tenant-list entry with its namespace, quota and policies, reachable on the internal Gateway over the tailnet.
9. **Open the front door.** On the router: forward 80 and 443 to node-1's reserved Wi-Fi address. Turn on NAT loopback, or add a local DNS override for the domain. Ports open only once a bouncer (CrowdSec, or what phase 8's memory checkpoint chose instead) is in front of the public Gateway; if it has to wait for node 2, phase 9 waits too.
   - *Done when:* the test page loads over mobile data with a valid certificate, and an IP banned by hand with `cscli decisions add` gets a 403.
10. **Authentik.** flux/apps/authentik/: the Helm chart with server and worker, its own CloudNativePG cluster authentik-db, an HTTPRoute for auth.kristianpedersen.dk, and blueprints for both users and the Immich OIDC application. Its database backs up to `pg-backups/authentik/` with its own prefix-limited user, like a project's (ADR-0009), not the bucket-wide key from phase 6.
    - *Done when:* both users can log in at auth.kristianpedersen.dk over mobile data, and the Immich application exists without having been created by hand.
11. **Immich.** Everything in `flux/apps/immich/`, with OIDC pointed at Authentik. Before it starts, compare phase 8's memory checkpoint with Immich's needs: tune it down, raise the worker's memory, or bring node 2 forward. `tofu/platform` writes the whole VolSync restic Secret (password from `secrets/ci.sops.yaml` and the bucket key), and the namespace gets `volsync.backube/privileged-movers: "true"` if the library needs it.
    - *Done when:* both phones back up over mobile data, smart search finds a photo by description, the first VolSync backup succeeded, and the `immich` database has a completed base backup in the bucket. Then migrate from Google Photos and run the drills in section 11.
12. **Developer platform.** The organisation `kristianpedersen-lab` with a read-only GitHub App for private packages; `platform-kit` with the Helm library chart and reusable workflows; `template-dotnet-service`; project-owned secrets (ADR-0010); and the first real project, onboarded through one tenant-list entry. Backstage follows after node 2 (section 12).
   - *Done when:* a new project created from the template builds, signs and publishes its chart, comes up from one tenant-list entry with its database and backups to its own prefix, serves its hostname on the right Gateway, signs in with its `auth` mode, and decrypts one secret from its own repo.

## 11. Verification and restore drills

A backup counts only once it has been restored. Run every drill once after phase 11, then quarterly, and write the time each one took in `docs/runbooks/`. Those timings are also what you'd show an employer.

- [ ] **Database restore:** bootstrap a new CloudNativePG cluster from the bucket in a test namespace and point a throwaway Immich in a test namespace at it.
- [ ] **Library restore:** a VolSync ReplicationDestination restores `immich-restic` into a new PVC; compare checksums of 20 random originals.
- [ ] **Cluster rebuild:** destroy and re-apply `tofu/cluster`. Flux restores every app, CloudNativePG recovers both databases from the bucket, and VolSync restores the library. Time it end to end.
- [ ] **Host update:** a kernel bump merged to `main` reaches node-1 through comin, it reboots, and every VM and app comes back on its own.
- [ ] **Drift:** edit a Deployment by hand with `kubectl edit`; Flux reverts it within its interval.
- [ ] **Protection:** scan the public URL from a mobile connection; CrowdSec bans the IP and the gateway returns 403.
- [ ] **Spend ceiling:** the UpCloud low-balance alert fires when its threshold is temporarily raised above the current balance.
- [ ] **Wi-Fi loss:** switch the access point off for five minutes. node-1 reconnects on its own, and every service recovers without anyone touching the laptop. (A mild version passed in phase 3: `systemctl stop iwd`; the watchdog restarted it after 3 minutes and sent the alert.)
- [ ] **CI down:** apply a small change to `tofu/edge` from your workstation with `secretspec run`, through the break-glass path in section 6.
- [ ] **Alerts:** break one thing per sender (a Flux Kustomization, a database backup, a comin deploy, a nightly drift plan) and confirm each alert reaches your phone through ntfy.

## 12. When node 2 arrives, and later

Node 2 adds a worker and a second storage replica, not a second control plane. With two members, etcd is no more available than with one, so the cluster keeps one control plane until a third machine exists. Two would be worse than one: etcd needs a majority, so losing either laptop would stop the cluster, where today losing node 2 changes nothing.

**Node 2**

1. `nix/hosts/node-2`, installed with `nixos-anywhere --flake .#node-2` (with the Wi-Fi kexec installer from phase 3 if it has no cable). It joins the Incus cluster with a join token from `incus cluster add node-2`, kept in its SOPS file.
2. In `tofu/cluster`, add `talos-w-2` to the node list, pinned to node-2 with its own Longhorn disk. It reuses the worker path `talos-w-1` already proved.
3. Raise the Longhorn StorageClass to 2 replicas and set `numberOfReplicas: 2` on existing volumes. Once Longhorn reports them healthy, losing one laptop no longer loses photos.
4. Rebalance: run Immich ML on whichever node has more free memory, and set instances to 2 on both CloudNativePG clusters for a streaming replica with automatic failover.

**Two Wi-Fi hosts.** Each host keeps its own routed lab network (node-2 gets 10.30.1.0/24), and each has a static route to the other's subnet through the other's Wi-Fi address, declared in Nix. The access point must allow client-to-client traffic. Pin Envoy Gateway to node-1's Talos node so its LoadBalancer IP stays on the network the port forward reaches. Incus OVN networking can span both hosts if one shared lab network is ever needed. Longhorn writes to both replicas before confirming, so write speed drops to the Wi-Fi link between the laptops. That's acceptable for photos, but measure it.

**Node 3:** move to three control planes, one per host. Incus also gets a proper three-member database.

**Later experiments**, each a self-contained change:

- Backstage, once node 2 adds memory and the golden path is proven by hand: the catalog from every repo's `catalog-info.yaml`, a software template that creates the repos and opens the tenant-list pull request, and the Flux plugin. It needs its own CloudNativePG cluster.
- Preview environments per pull request with a Flux Operator `ResourceSet` and a GitHub pull request input provider, once there's memory for them.
- kro or Score as a higher-level app spec, if the library chart stops being enough.

- GPU machine learning with the GTX 1050 through PCI passthrough and the Talos NVIDIA extensions. Laptop GPUs are often hard to pass through, so try it on node 2 first.
- Monitoring: VictoriaMetrics or kube-prometheus-stack plus Grafana, once there's memory to spare.
- A binary cache (Attic on a NixOS host) so comin downloads builds instead of compiling them.

## 13. Open questions and facts to verify

Seven questions needed answers from you before phase 1; all are answered. The verify list is for Claude Code: check each item against the current docs before writing code that depends on it, and update this spec when something differs.

**Before phase 1 (from you)**

- [x] Router: Waoo Smart WiFi 4960XR. DHCP reservation confirmed (node-1 at 192.168.111.50); port forwarding and NAT loopback expected to work, checked in phase 9.
- [x] Domain `kristianpedersen.dk`, registered at Hostinger. DNS moves to Cloudflare (decision log).
- [x] The laptop: 8 threads, Wi-Fi 5 (RTL8821CE), about -61 dBm where it sits. 15 GiB of RAM usable, not 16.
- [x] The ISP allows inbound 80 and 443. The home IP is static.
- [x] The Google Photos export is about 50 GB.
- [x] UpCloud zone: Frankfurt, `europe-2` for Managed Object Storage (checked in phase 4).
- [x] Repository `KristianDamPedersen/Infrastructure` (public), tailnet `KristianDamPedersen@github`. The email addresses live in SOPS, not in this public spec.

**Verify against current docs**

Checked so far (phases 2 and 3):

- [x] NixOS release: `nixos-26.11`. The flake uses flake-parts and import-tree (vic/import-tree).
- [x] nixos-facter: built into NixOS as `hardware.facter.reportPath`; the report is generated with `nix run nixpkgs#nixos-facter -- -o facter.json` and committed. It also writes a networkd rule for `wlp4s0` that matches nothing, because iwd names the interface `wlan0` (below); the catch-all wireless rule handles DHCP instead.
- [x] SOPS with a post-quantum admin recipient (`age1pq1…`) and a classic host recipient in the same file works with the SOPS in nixpkgs. An empty `SOPS_AGE_KEY_CMD=` makes sops panic; unset it with `env -u` instead. `SOPS_AGE_SSH_PRIVATE_KEY_FILE` only matches `ssh-ed25519` stanzas, not keys converted with `ssh-to-age`; test a host key with `SOPS_AGE_KEY="$(ssh-to-age -private-key -i key)"`.
- [x] secretspec's SOPS provider: `[providers] sops = "sops://secrets/workstation.sops.yaml"` in `secretspec.toml`. devenv's own `secretspec:` block in `devenv.yaml` failed ("No provider backend configured"), so secrets are loaded per command with `secretspec run`.
- [x] sops-nix: `sops.age.sshKeyPaths` uses the host key. A `sops.templates.<name>.path` is a symlink to `/run/secrets/rendered/`. sops-nix runs during activation, so `systemctl status sops-install-secrets` showing inactive is normal.
- [x] iwd: it creates and names its own interface (`wlan0`, not `wlp4s0`), and it replaces the symlinked `.psk` file with its own copy (adding `PreSharedKey`), so later passphrase changes need the file deleted. Tried in phase 3: iwd's `DriverQuirks.DefaultInterface = "*"` keeps the kernel's `wlp4s0`, but applying it live restarts iwd, which removes its own `wlan0` and then finds no default interface ("No default interface for wiphy 0"), leaving node-1 offline until a power cycle. It only works from a fresh boot. Decision: keep `wlan0`, which is just as stable with one Wi-Fi card.
- [x] Wi-Fi kexec installer: nixos-images' netboot base forces `hardware.enableRedistributableFirmware = false` at priority 70, so it needs `lib.mkForce true` or the Realtek firmware is missing. iwd is not in the netboot image. `amdgpu` and `nouveau` must be blacklisted or the screen goes black and the kexec hangs. `rtw88_8821ce` must be unloaded before the kexec.
- [x] nixos-anywhere `--extra-files`: files are copied as root; folders must be mode 755.
- [x] comin (below).
- [x] GitHub rulesets: a required status check is chosen by job name and app (GitHub Actions, integration id 15368); it only shows up in the UI after it has run once.

**Spike 1: routed lab network (passed, Dec 12, 2026).** Built by hand on node-1 with `talosctl`, `kubectl` and `helm` from `nix shell`, then deleted.

- VM: `incus init talos-spike --empty --vm -c limits.cpu=2 -c limits.memory=3GiB -c security.secureboot=false`, then override the profile's devices: `eth0 ipv4.address=10.30.0.10` (fixed lease, worked from first boot, also in maintenance mode) and `root size=20GiB`. The Talos `metal-amd64.iso` is attached as a disk with `boot.priority=10` and the root disk with `boot.priority=20`: the empty disk falls through to the ISO, and after the install the VM boots from disk without ejecting anything.
- Talos is now v1.14.x with Kubernetes v1.37, and its machine config is multi-document. The old `cluster.network.cni.name: none` and `cluster.proxy.disabled` fields conflict with the new documents. No CNI: delete `KubeFlannelCNIConfig` (`$patch: delete`). No kube-proxy: keep `KubeProxyConfig` with `enabled: false` (removing the document re-enables the default). Scheduling apps on a control plane: drop the taint from `KubeNodeConfig`. kube-proxy is only deployed at bootstrap, so turning it off later also needs `kubectl -n kube-system delete ds kube-proxy`. `talosctl validate --config controlplane.yaml --mode metal` catches mistakes before applying.
- `UnattendedInstallConfig` makes Talos install as soon as the config is applied. `talosctl gen config` picks the installer image from the client's version (nixpkgs' `talosctl` was 1.14.6, the ISO 1.14.8), so phase 7 pins one Talos version for both. The node stays in stage `booting` until `talosctl bootstrap`, which is expected.
- Cilium 1.20.5 with the values from Talos's Cilium guide (`ipam.mode=kubernetes`, `kubeProxyReplacement=true`, KubePrism at `localhost:7445`, the listed capabilities, `cgroup.autoMount.enabled=false`, `cgroup.hostRoot=/sys/fs/cgroup`) plus `l2announcements.enabled=true` and `externalIPs.enabled=true`. Set `operator.replicas=1` while there's one node. `CiliumLoadBalancerIPPool` is `cilium.io/v2`; `CiliumL2AnnouncementPolicy` is still `cilium.io/v2alpha1`. The VM's interface is `enp5s0`.
- A `LoadBalancer` service with `lbipam.cilium.io/ips: 10.30.0.200` got that IP, node-1 learned it at the VM's MAC on `labbr0`, and the page answered from node-1.
- With the `inet lab` rules, `http://192.168.111.50` from another device on the LAN returned the page, and nginx logged the device's real IP. A pod in the lab could no longer reach the router but still reached the internet and DNS. The first draft of the rules forgot `established,related` and cut the lab off the internet.
- Unplanned extra: a dead man's switch left armed rebooted node-1 at 17:40, and everything (Wi-Fi, Tailscale, comin, the Incus cluster, the running VM) came back on its own.

**Phase 4: tofu/seed (Dec 16, 2026).**

- Managed Object Storage regions: `europe-1` Helsinki, `europe-2` Frankfurt, `europe-3` Stockholm, `europe-4` Copenhagen, plus `apac-1` and `us-1`. Creating a service in `europe-4` failed with "Service creation is temporarily disabled in europe-4 region".
- The UpCloud provider (v5.50) reads `UPCLOUD_TOKEN`. The service needs `configured_status = "started"` and a `network` block (`type = "public"`). Its `endpoint` attribute is a set of `domain_name`, `type` and `mode`; the public S3 endpoint is the entry with `type = "public"` and `mode = "api"`.
- Policies are AWS IAM JSON and the `document` argument must be URL-encoded: `urlencode(jsonencode({...}))`. Keys are case-sensitive (`Version`). Resources are `arn:aws:s3:::<bucket>` and `arn:aws:s3:::<bucket>/*`. Every service has five built-in policies (`ECSS3FullAccess` and others) that cover every bucket. `aws:SourceIp` takes a single address without `/32`.
- The provider can't turn on bucket versioning. The `hashicorp/aws` provider can, with `endpoints.s3` set to the UpCloud endpoint, `s3_use_path_style = true` and `skip_credentials_validation`, `skip_requesting_account_id`, `skip_metadata_api_check` and `skip_region_validation`.
- Because the `aws` provider logs in with a key created in the same root, the first apply runs in two rounds: `-target` on the access keys and the user policies, then a normal apply. `-target` pulls in only what the target references, so the user policies must be targeted too. A typo in a `-target` address matches nothing and applies "No changes" without an error.
- `tofu init` already asks for the state passphrase, because the encryption block is loaded with the configuration.

**Spike 2: memory budget (passed, Dec 16, 2026).** Run on node-1 with the same tools as spike 1, then deleted.

- `talos-cp-1` (2 vCPU, 2 GiB, 10.30.0.10) and `talos-w-1` (4 vCPU, 8.5 GiB, 10.30.0.11) at their planned sizes, Talos v1.14.6 from the GitHub release ISO to match nixpkgs' `talosctl`, no kube-proxy, no flannel, and Cilium 1.20.5 with spike 1's values. Both nodes were Ready about a minute after Cilium was installed.
- A pod on the worker held 7 GiB, so every page of both VMs was in use. QEMU keeps guest memory once touched (no ballooning), and the guests' page cache gets there on its own over time, so this is the steady state to plan for.
- node-1, in MiB: available 9,502 with both VMs idle, **3,372** with the worker filled. QEMU held 2,056 for the control plane and 8,678 for the worker. The ZFS ARC was at 77 of its 512 cap, and zram swap stayed unused. With the ARC full, about 2.9 GiB remains.
- Inside the guests: the control plane sees 1,816 of its 2,048 MiB; Talos, etcd, the control plane and Cilium use 1,035, leaving 552, enough for Flux's 0.3 GB. The worker sees 8,347 MiB; Talos, kubelet and Cilium use 692 at idle (budget 0.9), leaving about 7.6 GiB for the 7.0 GB of app limits.
- Talos 1.14 enforces Pod Security `baseline` and warns at `restricted`, so namespaces like `longhorn-system` need the `privileged` label (section 8).
- After deleting the VMs, node-1 returned to 1.2 GB used.

**Spike 3: CI on the tailnet (passed, Dec 23, 2026).** A throwaway workflow on a branch, then deleted.

- The runner joins with `tailscale/github-action@v4` through workload identity federation instead of an OAuth client: a trust credential (OpenID Connect, GitHub Actions issuer, scope `auth_keys`, tag `tag:ci`) exchanges GitHub's OIDC token. The job needs `permissions: id-token: write`. The client ID and audience aren't secret and live in the repository variables `TS_OAUTH_CLIENT_ID` and `TS_AUDIENCE`, so no Tailscale credential goes in `secrets/ci.sops.yaml`.
- GitHub sends `sub` with numeric IDs: `repo:KristianDamPedersen@83007788/Infrastructure@1492724618:ref:refs/heads/<branch>`. The plain `repo:KristianDamPedersen/Infrastructure:*` pattern is refused with 403; the credential's subject must use the ID form, which also survives renames.
- The policy replaces the catch-all grant with an explicit source list that leaves out `tag:ci`, and grants `tag:ci` only `tcp:8443` on node-1. Its `tests` block asserts 8443 accepted and 22 denied for `tag:ci`, and SSH and 8443 still accepted for the owner.
- From the runner, `/1.0` on `100.83.136.90:8443` answered `untrusted`, and TCP 22 timed out. The action logged out of Tailscale in its post step, as the job ended.
- `secrets/ci.sops.yaml` decrypted in CI with `SOPS_AGE_KEY` and `nix run nixpkgs#sops`.
- Still to do: tighten the credential's subject and the policy ([#28](https://github.com/KristianDamPedersen/Infrastructure/issues/28)).

**Phase 6: `tofu/edge` (Dec 24, 2026).** What differed from the plan:

- Cloudflare: the OpenTofu token needs `Zone · Zone · Edit` and `Zone · DNS · Edit` on all zones of the account (a zone that doesn't exist yet can't be picked). `DNS Settings` instead of `DNS` creates the zone, then fails on every record with `10000 Authentication error` (403). Editing a token keeps its value.
- Provider v5: `cloudflare_zone` takes `account = { id = … }`; `cloudflare_dns_record` needs `ttl` (1 is automatic). Full names (`kristianpedersen.dk`, `*.kristianpedersen.dk`) instead of `@` avoid a diff on every plan.
- `.dk` delegation: whois showed the Cloudflare nameservers right after the change at Hostinger, but the `.dk` zone still delegated to `lunar`/`solar.dns-parking.com` with a 24-hour TTL. Hostinger's parking nameservers then refuse the domain, so resolvers return `SERVFAIL` (which `dig +short` shows as no output) until the `.dk` zone publishes the new delegation. `dig +norec NS kristianpedersen.dk @b.nic.dk` shows what the registry publishes.
- UpCloud: the provider has no data source for a Managed Object Storage service, so `edge` holds the service UUID that `seed` created as a local value. `seed` stays the only root that manages the service.
- Tailscale provider (v0.30): `tailscale_acl` manages the whole policy as one document and must be imported (ID `acl`) before it can change an existing policy. It signs in with workload identity federation from `TAILSCALE_OAUTH_CLIENT_ID` and `TAILSCALE_AUDIENCE`, with `id-token: write` on the job.
- Trust credentials can't be edited once generated; changing scopes or tags means a new credential and new repository variables. A rerun of a failed job picks up the current repository variables.
- A credential acts as its tags. With `devices:core` and tag `tag:node`, setting `tag:node` on node-1 got 403 because only `autogroup:admin` owned `tag:node`. The fix is the pattern the old Kubernetes operator used: the credential carries `tag:tofu`, and `tag:tofu` owns `tag:node`. A tag must exist in the policy before a credential can carry it, so `tailscale_device_tags` depends on `tailscale_acl`.
- NixOS: `services.tailscale.extraSetFlags` runs in `tailscaled-set.service`, a plain one-shot with `WantedBy=tailscaled.service`. It runs only when tailscaled starts, so a live switch didn't apply `--advertise-routes`. `nix/features/tailscale.nix` adds `RemainAfterExit = true` and `wantedBy = [ "multi-user.target" ]`, so a switch starts it and reruns it when its flags change. `tailscale set` never unsets a flag that is removed from the list; clear it with an explicit empty value.
- `useRoutingFeatures = "server"` turns on forwarding and loose reverse-path filtering. The `10.30.0.0/24` route was approved by `autoApprovers` for `tag:node` without a click. A client only uses it with `--accept-routes` (macOS: *Use Tailscale subnets*).

**Phase 7 research (Dec 24, 2026).** Read from upstream docs and source; nothing here has run in a cluster yet. The full notes, with example HCL, sources and a confidence level per item, are in [`docs/research/phase-7.md`](research/phase-7.md).

- Versions: Talos v1.14.9 (v1.15.0 is out, but only provider v0.13.0-beta.1 supports it), provider `siderolabs/talos` v0.12.0, `lxc/incus` v1.2.1, Incus v7.8.0, Cilium v1.20.6, Longhorn v1.13.1, Flux v2.10.2, Flux Operator v0.65.0 with bootstrap module v0.11.0, helm provider v3.3.0, kubernetes provider v3.6.0.
- Incus provider: `content_type = "iso"` doesn't exist; an ISO is imported with `source_file` ending in `.iso`. `8.5GiB` is rejected, so the worker gets `8704MiB`. `image` forces replacement, so it must stay unset on the ISO-booted VMs. A rename stops the VM. Most config keys can't change on a running VM, and such an apply fails rather than replacing anything.
- Incus disks on ZFS are thin: every zvol is created with `zfs create -s`. The planned 365 GB reserves nothing of the 454 GB free, so the pool needs a usage alert (about 80 %) before Longhorn fills up.
- Incus trust: the preseed accepts `certificates`, but only creates them, and `incus-preseed.service` re-runs on every switch and boot, so a second run fails with 409. The CI certificate is added by a separate idempotent oneshot. The provider has no attributes for a client certificate: it reads `client.crt`, `client.key` and `servercerts/<remote>.crt` from `config_dir`. A one-member cluster serves the cluster certificate, so that is the one to pin. A trust token doesn't suit ephemeral runners.
- Talos 1.14 networking: addresses and routes go in `LinkConfig`, DNS in `ResolverConfig`, the hostname in `HostnameConfig`. There is no `StaticAddress` or `RouteConfig` document, and mixing these with the old `machine.network` fields is rejected.
- Talos provider: pin `talos_version = "v1.14"`. `config_patches` takes multi-document strings and `$patch: delete`. `ghcr.io/siderolabs/installer` is no longer published, so the installer image comes from the Image Factory.
- `siderolabs/qemu-guest-agent` waits for a virtio port that Incus never creates (Incus only offers its own agent channel and vsock), so it's dropped from the schematic.
- Providers in one root: OpenTofu 1.13 has no deferred actions, and `kubernetes_manifest` needs the API at plan time, which is why `cluster` and `platform` are separate roots (ADR-0006). `platform` reads `cluster`'s kubeconfig outputs through `terraform_remote_state`; CI runs `cluster` first so the client certificate is never stale.
- Flux Operator: upstream recommends the `controlplaneio-fluxcd/flux-operator-bootstrap/kubernetes` module over a pair of `helm_release` resources, because OpenTofu would otherwise fight Flux over the `FluxInstance`. Its bootstrap Job needs a CNI, so Cilium comes first. A public repo needs no pull secret.
- Flux decrypts post-quantum age keys (`age1pq1…`) since v2.9 (age v1.3.2, sops v3.13.3).
- GitHub Environments: required reviewers work on public repos on the Free plan, and a sole maintainer can approve with "Prevent self-review" off. Any job that references the Environment waits for approval, PRs included. A referenced Environment that doesn't exist is created without protection. With an Environment, the OIDC `sub` becomes `…:environment:cluster`; both Tailscale credentials match it with their `:*` subjects, and narrowing them (#28) has to keep that form.
- Cloudflare: `cloudflare_account_token` needs the creating token to hold `Account API Tokens Edit`, and the new token's value sits in `edge`'s encrypted state (no write-only attribute yet). `resources` is a JSON string, and permission group names in the lookup are URL-encoded.

**Phase 7: building it (Dec 25, 2026).** What differed from the research and the plan:

- macOS's `/usr/bin/openssl` is LibreSSL. With `-pkeyopt ec_paramgen_curve:secp384r1` it writes the curve's explicit parameters instead of its name, and Go (so `incus`) rejects the certificate with `x509: invalid ECDSA parameters`. Generate keys with `nix run nixpkgs#openssl`; `openssl x509 -text` must show `ASN1 OID: secp384r1`.
- `tailscale/github-action@v4` already runs `tailscale up --accept-routes`; passing it again in `args` fails with "flag provided multiple times". Runners reach `10.30.0.x` through node-1's route without extra flags.
- A client certificate restricted to the `default` project can read the global `labbr0` network and the `local` storage pool, which is all `tofu/cluster` needs.
- Incus VM disks show in Talos as `virtio` SCSI disks (`sda` root, `sdb` the Longhorn volume, `sr0` the ISO) with **no serial**, so selectors go by size or device path. Talos reports them as rotational.
- With a 1.14 contract, `UnattendedInstallConfig` needs `provisioning.diskSelector.match` (here `disk.dev_path == "/dev/sda"`); the provider's default install disk doesn't carry over. `KubeProxyConfig` and `KubeFlannelCNIConfig` are only allowed on control planes, so they live in `patches/controlplane.yaml`. `HostnameConfig` with `hostname` and `auto: off` is accepted.
- `talos_machine_configuration` is read during apply on the first run, because it depends on the not-yet-created secrets, so the plan can't show Talos config errors; Talos rejects a bad config before applying anything. Rendering the patches with `talosctl gen config` and running `talosctl validate --mode metal` catches them locally.
- `UserVolumeConfig` selects the Longhorn disk with `!system_disk && disk.size > 300u * GB`; `system_disk` exists in 1.14's CEL.
- The Image Factory publishes no checksums; `tofu/cluster/talos-iso.sha256` pins the ISO downloaded once, and CI checks every download against it. The schematic ID doesn't depend on comments in `schematic.yaml`.
- Reading another root's encrypted state works with `encrypted_metadata_alias = "key_provider.pbkdf2.passphrase"` on the reader's key provider, because every root names its own provider `passphrase` and the metadata is stored under that address.
- The Talos provider's Kubernetes client values are base64-encoded, so `platform` passes them through `base64decode()`.
- The Flux Operator bootstrap module (v0.11.0) creates three OpenTofu resources: a namespace, a transport Secret written through `data_wo`, and a Helm release whose Job installs the operator, creates `sops-age` and applies the `FluxInstance`. The age key never appears in the plan or the state.
- `talosctl` from nixpkgs was v1.14.2 against v1.14.9 nodes, which works; keep the client on the same minor version.

**Phase 8 research (Dec 25, 2026).** From upstream source and docs at release tags; nothing has run yet. The full notes, with YAML sketches, sources and confidence per item, are in [`docs/research/phase-8.md`](research/phase-8.md).

- Versions: Flux v2.10.2, Flux Operator v0.65.0, Envoy Gateway v1.10.1 (Gateway API v1.6.1, experimental channel), cert-manager v1.22.0, Longhorn 1.13.1, snapshot-controller v8.7.1 (Piraeus chart 5.4.1), VolSync 0.17.0, CloudNativePG 1.31.0 (chart 0.30.0), Barman Cloud plugin v0.16.0 (chart 0.9.0), CrowdSec chart 0.24.3 (2.0.0 at rc.1).
- The Flux Operator chart aggregates `resourcesets` create rights into the built-in `admin` role; without operator multitenancy a tenant could escalate to cluster-admin. Its web UI is on by default without login.
- Under Flux multi-tenancy every platform Kustomization and HelmRelease names a service account, SOPS decryption is set per Kustomization (it isn't inherited), and an `Alert` only sees its own namespace, so tenants get their own Provider and Alert.
- Flux has no native ntfy provider; `generic` with ntfy's templating headers works (*verify* in phase 8).
- Envoy Gateway turns a Gateway's `spec.addresses` into `externalIPs`; the LB IP comes from `lbipam.cilium.io/ips` through an `EnvoyProxy`. Two Gateways are two proxies. `externalTrafficPolicy: Local` keeps client IPs only while the proxies and the L2 policy are pinned to the same node.
- A route-level `SecurityPolicy` replaces the Gateway's unless it sets `mergeType: StrategicMerge`.
- There is no official CrowdSec Envoy bouncer; the community `kdwils/envoy-proxy-crowdsec-bouncer` (ext_authz over gRPC, 0.x) is the usable one. The `crowdsec` namespace needs Pod Security `privileged`, and its API needs Longhorn volumes.
- Longhorn 1.13 adds a 3-replica global manager and multi-replica CSI sidecars by default; on one node every count goes to 1. A `VolumeSnapshotClass` without `type: snap` makes backups.
- Tenants with only `admin` can't create `HTTPRoute`s; Gateway API ships no aggregated roles (*verify*).
- The tenant list is a partial `ResourceSet` with `spec.inputs`; nested component loops use `resourcesTemplate`, and optional fields need defaults because the template engine fails on missing keys.
- UpCloud API tokens have no scopes and expire within a year.

Still open:

- [ ] Immich: the supported PostgreSQL and VectorChord versions for the pinned release, and the steps when the database user isn't a superuser ([Immich: pre-existing Postgres](https://docs.immich.app/administration/postgres-standalone)).
- [ ] Immich chart: the values layout since the move to the newer common library, `valkey.enabled`, and `persistence.library.existingClaim` ([immich-charts](https://github.com/immich-app/immich-charts)).
- [x] Talos and Longhorn: the extension names are unchanged for v1.14.9. A `UserVolumeConfig` named `longhorn` mounts at `/var/mnt/longhorn`, which Longhorn's `defaultSettings.defaultDataPath` points at. No kubelet `extraMounts` (the Longhorn page is out of date; Talos 1.14 mounts `/var/mnt` into the kubelet itself). `longhorn-system` needs `pod-security.kubernetes.io/enforce=privileged`. Longhorn v1.13.1 (phase 7 research).
- [x] Incus OpenTofu provider (v1.2.1): the ISO, as in the spikes. `incus_image` can't use an Image Factory file, and the provider can't download URLs (phase 7 research). Static IPs come from Talos's own config, so the `nocloud` image isn't needed.
- [x] Cilium on Talos: helm-controller adopts an existing release with the same `releaseName` and `storageNamespace`, and takes ownership of its objects by default; values must match exactly. `externalIPs.enabled` is obsolete since Cilium 1.18 (phase 7 research).
- [ ] CrowdSec with Envoy Gateway: which bouncer to use and how it attaches (external authorization or another mechanism).
- [ ] CloudNativePG: a supported PostgreSQL image with VectorChord, managed roles with superuser, and the Barman Cloud plugin's ObjectStore settings for UpCloud's S3 endpoint.
- [ ] VolSync with Longhorn: the VolumeSnapshotClass settings and the restic mover's retention fields.
- [x] OpenTofu's s3 backend against UpCloud Object Storage: `endpoints = { s3 = "https://<id>.upcloudobjects.com" }` is an argument in the backend (the aws provider writes it as a block), with `use_path_style` and the four `skip_*` flags; `region` is required but ignored. `use_lockfile = true` works: UpCloud supports the conditional write (`If-None-Match: *`), and a plan takes and releases the lock in the bucket. `skip_s3_checksum` wasn't needed.
- [ ] UpCloud: Object Storage pricing at your expected size (billed hourly in 250 GiB blocks, at least one block; the price wasn't found in the docs), and what happens to services and buckets when prepaid credit runs out.
- [x] comin: `services.comin.remotes = [{ name; url; branches.main.name; }]`; the poll interval is `remotes.*.poller.period` (default 60 s). comin builds `nixosConfigurations.<networking.hostName>` (override with `services.comin.hostname`). `main` is deployed with `switch`; a `testing-<hostname>` branch is deployed with `test`, so a reboot returns to `main`. comin refuses `main` if it isn't a fast-forward. A public repo needs no deploy key.
- [x] comin hooks: a failed deployment doesn't fail the `comin` unit, so `OnFailure` can't catch it. `services.comin.postBuildCommand` and `postDeploymentCommand` run a script with `COMIN_PHASE`, `COMIN_STATUS` (`failed` on failure), `COMIN_GIT_SHA`, `COMIN_HOSTNAME` and `COMIN_ERROR_MSG`. When a commit builds to the system already running, comin skips the deployment.
- [x] Incus on NixOS: the module refuses iptables (`networking.nftables.enable = true` is required). `virtualisation.incus.preseed` is re-applied by `incus-preseed.service` on every switch and merges into existing entities. Clustering needs a specific `core.https_address`, not a wildcard; `net.ipv4.ip_nonlocal_bind = 1` lets Incus bind the tailnet IP before `tailscale0` is up. After `incus cluster enable`, a preseed that sets a storage pool's `source` fails with "Config key "source" is cluster member specific", so the pool stays out of the preseed. Networks (`ipv4.address`, `ipv4.nat`) and profiles re-apply fine on the cluster.
- [x] ntfy.sh: reserved (private) topics need a paid plan; without one, anyone who knows a topic name can read and write it. Publishing with `Authorization: Bearer tk_…` works, and an unauthenticated publish to the reserved topic gets 403.
- [x] Tailscale: tags can be set on an existing device, so phase 6 tagged node-1 rather than re-registering it. Checked in phase 6: `tailscale_device_tags` kept node-1's IP (`100.83.136.90`), so the Incus cluster address didn't change. The IP can also be set by hand in the admin console.
- [x] Incus networking: a `device` block named `eth0` on `incus_instance` overrides the profile's NIC with `ipv4.address` (phase 7 research; by hand in spike 1).
- [ ] Authentik: Helm chart values for an external Postgres, blueprint format for users and OIDC applications, and Immich's OAuth settings.
- [ ] Flux multi-tenancy: the controller flags for cross-namespace refs and default service accounts, and cosign `verify` on `OCIRepository` for keyless GitHub Actions signatures.
- [ ] Envoy Gateway `SecurityPolicy` with Authentik as the OIDC provider for apps without their own login.
- [ ] ntfy as a target for Flux's notification-controller (native provider or generic webhook).
- [x] Tailscale's GitHub Action: workload identity federation with `tag:ci` creates ephemeral nodes, and the action logs out when the job ends (spike 3).
- [x] GitHub Actions for OpenTofu: `gh pr comment --edit-last --create-if-none` keeps one plan comment per PR. `opentofu/setup-opentofu@v2` needs `tofu_wrapper: false` for `-detailed-exitcode`. Values loaded with `::add-mask::` show as `***` in later steps. Required reviewers on an Environment: see the phase 7 research above. Not yet checked: fork PRs, which the job skips by condition.
- [x] OpenTofu state encryption with `terraform_remote_state`: the reading root adds `remote_state_data_sources { default { method = … } }` (or `remote_state_data_source "<name>"`) to its encryption block. PBKDF2 metadata is stored under the key provider's name, so the reading and writing roots use the same name (`key_provider.pbkdf2.passphrase`) or both set `encrypted_metadata_alias` (untested).
