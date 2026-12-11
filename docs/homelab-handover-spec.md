# Homelab handover spec

Dec 11, 2026 · @Kristian

## Summary

The lab runs on one 16 GB laptop today and is designed so a second node, and later a third, can join without a redesign. Both laptops connect over Wi-Fi only, so each one routes traffic for its own VMs. The first service is Immich, replacing Google Photos for two people. Deploying it touches every layer: NixOS on the metal, VMs built by OpenTofu, Talos Kubernetes, Flux, CloudNativePG databases, Longhorn storage, public HTTPS from the home IP and encrypted off-site backups to UpCloud. Terrakube runs the OpenTofu workspaces and Authentik provides single sign-on from day one.

This document is a handover for implementation in Claude Code. Sections 2 to 8 record decisions and constraints. Section 9 specifies Immich, section 10 gives the build order with acceptance criteria, and section 13 lists facts to check against current docs before writing code. Anything marked *verify* was true when researched but depends on versions that move.

**Working through it in Claude Code.** One phase per session, in order. Run the phase's *Done when* check before moving on, run each risk spike at the point section 10 names, and write every *verify* outcome back into this spec, including anywhere reality differed from the plan.

**Goals**

- Everything declarative in one Git repo, reconciled by pulling: comin for NixOS machines, Flux for the cluster.
- Every layer has exactly one owner, so no two tools fight over the same resource.
- A hard ceiling on cloud spend: UpCloud prepaid credit with automatic top-up off.
- Portfolio quality: CI on every change, written decisions, and restore drills that are actually run.

**Not in phase 1:** high availability, GPU machine learning, a CDN, and monitoring. Section 12 covers when each comes in.

## Decision log

Each row is settled unless section 13 reopens it. Implementation should follow these choices and raise any conflict rather than quietly swapping a tool.

| Area | Decision | Why | Rejected |
| --- | --- | --- | --- |
| Host OS | NixOS flake on the metal, installed with nixos-anywhere and disko | Declarative, and the owner already works in Nix | Proxmox (not declarative); Proxmox on NixOS (experimental) |
| Hypervisor | Incus, set up as a one-member cluster now | Has a NixOS module and an OpenTofu provider; nodes join as they arrive | libvirt (no clustering); Proxmox |
| Host deploys | comin on every NixOS machine pulls `main`; `nixos-rebuild --target-host` only for break-glass | Pull-based like Flux; CI never gets SSH into the lab | colmena pushed from CI |
| Provisioning | OpenTofu with three separate states: `seed`, `edge`, `cluster` | Small blast radius; a cluster change can never touch the bootstrap state | One state; Terraform |
| Kubernetes | Talos Linux in Incus VMs: one control plane that runs no apps, and one worker | Immutable and API-driven, with an OpenTofu provider | k3s on NixOS |
| Cluster GitOps | Flux, bootstrapped once by OpenTofu, then managing itself | The owner's existing tool | Argo CD |
| Database | CloudNativePG in the cluster: one small Postgres `Cluster` per app (Immich, Authentik), with roles, databases and extensions declared in Git | No Nix needed at apply time; Immich can have superuser on its own cluster; a streaming replica arrives with node 2; Immich's chart recommends it | A NixOS VM (pg-1) installed by nixos-anywhere, which needs Nix inside Terrakube's executor; ext-postgres-operator |
| Block storage | Longhorn on a dedicated Talos user volume; 1 replica now, 2 once node 2 joins | Replicated storage that grows with nodes and fits in 16 GB | Rook-Ceph (too heavy); NFS from host ZFS |
| Backups | CloudNativePG's Barman Cloud plugin for Postgres and the VolSync restic mover for volumes, both to UpCloud Object Storage | One encrypted off-site copy, as the owner chose | A second local backup repository |
| Public ingress | Straight to the home IP; the router forwards 80 and 443 to node-1, which hands them to one LoadBalancer IP on its private lab network | Full home upload bandwidth for video, no relay quota | UpCloud relay VPS (0.5 TiB fair-transfer allowance on the smallest plan); Cloudflare proxy (its terms bar video on free plans) |
| Gateway | Envoy Gateway (Gateway API) with cert-manager | Gateway API is the standard; CrowdSec can plug into Envoy (*verify*) | ingress-nginx |
| Protection | CrowdSec agents, a bouncer at the gateway and the community blocklist; lab network isolated from the home LAN by nftables on the host | Free, with shared threat data | Cloudflare |
| CNI | Cilium with kube-proxy replacement, LB-IPAM and L2 announcements | LoadBalancer IPs on bare metal from one component | flannel plus MetalLB |
| Secrets | SOPS with age everywhere: sops-nix on hosts, Flux decryption in the cluster | One tool across every layer | Vault; External Secrets |
| OpenTofu state | UpCloud Managed Object Storage, created by a small local `seed` state; OpenTofu state encryption on | State lives outside everything it builds | S3 backend driven from a workstation |
| Admin network | Tailscale only, with ACLs managed in OpenTofu | The owner's existing network | SSH or APIs open to the LAN |
| Cloud spend | UpCloud prepaid credit, automatic top-up off, low-balance alert | A real ceiling on spend | Pay-as-you-go billing |
| DNS | A provider with an API; OpenTofu manages an apex and a wildcard record pointing at the home IP | No per-app DNS changes | external-dns (the provider choice is open, see section 13) |
| Machine learning | Immich ML on CPU in phase 1 | Passing a laptop's discrete GPU into a VM is fragile | GTX 1050 passthrough (later, section 12) |
| Host networking | Wi-Fi only. Each host routes for its VMs on a private Incus network (labbr0) with NAT out, and nftables DNATs 80 and 443 to the Gateway | A Wi-Fi client can't bridge other MAC addresses, and no wired connection is available | Bridging the VMs onto the LAN; a lab VLAN on the router (both need Ethernet) |
| OpenTofu runs | Terrakube on the node-1 host as Nix-managed containers, with its own local Postgres. edge and cluster are Terrakube workspaces; seed stays local. No workspace needs Nix, so the standard executor works. Login through Dex with GitHub | Plan and apply history, a private module registry, and a portfolio piece. Living on the host keeps it working when the cluster is down | Terrakube inside the cluster (it would manage its own host); Atlantis; plain workstation runs |
| Identity | Authentik in the cluster, deployed by Flux, its database in its own CloudNativePG cluster; apps sign in over OIDC, configured by Authentik blueprints in Git | Single sign-on for both users from the start; no Redis needed since Authentik 2025.10 | Authelia (lighter, but fewer protocols); local accounts per app |
| Terrakube triggers | GitHub webhooks through Tailscale Funnel, exposing only Terrakube's webhook path on node-1. Plans post on PRs; edge applies on merge; cluster applies by hand | Infrastructure changes are reviewed in the PR with their plan; no router port and no dependency on the cluster | Scheduled polling (no plans on PRs); a GitHub Action calling Terrakube's API; a route through the cluster Gateway |
| App delivery | Own projects are tenants: signed OCI charts from their own repos, pulled by semver range, inside a namespace, quota and network policy defined here. Third-party apps stay platform-managed under flux/apps/ | App configuration lives with the app; the platform keeps control of exposure, access and resources | App configuration copied into this repo; exact pins bumped by Renovate (more review, more noise) |
| Alerts | ntfy.sh with a private topic and access token. Senders: Flux Alerts, a backup-status CronJob, Terrakube templates, and systemd OnFailure units plus an UpCloud balance timer on node-1 | One channel to the phone; hosted outside the lab, so it still works when the cluster is down | Self-hosted ntfy (it would go down with what it reports on); email; Discord |
| Terrakube configuration | A tofu/terrakube root, applied from your workstation, manages the organization, GitHub connection, workspaces, webhooks, templates and variables. A nightly pg\_dump backs up Terrakube's own database | Keeps the declarative goal; rebuilding Terrakube is start the containers, then apply one root | Configuring Terrakube by hand in its UI |

