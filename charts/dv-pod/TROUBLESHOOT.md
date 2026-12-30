# Troubleshooting Guide

## Recovering .charon Directory After DKG

After a successful Distributed Key Generation (DKG) ceremony, you may need to recover the `.charon` directory from the Kubernetes pod to share with peers or for backup purposes.

### Recovery Steps

1. **Create a local recovery directory:**
   ```bash
   mkdir -p ~/charon-recovery
   ```

2. **Copy the .charon directory from the pod:**
   ```bash
   kubectl cp <namespace>/<pod-name>:/charon-data/ ~/charon-recovery/.charon -c validator-client
   ```

   Replace:
   - `<namespace>` - Your Kubernetes namespace (e.g., `obol-stack-test-cluster`)
   - `<pod-name>` - The dv-pod pod name (e.g., `<release-name>-0`)

   Use `-c validator-client`, not `-c dv-pod`: the charon container can't see `validator_keys/`, so a copy from it
   has no key shares. With the Prysm validator client (its image has no `tar`, which `kubectl cp` needs), use
   `-c vc-files`. With `validatorClient.enabled: false`, use the short-lived pod in the README's "Backing up
   charon-data" section.

3. **Verify the recovery:**
   ```bash
   ls -la ~/charon-recovery/.charon
   ```

   You should see:
   - `cluster-lock.json` - The finalized cluster configuration
   - `cluster-definition.json` - The original cluster definition
   - `deposit-data.json` - Validator deposit data
   - `validator_keys/` - Directory containing keystore files and passwords

4. **Create an archive for sharing (optional):**
   ```bash
   cd ~/charon-recovery
   tar -czf charon-cluster-backup.tar.gz .charon/
   ```

### What Gets Recovered

The `.charon` directory contains all outputs from the DKG ceremony:

