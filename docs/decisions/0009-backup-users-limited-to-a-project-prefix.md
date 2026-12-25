---
status: accepted
date: 2026-12-25
---

# Backup users limited to a project prefix

## Context and Problem Statement

ADR-0003 gives each bucket its own object storage user, limited to that
bucket. The platform's buckets are `pg-backups`, for CloudNativePG base
backups and WAL, and `immich-restic`, for the Immich library. Each project
with a database gets its own CloudNativePG cluster, which backs up through the
Barman Cloud plugin with an access key stored in the project's namespace.
Projects are declared in the tenant list (ADR-0008), which `tofu/edge` can
read. Tenants are treated as untrusted: one project must not read another
project's backups.

UpCloud policies use the AWS IAM JSON format, so a policy can limit a user to
a key prefix such as `arn:aws:s3:::pg-backups/<project>/*`.

How do project databases reach object storage, and with what rights?

## Considered Options

1. A bucket and a user per project, as ADR-0003 does for the platform's
   buckets.
2. The shared `pg-backups` bucket, with one user per project whose policy
   covers only `pg-backups/<project>/`.
3. The shared `pg-backups` bucket with one key for every project.

## Decision Outcome

Chosen option: 2.

- `tofu/edge` creates one user and access key per project with a database,
  from the tenant list, with a policy limited to `pg-backups/<project>/*`
  and to listing that prefix.
- `tofu/platform` writes the key as `<project>-backup-s3` in the project's
  namespace, once Flux has created the namespace.
- The platform's own databases (Immich, Authentik) keep the prefixes the spec
  already gives them.

Option 1 creates a bucket per project and adds a bucket to every onboarding.
Option 3 lets any project read and delete every other project's backups.

## Consequences

Good:

- Each key can only touch its own project's backups, which keeps ADR-0003's
  intent.
- Onboarding a project with a database adds no bucket, only a user.
- Restoring one project means reading one prefix.

Bad:

- Retention and versioning are set per bucket, so every project in
  `pg-backups` shares them.
- A wrong prefix in a policy exposes another project's backups; the policy
  template is the one place that guards it.
- Bucket-wide limits, such as a size cap, can't be set per project.