## Hardware and phase-1 sizing

Phase 1 runs on one laptop with 16 GB RAM, a GTX 1050 and a 500 GB disk. It hosts Terrakube directly on the NixOS host and two Talos VMs: a control plane that runs no apps, and a worker for Authentik, Immich, their databases and everything else. Everything requested fits with about 2 GB of RAM to spare, and every component still gets an explicit memory limit rather than its default. A second laptop with similar specs arrives later. The existing Hostinger VPS is being decommissioned and plays no part.

**Laptop requirements before installing**

- Wi-Fi only, with a strong 5 GHz signal where the laptop sits. VMs sit on a routed network behind the host (section 7), and the Wi-Fi link caps upload and streaming speed.
- Virtualization (VT-x or AMD-V) enabled in the BIOS. IOMMU is only needed for the later GPU experiment.
- Closing the lid does nothing (`services.logind.lidSwitch = "ignore"`), and the machine never sleeps or suspends.
- Kept on mains power. The battery doubles as a small UPS.

**Resource budget (planned; measure after phase 9)**

| Machine | vCPU | RAM | Disk |
| --- | --- | --- | --- |
| node-1 host: NixOS, Incus, ZFS with ARC capped at 512 MB | shared | 1.5 GB | 30 GB |
| Terrakube on the host: API, executor, registry, UI, Dex, Redis, local Postgres | shared | 2 GB | 10 GB |
| talos-cp-1: control plane, no apps | 2 | 2 GB | 15 GB |
| talos-w-1: worker for every app and database | 4 | 8.5 GB | 30 GB system, 320 GB Longhorn |
| Headroom, backed by zram swap on the host |  | 2 GB | about 60 GB free in the ZFS pool |

The vCPU counts assume at least 6 CPU threads; section 13 asks for the real number. CPU can be overcommitted safely, memory can't, so the memory limits below are what matters. They add up to 1.9 of 2 GB on the control plane and 7.9 of 8.5 GB on the worker. Flux runs on the control plane (it tolerates the taint) to keep the worker within its limit:

| Workload | Node | Memory limit | If memory runs short |
| --- | --- | --- | --- |
| Talos, etcd and the Kubernetes control plane | cp-1 | 1.3 GB | Fixed; 2 GB is the smallest sensible control-plane VM |
| Flux controllers | cp-1 | 0.3 GB | Fixed |
| Cilium agent | both | 0.3 GB each | Fixed |
| Talos and kubelet | w-1 | 0.6 GB | Fixed |
| Authentik server and worker | w-1 | 1.5 GB | Raise first if it restarts; the documented minimum is 2 GB |
| Immich machine learning | w-1 | 1.5 GB | Models unload when idle (`MACHINE_LEARNING_MODEL_TTL`), so this is a peak; lower concurrency |
| Immich server | w-1 | 1 GB | Fixed |
| CloudNativePG `immich-db` | w-1 | 0.75 GB | `shared_buffers` 256 MB; lower it before anything else |
| Longhorn | w-1 | 0.7 GB | Fixed |
| CloudNativePG `authentik-db` | w-1 | 0.5 GB | `shared_buffers` 128 MB |
| Envoy Gateway, CrowdSec | w-1 | 0.3 GB each | Fixed |
| cert-manager, VolSync, CloudNativePG operator, Valkey | w-1 | 0.1 GB each | Fixed |

