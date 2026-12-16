---
status: accepted
date: 2026-12-16
---

# Bucket versioning through the aws provider

## Context and Problem Statement

The `tofu-state` bucket must keep old versions of each state file, so a
corrupted or deleted state can be restored. UpCloud's OpenTofu provider
(v5.50) cannot enable versioning on a bucket. UpCloud's S3 API supports it.

How is versioning turned on and kept declared?

## Considered Options

1. Turn it on once by hand with an S3 client.
2. The `hashicorp/aws` provider pointed at UpCloud's S3 endpoint, managing
   `aws_s3_bucket_versioning`.
3. Wait for UpCloud's provider to support it.

## Decision Outcome

Chosen option: 2. The provider logs in with the `tofu-state` user's key and
skips every AWS-specific check (credentials, account ID, metadata API, region),
and uses path-style addressing.

The provider's credentials are created in the same root, so a fresh root is
applied in two rounds: first with `-target` on the access keys and the user
policies, then a normal apply. `depends_on` makes the versioning wait for the
policy attachment, which grants the key its access but is not visible in the
references.

## Consequences

Good:

- Versioning is declared in code and drift shows up in `tofu plan`.

Bad:

- A second, large provider in the root.
- A fresh root can't be applied in one step.
- If UpCloud's provider gains versioning later, moving to it needs a new ADR.
