---
status: accepted
date: 2026-12-25
---

# Public and internal Gateways

## Context and Problem Statement

The router forwards ports 80 and 443 to node-1, which DNATs them to one
LoadBalancer IP on `labbr0`, `10.30.0.200`, where Envoy Gateway terminates TLS
(section 7 of the spec). Some services must be public: customer apps,
Immich, Authentik's sign-in. Others must never be: Backstage, Flux's UI,
Longhorn's UI, Authentik's admin interface, and components only the workforce
uses. Workforce devices reach `10.30.0.0/24` through node-1's Tailscale
subnet route. Cilium hands out LoadBalancer IPs from `10.30.0.200`–`.220`, and
cert-manager issues certificates with DNS-01 through Cloudflare, which works
without a public route. Components declare an `exposure` in the tenant list
(ADR-0008).

How are internal services served, separately from public ones?

## Considered Options

1. One Gateway, with internal routes protected by sign-in or source IP.
2. Two Gateways: a public one on `10.30.0.200`, which the router forwards to,
   and an internal one on `10.30.0.201`, reachable only over the tailnet.
3. The Tailscale Kubernetes operator, exposing internal services on the
   tailnet directly.

## Decision Outcome

Chosen option: 2.

- The public Gateway keeps `10.30.0.200`. The internal Gateway gets
  `10.30.0.201`, which no port forward points at.
- Public hostnames are `<name>.kristianpedersen.dk`. Internal hostnames are
  `<name>.int.kristianpedersen.dk`, with a DNS record for `*.int` pointing at
  `10.30.0.201` and their own wildcard certificate.
- A component's `exposure` (`internal` by default, or `public`) decides which
  Gateway its routes attach to; listeners only accept routes from namespaces
  labelled for them.

Option 1 puts every internal service one misconfigured route away from the
internet. Option 3 adds an operator and a Tailscale device per service.

## Consequences

Good:

- An internal service is unreachable from the internet even if its route or
  sign-in is wrong.
- Nothing goes public by accident: `internal` is the default.
- Internal services get real certificates without a public route.

Bad:

- A second Gateway and a second wildcard certificate to run.
- Internal hostnames resolve to a private address in public DNS, which
  reveals the lab's address plan.
- Workforce devices off the tailnet can't reach internal services at all.