On the host, Terrakube's Java services get capped heaps (`-Xmx`), and the executor only needs real memory while a run is going. Turn on zram so a brief spike is compressed instead of killing a VM, and measure actual use after phase 11 before changing any number. Node 2 is the real relief: Authentik and Immich ML move there, and the squeeze ends.

The disk is the tightest limit. About 230 GB is left for the photo library once system disks, Longhorn overhead and snapshots are counted. Check the Google Photos export size before migrating (section 13).

## Architecture

Nix builds the laptop; OpenTofu creates the VMs and every cloud resource; Flux runs everything inside Talos, including the databases. The router's port forward to node-1 is the only piece configured by hand.

&#91;embedded content: phase-1 architecture · one laptop, four owners\]

Outline colour shows each part's owner, and arrows show runtime traffic. The Gateway routes to both Immich and Authentik, each of which uses its own CloudNativePG cluster. The backup arrow carries CloudNativePG's WAL and base backups and VolSync's restic snapshots to UpCloud.

## Repository layout and conventions

One repository named `homelab` holds every layer. Its top-level folders match the four owners in section 4, and CI checks all of them on every pull request.

```
homelab/
├── flake.nix, flake.lock    # nixosConfigurations: node-1; devShell with tofu, talosctl,
│                            # kubectl, flux, sops, age, ssh-to-age, incus client, cilium-cli
├── .sops.yaml               # age recipients per path
├── .github/workflows/ci.yaml
├── nix/
│   ├── modules/             # common, comin, tailscale, incus-host, zfs, wifi, nftables, terrakube
│   ├── hosts/node-1/        # default.nix, disko.nix, hardware.nix
│   └── secrets/             # node-1.yaml (SOPS)
├── tofu/
│   ├── seed/                # object storage + state buckets; local encrypted state
│   ├── terrakube/           # Terrakube org, workspaces, webhooks, templates
│   ├── edge/                # DNS records, backup buckets and keys, Tailscale ACLs
│   ├── cluster/             # Talos image, Incus VMs, Talos config, Cilium + Flux bootstrap
│   └── modules/             # incus-vm, talos-node
├── flux/
│   ├── clusters/home/       # flux-system + ordered Kustomizations
│   ├── infra/controllers/   # cilium, cert-manager, envoy-gateway, longhorn, crowdsec,
│   │                        # cloudnative-pg + barman-cloud plugin, snapshot-controller, volsync
│   ├── infra/configs/       # issuer, gateway, LB pool, storage + snapshot classes,
│   │                        # admission policies, default network policies
│   ├── apps/{authentik,immich}/   # platform-managed: third-party charts configured here
│   └── tenants/<app>/            # own projects: signed OCI chart from another repo
└── docs/                    # this spec, platform-contract.md, runbooks, decisions
```

**Conventions**

- Pin every version: `flake.lock`, OpenTofu provider lock files, HelmRelease chart versions and image tags. Renovate opens update PRs for Flux and OpenTofu; the update-flake-lock action opens weekly PRs for Nix.
- Flux Kustomizations apply in order with `dependsOn`: `infra-controllers`, then `infra-configs`, then `apps`.
- No plain-text secrets anywhere in the repo. Files named `*.sops.yaml` are encrypted, and CI fails if one isn't.
- Each OpenTofu root has its own backend key and never reads another root's state. Values pass between roots through explicit outputs written to SOPS files, or as variables.
- comin applies `main`. A `testing-<host>` branch lets you try a host change before merging.
- CI runs `nix flake check`, builds every `nixosConfiguration`, runs `tofu fmt -check` and `tofu validate` on each root, and renders `flux/` with flux-local or kubeconform. CI never deploys anything.

**Apps from other repositories (tenants)**

Your own projects live in their own repositories and publish a versioned, signed package. This repo only decides where each one runs, what it can reach and which hostname it gets; the app's configuration stays in its own repo. Third-party apps configured here (Immich, Authentik) stay under `flux/apps/` as platform-managed apps, with the same namespace, quota and network-policy setup as tenants.

Each tenant gets a folder `flux/tenants/<app>/` with:

- **Namespace** with Pod Security `restricted`, plus the label `gateway-access: public` if it may be exposed and a `homelab/hostnames` annotation listing the hostnames it may claim.
- **ResourceQuota and LimitRange**, which is where the memory budget in section 3 is enforced per app.
- **ServiceAccount and a namespace-only RoleBinding.** Flux deploys the package as that account (`serviceAccountName`). Flux's multi-tenancy flags (`--no-cross-namespace-refs`, a default service account) mean a tenant chart can't create cluster-wide resources, install CRDs or touch other namespaces.
- **Default-deny CiliumNetworkPolicy.** Inbound is allowed only from the Gateway's namespace and from its own namespace. Outbound is allowed to DNS and its own namespace (including its CloudNativePG pods). Internet access is opt-in and filtered by domain name.
- **Platform-provided Secrets** with fixed names: `<app>-oidc` from an Authentik blueprint, and `<app>-backup-s3` for database backups.
- **Source and release:** an `OCIRepository` pointing at the chart in GHCR with a semver range (for example `>=1.0.0 <2.0.0`), so new minor and patch releases deploy on their own, and a major version needs a one-line change here. `verify` with cosign rejects anything not signed by that repo's own GitHub Actions workflow. The `HelmRelease` values hold only what the platform knows: hostname and resource sizes.

