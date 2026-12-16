---
status: accepted
date: 2026-12-16
---

# Object storage in Frankfurt (europe-2)

## Context and Problem Statement

UpCloud Managed Object Storage holds the OpenTofu state and, later, the
off-site backups of the databases and photo volumes: hundreds of gigabytes.
Moving it to another region means copying all the data and changing every
client's endpoint and keys.

The lab is in Denmark. UpCloud offers the service in europe-1 (Helsinki),
europe-2 (Frankfurt), europe-3 (Stockholm) and europe-4 (Copenhagen), among
others. On 2026-12-16 the API refused to create a service in europe-4:
"Service creation is temporarily disabled in europe-4 region", with no date
for reopening.

Which region holds the object storage?

## Considered Options

1. europe-4, Copenhagen, after waiting for it to reopen.
2. europe-2, Frankfurt.
3. europe-3, Stockholm.
4. europe-1, Helsinki.

## Decision Outcome

Chosen option: 2. Copenhagen has no reopening date, and the remaining regions
differ by a few milliseconds of latency, which doesn't matter for state and
backups. Frankfurt was the region first planned for the lab.

## Consequences

Good:

- The bootstrap is not blocked on an unknown date.

Bad:

- The data is farther from home than Copenhagen would have been.
- If Copenhagen reopens, moving there is a full data migration, so the region
  is effectively permanent.
- All off-site copies sit in one region; there is no geographic redundancy.
