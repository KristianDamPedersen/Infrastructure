---
status: accepted
date: 2026-12-16
---

# Seed state encrypted in Git

## Context and Problem Statement

OpenTofu is split into separate roots. The `seed` root creates the UpCloud
Managed Object Storage service, its buckets and their access keys. The other
roots keep their state in those buckets, so `seed` can't: its state would live
in a bucket it creates and manages itself.

The state holds the secret access keys in plain text. The repository is public
on GitHub, and one person operates the infrastructure.

Where does the `seed` state live?

## Considered Options

1. A local state file, not committed.
2. The state committed to Git unencrypted.
3. The state committed to Git, encrypted with OpenTofu state encryption.
4. Bootstrap with local state, then migrate it to the `s3` backend in the
   `tofu-state` bucket that `seed` creates.
5. A bucket at another provider, used only for this state.

## Decision Outcome

Chosen option: 3. The state and plan files are encrypted with the `pbkdf2` key
provider and the `aes_gcm` method, with `enforced = true` so OpenTofu refuses to
write them unencrypted. The passphrase is the input variable `state_passphrase`,
supplied as `TF_VAR_state_passphrase` by secretspec, with a copy in the password
manager.

Option 1 loses the state with the workstation. Option 2 publishes the access
keys. Option 4 makes `seed` manage the bucket its own state lives in, so a
mistaken apply can lock it out of its own state. Option 5 adds a second cloud
account for a single small file.

## Consequences

Good:

- A `git clone` restores the state, and Git keeps its history.
- No service has to exist before the first apply.

Bad:

- The passphrase is a single point of failure: without it the state is
  unreadable.
- The ciphertext is public, so its safety rests on the passphrase's strength
  against offline guessing. The passphrase must be long and random.
- Git provides no state locking. Two concurrent applies would overwrite each
  other; this is accepted while there is one operator.
- Every apply must be followed by a commit, or Git and reality diverge.
- Every `tofu` command, `init` included, needs the passphrase.