**Routes.** The shared Gateway, its wildcard certificate and its listeners belong to the platform. Listeners use `allowedRoutes.namespaces.from: Selector` on `gateway-access: public`, so only labelled namespaces can attach routes. Each app's chart ships its own `HTTPRoute`. A `ValidatingAdmissionPolicy` (built-in CEL) only accepts hostnames listed in the namespace's `homelab/hostnames` annotation, so no app can claim `auth.example.com`. Apps may attach traffic policies, but admission policy caps timeouts and keeps rate limits on.

**Sign-in.** An app that supports OIDC gets a client from an Authentik blueprint in this repo. An app without login gets an Envoy Gateway `SecurityPolicy` that puts Authentik in front of it. Either way, who may sign in is decided here, not in the app repo.

**The contract.** `docs/platform-contract.md` is what app repos code against: the Gateway name and namespace, hostname rules, Secret names, the CloudNativePG `ObjectStore` name, quota defaults, the labels the platform reads, and how to request internet access. A starter app template that follows it is a good first tenant.

## Secrets and OpenTofu state

Every secret is encrypted with SOPS and age. Each one is created by exactly one tool and decrypted only where it's used. Age recipients:

- an admin key (yours, with an offline copy)
- the SSH host key of each NixOS machine, converted with `ssh-to-age`
- one Flux cluster key

`.sops.yaml` decides which recipients each path is encrypted for: `nix/secrets/node-1.yaml` goes to admin plus node-1, `flux/**` goes to admin plus Flux, and so on.

| Secret | Created by | Stored as | Used by |
| --- | --- | --- | --- |
| UpCloud API credentials | You, by hand | Password manager, shell environment | OpenTofu |
| Object storage keys (state, pg-backups, immich-restic) | `tofu/seed`, `tofu/edge` | State keys in SOPS for your workstation; app keys as Kubernetes Secrets written by the cluster workspace | OpenTofu backends, CloudNativePG, VolSync |
| Tailscale OAuth client for tagged devices | `tofu/edge` | SOPS in `nix/secrets/` | node-1 |
| Flux age key | You, once | SOPS for the admin key; `tofu/cluster` creates the `sops-age` Secret | kustomize-controller |
| Git deploy keys (read-only) | You, or the GitHub provider | SOPS in `nix/secrets/`; Flux bootstrap | comin, Flux |
| DNS API token | You | Environment for OpenTofu; a Kubernetes Secret from the cluster workspace if cert-manager uses DNS-01 | `tofu/edge`, cert-manager |
| Immich database credentials | CloudNativePG | Kubernetes Secret in the `immich` namespace | Immich |
| restic repository password | You | SOPS in `flux/apps/immich/` | VolSync |
| Terrakube secrets (Dex GitHub OAuth app, internal tokens, its Postgres password) | You, once | SOPS in nix/secrets/node-1.yaml | Terrakube containers on node-1 |
| Authentik secret key and bootstrap admin password | You, once | SOPS in flux/apps/authentik/ | Authentik |
| Immich OIDC client secret | You, once | SOPS, read by both the Authentik blueprint and the Immich release | Authentik, Immich |
| GitHub webhook secret | Terrakube, when the webhook is enabled | Terrakube and GitHub's webhook settings | Terrakube's webhook endpoint behind Funnel |
| ntfy topic name and access token | You, once | SOPS in nix/secrets/ and flux/; a Terrakube variable | Every alert sender |

**OpenTofu state**

- `tofu/seed` uses a local state file, encrypted with OpenTofu state encryption (passphrase key provider) and committed to Git. It creates the UpCloud Managed Object Storage instance, a versioned `tofu-state` bucket and the `terrakube` bucket, with their keys. Nothing else ever manages these.
- `edge` and `cluster` are Terrakube workspaces, connected with a `cloud` block. Terrakube runs plan and apply in its standard executor and keeps their state in the `terrakube` bucket. State encryption stays on; its passphrase is a sensitive workspace variable in Terrakube.
- Break-glass when Terrakube is down: pull the state, switch that root to the `s3` backend in `tofu-state`, and apply from your workstation. The restore drills in section 11 include this once.
- Keep the state passphrase in your password manager as well. Losing it makes every state unreadable.
- `tofu/terrakube` runs from your workstation with the `s3` backend in `tofu-state`. It manages Terrakube itself: the organization, the GitHub connection, workspaces with their webhooks and path filters, templates and variables. Rebuilding Terrakube from scratch means starting its containers and applying this root.

**How infrastructure changes flow**

Every change under `tofu/` goes through a PR with its plan posted on it, and only a merge to `main` can apply it. GitHub reaches Terrakube through Tailscale Funnel, which makes only Terrakube's webhook path public. The router stays closed and nothing routes through the cluster.

1. A PR changes files under `tofu/edge/` or `tofu/cluster/`.
2. GitHub sends a signed webhook to the Funnel address on node-1, which forwards it to Terrakube. Requests without the webhook secret are rejected.
3. Each workspace's webhook rules filter on changed paths (`tofu/edge/**`, `tofu/cluster/**`), so only the affected workspace runs. Its plan-only template posts the plan as a PR comment and updates it on later pushes.
4. After merge, `edge` applies automatically. `cluster` plans, then waits for someone to apply it in the Terrakube UI, because a bad plan there can replace a Talos node.
5. A nightly plan-only run per workspace reports drift when the plan isn't empty (*verify* Terrakube's scheduling).

