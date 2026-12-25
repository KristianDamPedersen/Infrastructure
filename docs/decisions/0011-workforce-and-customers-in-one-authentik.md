---
status: accepted
date: 2026-12-25
---

# Workforce and customers in one Authentik

## Context and Problem Statement

Authentik runs in the cluster as the identity provider. Two kinds of people
sign in. The workforce (the owner, the second user, and people they add) uses
internal tools such as Backstage and Flux's UI, and the apps they are granted,
much like Entra ID at work. Customers sign up themselves to individual public
apps, like Entra External ID. Authentik has one user directory per instance,
user types (`internal`, `external`, service accounts), applications with
access policies, enrollment flows and brands. Components declare an `auth`
mode in the tenant list (ADR-0008).

How do workforce users and customers sign in, and how does a component choose?

## Considered Options

1. One Authentik for both, with user types, per-app access policies and a
   sign-up flow per customer app.
2. Two Authentik instances, one for the workforce and one for customers.
3. A separate identity provider instance per customer app.

## Decision Outcome

Chosen option: 1.

- Workforce users are `internal` users, created by the owner or through the
  Google source with its allowlist. Customers are `external` users who sign
  up through an app's own enrollment flow. A customer has one account across
  every app and gets access per app by group (`app-<name>-users`).
- Each component's `auth` field is one of four modes, and the platform
  generates the Authentik objects from it:
  - `none`: no sign-in through the platform.
  - `sso`: workforce only. The app does OIDC against Authentik, and the
    access policy allows the `staff` group.
  - `b2c`: customers. OIDC plus a per-app enrollment flow that creates
    `external` users in the app's group.
  - `gateway`: for apps with no login of their own. Envoy Gateway's
    `SecurityPolicy` puts Authentik in front.
- The app receives its client as the `<component>-oidc` Secret. The .NET
  template offers `none`, `sso` and `b2c`.
- Authentik's sign-in, sign-up and OIDC paths are public; its admin interface
  is only reachable on the internal Gateway (ADR-0012).
- Phase 10 builds workforce sign-in. `b2c` needs an email service, a captcha
  and privacy basics first.

Option 2 doubles the memory, upgrades and backups for a handful of apps.
Option 3 gives each app separate customer identities, but needs an instance
per app.

## Consequences

Good:

- One instance to run, back up and upgrade, with workforce and customers kept
  apart by user type and policy.
- Choosing sign-in for a component is one field in the tenant list.
- Customers get one account across the owner's apps.

Bad:

- Customer accounts can't be separated per app; an app that needs its own
  customer identity space doesn't fit.
- Sign-in and sign-up pages are public, so Authentik is an internet-facing
  target and needs rate limits and CrowdSec in front.
- Customer accounts are personal data, which brings GDPR duties.
- A broken Authentik stops sign-in for workforce and customers alike.
