---
status: accepted
date: 2026-12-16
---

# One object storage user per bucket on a public endpoint

## Context and Problem Statement

A Managed Object Storage service has an endpoint that is either public,
reachable from the internet, or private, reachable only from an UpCloud
private network. Every client of the buckets runs at home, outside UpCloud:
the workstation, Terrakube on node-1, and the backup jobs in the cluster.

Every request must be signed with an access key. The service has users and
policies in the AWS IAM JSON format. Its built-in policies, such as
`ECSS3FullAccess`, apply to every bucket in the service. Policies support the
`aws:SourceIp` condition.

How do the clients reach the buckets, and with what rights?

## Considered Options

1. A private endpoint, reached from home through a VPN into UpCloud.
2. A public endpoint and one key with full access to every bucket.
3. A public endpoint, and one user per bucket whose policy covers only that
   bucket.
4. Option 3, with each policy also limited to the home IP address.

## Decision Outcome

Chosen option: 3. Each user's policy allows `s3:*` on `arn:aws:s3:::<bucket>`
and `arn:aws:s3:::<bucket>/*`, and nothing else. A new bucket gets its own
user, policy and key.

Option 1 adds a VPN that has to work at the moment a restore is needed.
Option 2 exposes every bucket through one leaked key. Option 4 is left open:
it would lock the `tofu-state` key out away from home, which is where a
break-glass apply may happen.

## Consequences

Good:

- A leaked key exposes one bucket, not all of them.
- No network path into UpCloud has to be maintained.

Bad:

- Anyone on the internet can reach the endpoint, so the protection rests
  entirely on the keys and on encrypting data before upload: OpenTofu state
  encryption and restic do; Postgres backups need their own decision.
- `s3:*` includes deleting object versions and changing the versioning
  setting, so a leaked `tofu-state` key can erase the history that versioning
  keeps.
- Every bucket adds a key to store and rotate.