Workspace settings: `restrictApplyToConfiguredBranch` on, so PR events can only run plan-only templates; "Allow Apply via PR Comment" off. When a change needs `edge` before `cluster` (a new bucket the cluster uses), split it into two PRs and merge them in that order.

**Outputs that other layers need.** Nothing in Terrakube commits to Git. The `cluster` workspace reads `edge`'s outputs and writes them as Kubernetes Secrets with the Kubernetes provider: bucket keys for CloudNativePG and VolSync, and the DNS token for cert-manager. Flux manifests reference those Secrets by name. node-1 joins Tailscale with a tag-scoped OAuth client kept in its SOPS file, so there are no expiring auth keys to rotate. Anything else a host needs from OpenTofu goes through a small `just sync-secrets` command that writes the SOPS file and opens a PR.

## Network and public ingress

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
| Envoy Gateway | 10.30.0.200 | Where node-1 sends forwarded 80 and 443 |

The Incus bridge exists only inside the host, so Cilium's L2 announcements work normally there, and the Wi-Fi link never sees a VM's MAC address. Incus's DHCP gives each VM its fixed address from first boot, which also covers Talos maintenance mode.

**nftables on node-1 (declared in `nix/hosts/node-1`)**

- Port forward: TCP 80 and 443 arriving on the Wi-Fi interface are DNATed to 10.30.0.200. Don't SNAT this traffic. The VMs route through the host, so replies come back the same way and CrowdSec sees real client IPs.
- Outbound: lab traffic to the internet is masqueraded by Incus (`ipv4.nat`). Make sure that masquerade doesn't also catch the forwarded traffic.
- Isolation: drop new connections from `labbr0` to 192.168.111.0/24. From the home LAN, only the forwarded 80 and 443 reach the lab.
- Incus writes its own nftables rules for `labbr0`. Keep the NixOS rules in a separate table so the two don't collide (*verify*).

**Wi-Fi on the hosts**

- iwd (or wpa\_supplicant), with the passphrase from sops-nix. Prefer 5 GHz, with the laptop where the signal is strong.
- Wi-Fi power saving off, and the machine never sleeps.
- A watchdog timer: if the router stops answering pings for a few minutes, restart the Wi-Fi service, and reboot if that doesn't help.
- The Wi-Fi link between laptop and router caps every upload and video stream. Measure it once with iperf3 so you know the ceiling.

**Request path for `photos.example.com`**

1. DNS: the wildcard record resolves to the home IP.
2. The router forwards 443 to node-1 at 192.168.111.50.
3. nftables on node-1 DNATs it to 10.30.0.200 on `labbr0`, where Cilium answers from talos-w-1.
4. Envoy Gateway terminates TLS with a cert-manager Let's Encrypt certificate. Use a DNS-01 wildcard if the DNS provider is supported; otherwise HTTP-01 per host over port 80.
5. The CrowdSec bouncer checks the client IP against local decisions and the community blocklist.
6. The HTTPRoute sends the request to the `immich-server` Service.

At home, `photos.example.com` resolves to the public IP. That only works if the router supports NAT loopback. If it doesn't, add a local DNS override pointing the domain at 192.168.111.50 so phones on home Wi-Fi still reach Immich.

**Gateway and CrowdSec settings**

- Immich uploads large videos, so give the Immich route a long request timeout (15 minutes or more) and no body size limit. Use Envoy Gateway's ClientTrafficPolicy and BackendTrafficPolicy.
- CrowdSec agents read Envoy's access logs. Exclude the Tailscale range and the home LAN, and watch for false positives from bursts of thumbnail requests in the Immich app. How the bouncer plugs into Envoy Gateway is the main item to *verify* here.
- Expose nothing on the public listener except routes meant to be public. Longhorn's UI, Flux and Talos stay on Tailscale.

**Tailscale.** node-1 is a subnet router advertising 10.30.0.0/24, and both NixOS machines join the tailnet. ACLs managed in `tofu/edge` give `tag:admin` devices access to ports 22, 6443 and 50000 on the lab network, and nothing else.

## Storage and backups

Photos live on a Longhorn volume, and each app's database lives in its own CloudNativePG cluster, also on Longhorn. Everything is backed up nightly to UpCloud Object Storage, which is the one off-site copy. Until node 2 joins, Longhorn runs with a single replica, so that off-site copy is the only protection against losing the laptop's disk.

**Disk layout on node-1 (disko)**

- 1 GB EFI partition, plus one ZFS pool `tank` over the rest of the disk.
- Datasets for the NixOS root, `/nix` and logs. One dataset is handed to Incus as its storage pool, so VM disks are ZFS volumes.
- ZFS ARC capped at 1 GB (`zfs_arc_max`) to protect VM memory.

**Longhorn**

- `talos-w-1` gets a second 320 GB disk. A Talos `UserVolumeConfig` mounts it at `/var/mnt/longhorn`, and Longhorn's default data path points there. Longhorn runs on workers only.
- The Talos image comes from the Image Factory with the `siderolabs/iscsi-tools` and `siderolabs/util-linux-tools` extensions, plus `siderolabs/qemu-guest-agent`.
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

## First use case: Immich end to end

Immich replaces Google Photos for two people at `https://photos.example.com`. The phone apps back up over that public URL. Metadata lives in Immich's own CloudNativePG cluster and originals on a Longhorn volume; both go to UpCloud every night. It's the first app because it touches every layer: Postgres with a vector extension, a large persistent volume, background workers, single sign-on, public HTTPS for mobile clients, and backups worth testing.

**Components**