- **cluster-lock.json**: Distributed validator cluster configuration with operator ENRs and validator public keys
- **cluster-definition.json**: Original DKG ceremony parameters
- **deposit-data.json**: Ethereum deposit data for the validators (needed for staking deposits)
- **validator_keys/**: Individual validator keystores and their passwords (2 files per validator)

### Sharing with Peers

After recovery, you can share the relevant files with your cluster peers:
- Each operator needs their own validator keystores from the `validator_keys/` directory
- All operators need the same `cluster-lock.json` file
- The `deposit-data.json` is needed by whoever will submit the validator deposits

**Security Note**: Handle validator keystores and passwords with extreme care. Never share keystores over insecure channels.

## `charon exit` or `charon edit` can't find the key shares

Since chart 0.23 the charon container (`dv-pod`) sees an empty `/charon-data/validator_keys`, so commands that need
the key shares (`charon exit sign`, `charon edit …`) fail through `kubectl exec -c dv-pod`. Run them from a backup
copy of `charon-data` (see "Recovering .charon Directory After DKG" above) with a local charon of the same version.

## Charon v2, the proposer config and the validator client

- **Render fails with "charon v1 can't follow the Gloas fork"**: `image.tag` is a v1 tag, usually kept by
  `helm upgrade --reuse-values`. Unset it (the chart pins v2.0.0) or upgrade with `--reset-then-reuse-values`.
- **Render fails on `charon.p2pAllowlist` / `p2pDenylist`**: charon v2 removed them. Unset them.
- **The validator client logs "Waiting for the vc-files container"**: on the first start of charon v2 there is
  no proposer config yet; charon writes `/charon-data/vc-config/proposer-config.json` once it reaches its beacon
  node, then `vc-files` writes the validator client's files. Check `kubectl logs <pod> -c dv-pod` (beacon node
  reachable and synced?) and `kubectl logs <pod> -c vc-files`.
- **The validator client exits with "wrote no keys and proposer settings"**: `vc-files` failed and there is no
  earlier import to fall back on. `kubectl logs <pod> -c vc-files` names the cause: no `keystore-*.json` (with
  `validatorClient.keystores.secretName`, the Secret must hold `keystore-N.json` and `keystore-N.txt` pairs), or a
  proposer config the client can't take. With an earlier import, the validator client logs a warning and starts
  with that instead.
- **A proposer config change isn't applied by the validator client**: it reads its settings only on start.
  Restart the pod (`kubectl delete pod <pod>`); `vc-files` then writes them again from the current file.
  `kubectl exec <pod> -c dv-pod -- charon alpha proposer` shows the revision charon uses.
- **A revision agreed under chart 0.25 is gone**: chart 0.25 let charon keep the proposer config inside its
  container, so a restart lost it, and charon fell back to an unsigned revision 0. If the revision was published
  to the Obol API, fetch it into this node's file, then restart the pod:
  `kubectl exec <pod> -c dv-pod -- charon alpha proposer fetch`. Otherwise run `charon alpha proposer edit` again
  with the other operators. A cluster that ran its DKG with charon v2 under this chart already has the signed file
  from the DKG, which 0.26 now uses.
- **Charon exits with "proposer config file belongs to another cluster"**: the lock changed (a `charon edit`
  ceremony, or another `configMaps.clusterLock`) but `/charon-data/vc-config/proposer-config.json` is the old
  cluster's. Put the `vc-config/proposer-config.json` from the edit's output directory in its place (or remove the
  file to have charon write revision 0 from the new lock), using a short-lived pod that mounts the
  `charon-data-<pod>` PVC read-write on the same node, as in the README's "Backing up charon-data" section.
- **Lodestar refuses to start over trusted payments**: its `vc-flags.txt` lacks `--allowDangerousTrustedPayments`,
  which charon adds whenever the builder maximum execution payment is above 0. Restart the pod so `vc-files`
  writes the flags from the current proposer config.
- **The validator client rejects a duplicate flag**: `validatorClient.config.extraArgs` repeats a flag from
  `vc-flags.txt` (`--distributed`, builder or fee recipient flags). Remove it from `extraArgs`.

## DKG and identity

- **Where is it stuck?** `kubectl get cm <release>-dkg-status -o jsonpath='{.data.phase} {.data.message}'`, then the
  logs of the init container named in `kubectl get pod <release>-0` (`dkg-sidecar`, `charon-dkg`, `dkg-report`).
- **`charon-dkg` keeps retrying**: every operator's pod must be running the DKG at the same time, with the same charon
  minor version. Check peers' status and that relays (`https://*.relay.obol.tech`, TCP 3610) are reachable.
- **`charon-dkg` says the data dir contains `validator_keys/` but no lock**: an earlier DKG wrote partial output.
  The chart never deletes key material. Back up `/charon-data`, compare with your peers (did the DKG complete for
  them? is the lock published on the Obol API?), then clean up by hand.
- **"differs from the ENR private key in Secret"**: `/charon-data/charon-enr-private-key` was written with another
  identity. Find which identity the cluster definition/lock lists before changing anything.
- **Phase `WaitingForDefinition`, no pod**: the release is in `mode: enr` (identity only; the StatefulSet has 0
  replicas and nothing polls the Obol API). Upgrade the same release to `mode: definition` or `mode: launchpad` to
  join; the ENR Secret is kept. Don't use a placeholder Launchpad invite (fake operator address, zero config hash)
  to park a node: the sidecar polls the Obol API forever and reports a 404. If a release switched from such an
  invite to `mode: enr` still shows `WaitingForInvite`, the old sidecar wrote once more while its pod terminated;
  re-run the same `helm upgrade`.
- **ENR job "refusing to overwrite"**: the ENR Secret exists without the private key field. Fix the Secret or
  delete it (only if this identity is not in any cluster).
- **Two releases in one namespace shared `charon-enr-private-key`** (charts < 0.22): one of them has the wrong
  identity. Keep the Secret with the release whose ENR is in the cluster lock, and give the other release its own
  identity via `charon.enr.existingSecret.name`.
- **`ErrImagePull` for `charon-dkg-sidecar:1.1.0`**: the tag isn't published yet; see the README.