| Part | Where it runs | Owner | Notes |
| --- | --- | --- | --- |
| immich-server | Deployment from the official `immich` chart | Flux | Pin `image.tag`; the chart doesn't follow Immich releases |
| immich-machine-learning | Deployment, CPU only | Flux | Memory limit 1.5 Gi; model cache on `immich-ml-cache` |
| Valkey | The chart's bundled Valkey (`valkey.enabled: true`) | Flux | No persistence needed |
| Database | CloudNativePG `Cluster` named `immich-db`, one instance, 20 Gi | Flux | Image with VectorChord; see below |
| Library | PVC `immich-library`, Longhorn | Flux | Passed to the chart as `immich.persistence.library.existingClaim` |
| Public route | HTTPRoute `photos.example.com` on the shared Gateway | Flux | Long timeouts, no body limit |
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
├── httproute.yaml           # photos.example.com + traffic policies
├── volsync.yaml             # ReplicationSource, restic
└── secrets.sops.yaml        # restic password, OIDC client secret
```

**Users and migration**

- Both people sign in through Authentik over OIDC, and Immich creates their accounts on first login. An Authentik blueprint in `flux/apps/authentik/` defines the Immich provider and application, so nothing is clicked together by hand. Set storage quotas in Immich's admin settings. Turn off password login in Immich's config file so Authentik is the only way in; immich-admin can turn it back on in an emergency. The mobile apps use the same OIDC login, with the app's callback added as an extra redirect URI (verify).
- Google Photos: export with Takeout and upload with the community `immich-go` CLI, which understands Takeout's metadata files (*verify* the current flags). Run the upload from the LAN or over Tailscale, not the public URL. Check the total size against the 230 GB budget first.
- Phones: server URL `https://photos.example.com`, background backup on. Test once over mobile data so the public path is actually exercised.

## Implementation plan

Build the lab in eleven phases, bottom layer first. Each phase ends with a check that proves it works before the next one starts. Phase 4 needs only the internet, so it can run alongside phase 3.

**Risk spikes, run as early as possible.** Six assumptions could change the design if they fail. Each one gets a throwaway test at the earliest point it can run, before anything is built on top of it. Record each result in section 13.

| Spike | Proves | Run it | If it fails |
| --- | --- | --- | --- |
| 1. Routed lab network | A throwaway Talos VM on `labbr0` gets its fixed lease, Cilium announces a LoadBalancer IP there, and node-1's DNAT reaches a test page from another device on the home LAN | Right after phase 3, before any OpenTofu code | Route the LB pool from node-1 to the worker's IP instead of L2 announcements, or DNAT to a NodePort |
| 2. Memory budget | Both Talos VMs and Terrakube fit within the limits in section 3 | After spike 1, then again at the end of phase 9 | Lower Immich ML and Authentik limits first, turn on zram earlier, and stop Terrakube's executor between runs |
| 3. Terrakube on NixOS | Every container runs through `oci-containers`, Dex login works over Tailscale, and a run plans against state in UpCloud | Start of phase 5 | Apply `edge` and `cluster` from your workstation with the `s3` backend until it's fixed; nothing else depends on Terrakube |
| 4. Funnel webhook | Only the webhook path is public, GitHub's signed delivery reaches Terrakube, and a plan comment appears on a test PR | Phase 5 | Scheduled plan runs instead of webhooks, giving up plans on PRs |
| 5. CloudNativePG with VectorChord | A cluster boots from an image with VectorChord, the `immich` role is superuser, and Immich's version check passes against it | Phase 9, before Authentik and Immich | Build a small image in CI: CloudNativePG's Postgres image plus VectorChord, pinned with the Immich version |
| 6. Immich mobile sign-in | Both phone apps sign in through Authentik over mobile data | Start of phase 11, before migrating any photos | Leave password login on until it works; web sign-in is unaffected |

1. **Prerequisites.** Accounts: UpCloud (prepaid, automatic top-up off), GitHub, Tailscale and a DNS provider. Also a domain, a DHCP reservation for the laptop's Wi-Fi address, virtualization enabled in the BIOS, your admin age key created and backed up, and an ntfy topic with an access token, subscribed in the ntfy app on your phone.
   - *Done when:* everything in section 13 marked "before phase 1" is answered.
2. **Repository and CI.** The flake with its devShell, `.sops.yaml`, the folder skeleton from section 5, and the CI workflow.
   - *Done when:* CI passes on a PR that changes only docs, and fails on a PR containing an unencrypted secret.
3. **node-1.** `nix/hosts/node-1` with disko, ZFS, Wi-Fi with its passphrase from SOPS, nftables port forwarding and isolation, Incus preseeded as a one-member cluster with the labbr0 network, Tailscale as a subnet router, comin with its deploy key, OnFailure alerts to ntfy for comin and the Wi-Fi watchdog, and a timer that alerts when UpCloud credit runs low. Install from a NixOS installer USB using `nixos-anywhere --flake .#node-1`.
   - *Done when:* node-1 is on the tailnet, `incus cluster list` shows it, and a commit changing the message of the day reaches it through comin without a push.
4. **tofu/seed.** The UpCloud Managed Object Storage instance, the versioned `tofu-state` bucket and its key, and the terrakube bucket where Terrakube keeps state. Local state, encrypted, committed.
   - *Done when:* both buckets exist, and each key can write and read a test object.
5. **Terrakube.** nix/modules/terrakube.nix on node-1: the API, UI, registry, Dex with a GitHub login, Redis and the executor as Podman containers, plus a local Postgres. Java heaps are capped, and the executor is the standard image. State storage points at the terrakube bucket. Then apply tofu/terrakube from your workstation: the GitHub connection and workspaces for edge and cluster, each tied to its folder, with the VCS webhook enabled and a path filter on that folder. A nightly pg\_dump of Terrakube's database goes to pg-backups/terrakube/. Expose only Terrakube's webhook path through Tailscale Funnel.
   - *Done when:* you log in over Tailscale, and a test PR gets a plan comment through the Funnel.
6. **tofu/edge.** Apex and wildcard A records pointing at the home IP; the `pg-backups` and `immich-restic` buckets, each with its own key; Tailscale ACLs, tags and auth keys. Keys stay as outputs that the cluster workspace reads. From this phase on, edge and cluster run as Terrakube workspaces.
   - *Done when:* `dig photos.example.com` returns the home IP, and the edge outputs list a key for each bucket.
7. **tofu/cluster.**
   - Build the Talos Image Factory schematic with the three extensions, and get the image into Incus.
   - Create the VMs from one node list with roles: `talos-cp-1` (2 vCPU, 2 GB, 10.30.0.10) and `talos-w-1` (4 vCPU, 7 GB, 10.30.0.11, plus its Longhorn disk), each with a fixed lease on `labbr0`.
   - Generate a machine config per role. Both get static IPs, CNI `none` and kube-proxy disabled. The control plane keeps its default taint, and only the worker gets the Longhorn `UserVolumeConfig`.
   - Bootstrap etcd and write the kubeconfig.
   - Install Cilium once with the Helm provider, using the same release name and values as its Flux HelmRelease so Flux takes it over (*verify*).
   - Create the `sops-age` Secret, then run `flux_bootstrap_git`.
   - Read edge's outputs and write them as Kubernetes Secrets (bucket keys, DNS token) in the namespaces whose Flux apps reference them.
   - *Done when:* both nodes are Ready, `talos-w-1` joined through the worker config, no app pod is scheduled on `talos-cp-1`, and `flux get kustomizations` shows `flux-system` reconciled.
8. **flux/infra.** Controllers first: Cilium, cert-manager, Envoy Gateway, Longhorn, snapshot-controller, VolSync, CrowdSec, and CloudNativePG with its Barman Cloud plugin. Then configs: the LB pool and L2 policy, the ClusterIssuer, the shared Gateway, StorageClass and VolumeSnapshotClass, the CrowdSec bouncer, and the platform policies: Flux multi-tenancy lockdown, the hostname admission policy, and default-deny network policies for every app namespace. Flux Alerts, and a small CronJob that checks CloudNativePG and VolSync backup status, post failures to ntfy.
   - *Done when:* the Gateway holds 10.30.0.200, a test HTTPRoute serves a page with a valid certificate when requested from node-1, a test PVC binds and snapshots, and `cscli decisions list` works.
9. **Open the front door.** On the router: forward 80 and 443 to node-1's reserved Wi-Fi address. Turn on NAT loopback, or add a local DNS override for the domain.
   - *Done when:* the test page loads over mobile data with a valid certificate, and an IP banned by hand with `cscli decisions add` gets a 403.
10. **Authentik.** flux/apps/authentik/: the Helm chart with server and worker, its own CloudNativePG cluster authentik-db, an HTTPRoute for auth.example.com, and blueprints for both users and the Immich OIDC application.
    - *Done when:* both users can log in at auth.example.com over mobile data, and the Immich application exists without having been created by hand.
11. **Immich.** Everything in `flux/apps/immich/`, with OIDC pointed at Authentik.
    - *Done when:* both phones back up over mobile data, smart search finds a photo by description, the first VolSync backup succeeded, and the `immich` database has a completed base backup in the bucket. Then migrate from Google Photos and run the drills in section 11.

## Verification and restore drills

A backup counts only once it has been restored. Run every drill once after phase 11, then quarterly, and write the time each one took in `docs/runbooks/`. Those timings are also what you'd show an employer.

- [ ] **Database restore:** bootstrap a new CloudNativePG cluster from the bucket in a test namespace and point a throwaway Immich in a test namespace at it.
- [ ] **Library restore:** a VolSync ReplicationDestination restores `immich-restic` into a new PVC; compare checksums of 20 random originals.
- [ ] **Cluster rebuild:** destroy and re-apply `tofu/cluster`. Flux restores every app, CloudNativePG recovers both databases from the bucket, and VolSync restores the library. Time it end to end.
- [ ] **Host update:** a kernel bump merged to `main` reaches node-1 through comin, it reboots, and every VM and app comes back on its own.
- [ ] **Drift:** edit a Deployment by hand with `kubectl edit`; Flux reverts it within its interval.
- [ ] **Protection:** scan the public URL from a mobile connection; CrowdSec bans the IP and the gateway returns 403.
- [ ] **Spend ceiling:** the UpCloud low-balance alert fires when its threshold is temporarily raised above the current balance.
- [ ] **Wi-Fi loss:** switch the access point off for five minutes. node-1 reconnects on its own, and every service recovers without anyone touching the laptop.
- [ ] **Terrakube down:** stop its containers and apply a small change to `tofu/edge` from your workstation through the break-glass path in section 6.
- [ ] **Alerts:** break one thing per sender (a Flux Kustomization, a database backup, a comin deploy, a drift plan in Terrakube) and confirm each alert reaches your phone through ntfy.

## When node 2 arrives, and later

Node 2 adds a worker and a second storage replica, not a second control plane. With two members, etcd is no more available than with one, so the cluster keeps one control plane until a third machine exists. Two would be worse than one: etcd needs a majority, so losing either laptop would stop the cluster, where today losing node 2 changes nothing.

**Node 2**

1. `nix/hosts/node-2`, installed with `nixos-anywhere --flake .#node-2`. It joins the Incus cluster with a join token from `incus cluster add node-2`, kept in its SOPS file.
2. In `tofu/cluster`, add `talos-w-2` to the node list, pinned to node-2 with its own Longhorn disk. It reuses the worker path `talos-w-1` already proved.
3. Raise the Longhorn StorageClass to 2 replicas and set `numberOfReplicas: 2` on existing volumes. Once Longhorn reports them healthy, losing one laptop no longer loses photos.
4. Rebalance: run Immich ML on whichever node has more free memory, and set instances to 2 on both CloudNativePG clusters for a streaming replica with automatic failover.

**Two Wi-Fi hosts.** Each host keeps its own routed lab network (node-2 gets 10.30.1.0/24), and each has a static route to the other's subnet through the other's Wi-Fi address, declared in Nix. The access point must allow client-to-client traffic. Pin Envoy Gateway to node-1's Talos node so its LoadBalancer IP stays on the network the port forward reaches. Incus OVN networking can span both hosts if one shared lab network is ever needed. Longhorn writes to both replicas before confirming, so write speed drops to the Wi-Fi link between the laptops. That's acceptable for photos, but measure it.

**Node 3:** move to three control planes, one per host. Incus also gets a proper three-member database.

**Later experiments**, each a self-contained change:

- GPU machine learning with the GTX 1050 through PCI passthrough and the Talos NVIDIA extensions. Laptop GPUs are often hard to pass through, so try it on node 2 first.
- Monitoring: VictoriaMetrics or kube-prometheus-stack plus Grafana, once there's memory to spare.
- A binary cache (Attic on a NixOS host) so comin downloads builds instead of compiling them.

## Open questions and facts to verify

Six questions need answers from you before phase 1. The verify list is for Claude Code: check each item against the current docs before writing code that depends on it, and update this spec when something differs.

**Before phase 1 (from you)**

- [ ] Router model, and whether it supports DHCP reservations, port forwarding and NAT loopback.
- [ ] Domain name and DNS provider. It needs both an OpenTofu provider and cert-manager DNS-01 support (deSEC is one option).
- [ ] The laptop's CPU thread count, plus its Wi-Fi standard and signal strength where it will sit.
- [ ] Whether your ISP allows inbound ports 80 and 443 on your plan.
- [ ] Total size of the Google Photos export, compared with the roughly 230 GB library budget.
- [ ] UpCloud zone for Object Storage: the closest one to home.
- [ ] GitHub repository name, tailnet name, and both users' email addresses for the Authentik blueprints.

**Verify against current docs**

- [ ] Immich: the supported PostgreSQL and VectorChord versions for the pinned release, and the steps when the database user isn't a superuser ([Immich: pre-existing Postgres](https://docs.immich.app/administration/postgres-standalone)).
- [ ] Immich chart: the values layout since the move to the newer common library, `valkey.enabled`, and `persistence.library.existingClaim` ([immich-charts](https://github.com/immich-app/immich-charts)).
- [ ] Talos and Longhorn: the extension names, `UserVolumeConfig`, and the `/var/mnt/longhorn` data path for the current Talos release ([Longhorn on Talos](https://longhorn.io/docs/advanced-resources/os-distro-specific/talos-linux-support/)).
- [ ] Incus OpenTofu provider: whether to boot Talos from an imported image or an ISO, and whether cloud-init network config works with the `nocloud` image.
- [ ] Cilium on Talos: installing it with OpenTofu's Helm provider, then having Flux take over the same release.
- [ ] CrowdSec with Envoy Gateway: which bouncer to use and how it attaches (external authorization or another mechanism).
- [ ] CloudNativePG: a supported PostgreSQL image with VectorChord, managed roles with superuser, and the Barman Cloud plugin's ObjectStore settings for UpCloud's S3 endpoint.
- [ ] VolSync with Longhorn: the VolumeSnapshotClass settings and the restic mover's retention fields.
- [ ] OpenTofu's s3 backend against UpCloud Object Storage: endpoint flags and native locking.
- [ ] UpCloud: Object Storage pricing at your expected size, and what happens to services and buckets when prepaid credit runs out.
- [ ] comin: option names for the remote, branches and the poll interval.
- [ ] Incus networking: fixed DHCP leases (`ipv4.address`) through the OpenTofu provider, and NixOS nftables rules living alongside the rules Incus writes for `labbr0`.
- [ ] Terrakube on NixOS: running its containers through `virtualisation.oci-containers`, OpenTofu engine selection per workspace, and S3-compatible state storage on UpCloud.
- [ ] Authentik: Helm chart values for an external Postgres, blueprint format for users and OIDC applications, and Immich's OAuth settings.
- [ ] Tailscale Funnel: serving only Terrakube's webhook path (path mapping in `tailscale serve`), and the exact webhook URL Terrakube registers with GitHub.
- [ ] Terrakube: scheduled plan-only runs per workspace, and reading another workspace's outputs from inside a run.
- [ ] Flux multi-tenancy: the controller flags for cross-namespace refs and default service accounts, and cosign `verify` on `OCIRepository` for keyless GitHub Actions signatures.
- [ ] Envoy Gateway `SecurityPolicy` with Authentik as the OIDC provider for apps without their own login.
- [ ] ntfy as a target for Flux's notification-controller (native provider or generic webhook), and from Terrakube templates.
- [ ] Terrakube's OpenTofu provider: resources for the organization, VCS connection, workspaces, webhooks and templates.
