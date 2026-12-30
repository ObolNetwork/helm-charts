
DV-Pod
===========

![Version: 0.26.0](https://img.shields.io/badge/Version-0.26.0-informational?style=flat-square) ![Type: application](https://img.shields.io/badge/Type-application-informational?style=flat-square) ![AppVersion: 2.0.0](https://img.shields.io/badge/AppVersion-2.0.0-informational?style=flat-square)

A Helm chart for deploying a single distributed validator pod consisting of a Charon middleware client and validator client.

**Homepage:** <https://docs.obol.org/>

## Source Code

* <https://github.com/ObolNetwork/charon>

For a quick start guide, please refer to [QUICKSTART.md](./QUICKSTART.md).

# How to use this chart

A distributed validator cluster is composed of the following containers:

- Single execution layer client
- Single consensus layer client
- Number of Distributed Validator clients [This chart]
- Number of Validator clients
- Prometheus, Grafana and Jaeger clients for monitoring this cluster.

![Distributed Validator Cluster](https://github.com/ObolNetwork/charon-distributed-validator-cluster/blob/main/DVCluster.png?raw=true)

## Choosing a mode

Each operator in a DV cluster runs one `dv-pod` release. How the node joins its cluster is set by `mode`:

| `mode` | Use when | Required values |
|---|---|---|
| `auto` (default) | Existing installs; infers one of the modes below from the values you set | as for the inferred mode |
| `launchpad` | Operators create/accept the cluster on [launchpad.obol.org](https://launchpad.obol.org) | `charon.operatorAddress` |
| `definition` | Someone ran `charon create dkg` and shares the definition (config hash, URL or file) | exactly one of `dkg.definition.configHash`, `.url`, `.configMap` |
| `lock` | You already have a `cluster-lock.json` and key shares | `configMaps.clusterLock` (+ `validatorClient.keystores.secretName`) |
| `lockHash` | Same, but the lock is over 1MB | `charon.lockHash` (+ `validatorClient.keystores.secretName`) |
| `enr` | You only need this node's ENR for now; the cluster definition comes later | none |

Missing or conflicting values fail at `helm install` time with a message naming the value to set.

In `launchpad` and `definition` modes the pod runs these init containers before charon starts:

1. `dkg-sidecar` waits until a fully signed definition containing this node's ENR is available.
2. `charon-dkg` (`dkg.runner: charon`, the default) runs `charon dkg` with the chart's own charon `image`, so the
   DKG always uses the same charon version as `charon run`. It retries until every operator is online, and never
   deletes anything from the data directory.
3. `dkg-report` records the result in the status ConfigMap.
4. Validator key import for the chosen validator client.

`dkg.runner: sidecar` keeps the pre-0.22 behaviour, where the sidecar runs the charon binary bundled in its image.

> [!IMPORTANT]
> `dkg.runner: charon`, `mode: definition` and status reporting need `obolnetwork/charon-dkg-sidecar:1.1.0`
> (the chart default). Until that tag is published, pods using it stay in `ErrImagePull`; pin an older tag with
> `charon.dkgSidecar.image.tag` and `dkg.runner: sidecar` if you need the legacy flow meanwhile.

## Reading the ENR and DKG progress (no Secret access needed)

The ENR job writes this node's public ENR to the ConfigMap `<fullname>-enr`, and the sidecar keeps the ConfigMap
`<fullname>-dkg-status` up to date (`phase`, `message`, `signatures`, `configHash`, `lockHash`, ...):

```sh
kubectl get configmap my-dv-pod-enr -n dv-pod -o jsonpath='{.data.enr}'
kubectl get configmap my-dv-pod-dkg-status -n dv-pod -o jsonpath='{.data.phase}{"\n"}{.data.message}{"\n"}'
```

Phases: `WaitingForDefinition` (`mode: enr`, written by the chart), `Initializing`, `WaitingForInvite`, `WaitingForSignatures`, `DefinitionReady`, `RunningDKG`, `Complete`,
`LockPresent`, `Failed`. To let an agent in another namespace watch these two ConfigMaps (get/watch by name only,
never Secrets), list its service account in `statusReaders`.

## Launchpad route

```sh
helm upgrade --install my-dv-pod obol/dv-pod -n dv-pod --create-namespace \
  --set mode=launchpad \
  --set network=hoodi \
  --set 'charon.beaconNodeEndpoints[0]=<BEACON_NODE_ENDPOINT>' \
  --set charon.operatorAddress=0xYOUR_OPERATOR_ADDRESS
```

Paste the ENR (above) on the Launchpad when creating or accepting the cluster, and sign with the operator
wallet; the chart never signs. Once every operator has signed, the DKG runs automatically. Set
`charon.dkgSidecar.targetConfigHash` to join one specific definition.

## Direct route (cluster definition)

Collect each operator's ENR (`kubectl get cm <release>-enr ...`), create the definition and share its config hash:

```sh
charon create dkg --network=hoodi --num-validators=1 \
  --fee-recipient-addresses=0x... --withdrawal-addresses=0x... \
  --operator-enrs=enr:-...,enr:-...,enr:-...,enr:-... --publish
```

Each operator then installs with the same definition; no operator address is needed:

```sh
helm upgrade --install my-dv-pod obol/dv-pod -n dv-pod --create-namespace \
  --set mode=definition \
  --set dkg.definition.configHash=0xCONFIG_HASH \
  --set network=hoodi \
  --set 'charon.beaconNodeEndpoints[0]=<BEACON_NODE_ENDPOINT>'
```

Use `dkg.definition.url` for a definition served over HTTPS, or `dkg.definition.configMap` for a file
(`kubectl create configmap cluster-definition --from-file=cluster-definition.json`). The sidecar checks that this
node's ENR is in the definition. Definitions created with operator addresses still need every operator to sign
on the Launchpad; ENR-only definitions don't. See [values-examples/definition.yaml](./values-examples/definition.yaml).

## Identity first (`mode: enr`)

`mode: enr` creates and publishes this node's ENR and nothing else. The ENR job runs as in every mode; the
StatefulSet is rendered with 0 replicas, so no pod runs, nothing polls the Obol API and no DKG starts. The chart
writes phase `WaitingForDefinition` to the status ConfigMap. Use it to hand out ENRs before a cluster definition
exists, instead of parking the node on a placeholder Launchpad invite.

```sh
helm upgrade --install my-dv-pod obol/dv-pod -n dv-pod --create-namespace \
  --set mode=enr --set network=hoodi \
  --set 'charon.beaconNodeEndpoints[0]=<BEACON_NODE_ENDPOINT>'
```

To join, upgrade the **same release in the same namespace** to `definition` or `launchpad` mode. The StatefulSet
and its ENR Secret volume are kept while in `mode: enr`, so the upgrade reuses the same ENR Secret
(`<fullname>-enr-key`, see [ENR identity](#enr-identity)) and the ENR you shared stays valid. The pod and its PVCs
are created at that upgrade:

```sh
helm upgrade my-dv-pod obol/dv-pod -n dv-pod --reset-then-reuse-values \
  --set mode=definition --set dkg.definition.configHash=0xCONFIG_HASH
```

> [!WARNING]
> Switching a running node to `mode: enr` scales it to zero: charon and the validator client stop. Its PVCs are
> retained (`persistence.retentionPolicy`).

No central-monitoring Prometheus runs in `mode: enr` either. Switching a release that is still polling a placeholder Launchpad invite: if its old sidecar writes once more while the pod terminates, the phase can show `WaitingForInvite` again; re-run the same `helm upgrade` to restore `WaitingForDefinition`.

See [values-examples/enr.yaml](./values-examples/enr.yaml).

## Obol Stack

In the [Obol Stack](https://obol.org/stack) use the in-cluster beacon node, the Stack's Prometheus and let the
Hermes agent watch progress. [values-examples/obol-stack.yaml](./values-examples/obol-stack.yaml) sets:

- no `charon.beaconNodeEndpoints`: empty means the Stack's node for `network`
  (`http://ethereum-beacon.ethereum-<network>.svc.cluster.local:5052`, created by
  `obol network install ethereum --network <network>`). Set it if your deployment has another id (`obol network list`).
- `serviceMonitor.enabled: true` with `serviceMonitor.labels.release: monitoring`
- `statusReaders: [{namespace: hermes-obol-agent, serviceAccount: hermes}]`
- `charon.builderApi: false`: the Stack runs no MEV-boost (local blocks until Gloas, in-protocol builder bids after it)

With obol v0.19 or later, install it with `obol app`. That example becomes the app's `values.yaml`, and the
release and namespace are `dv-pod-<id>`:

```sh
obol app install obol/dv-pod@0.26.0 --name dv-pod --id hoodi --set network=hoodi \
  --set charon.operatorAddress=0xYOUR_OPERATOR_ADDRESS
```

Change it later by editing that `values.yaml` and running `obol app sync`. Don't also `obol helm upgrade` an
`obol app` release: the next sync refuses (or, with `--force`, reverts it). Put the central monitoring token in a
Secret with `obol app secret set dv-pod/hoodi obol-monitoring --from-file token=<file>` and set
`centralMonitoring.existingSecret: obol-monitoring`.

To publish the ENR before there is a cluster to join, use `--set mode=enr` instead of the operator address, then
set `mode: definition` or `mode: launchpad` in `values.yaml` and sync. The ENR is kept.

Plain Helm still works, for example for releases installed before obol v0.19:

```sh
obol helm upgrade --install my-dv-pod obol/dv-pod -n dv-pod --create-namespace \
  -f obol-stack.yaml --set network=hoodi --set charon.operatorAddress=0xYOUR_OPERATOR_ADDRESS
```

## Import an existing cluster (`mode: lock`)

If you already have private keys and charon artifacts from a central key creation or a DKG ceremony, provide them
to skip the DKG entirely.

#### From a `charon create cluster` output (a `./cluster/nodeN` folder structure)

```
./cluster/
├── node0/
│   ├── charon-enr-private-key
│   ├── cluster-lock.json
│   └── validator_keys/
│       ├── keystore-0.json
│       └── keystore-0.txt
└── ...
```

To deploy node0:
```sh
kubectl create secret generic node0-enr --from-file=cluster/node0/charon-enr-private-key
kubectl create secret generic validator-keys \
  --from-file=cluster/node0/validator_keys/keystore-0.json --from-file=cluster/node0/validator_keys/keystore-0.txt
kubectl create configmap cluster-lock --from-file=cluster/node0/cluster-lock.json

helm install my-dv-pod obol/dv-pod \
  --set mode=lock \
  --set charon.enr.existingSecret.name=node0-enr \
  --set configMaps.clusterLock=cluster-lock \
  --set validatorClient.keystores.secretName=validator-keys
```

#### From a DKG output (a `.charon/` folder)

```sh
kubectl create secret generic my-dv-pod-enr --from-file=.charon/charon-enr-private-key
kubectl create secret generic validator-keys \
  --from-file=.charon/validator_keys/keystore-0.json --from-file=.charon/validator_keys/keystore-0.txt
kubectl create configmap cluster-lock --from-file=.charon/cluster-lock.json

helm install my-dv-pod obol/dv-pod \
  --set mode=lock \
  --set charon.enr.existingSecret.name=my-dv-pod-enr \
  --set configMaps.clusterLock=cluster-lock \
  --set validatorClient.keystores.secretName=validator-keys
```

Also set `network` and `charon.beaconNodeEndpoints` (see [Install the chart](#install-the-chart)). The ENR secret
must be the identity listed in the lock, in the release namespace; the ENR job adds the public `enr` field if missing.

## ENR identity

The ENR private key is the node's charon identity and must never change once it is in a cluster. Its Secret is,
in order: `charon.enr.existingSecret.name`; on upgrade, whatever Secret the release already uses; the legacy shared
`charon-enr-private-key` (`secrets.defaultEnrPrivateKey`) if it exists and no other StatefulSet uses it; otherwise a
new per-release `<fullname>-enr-key`. Two releases in one namespace therefore never share an identity. The ENR job
never overwrites an existing key. Under `helm template`/GitOps (no `lookup`), the job performs the same legacy check
at runtime and copies an existing identity into `<fullname>-enr-key` instead of generating a new one.

## Upgrading from chart < 0.26 (charon v2.0.0, mainnet Gloas)

Mainnet forks to Gloas at epoch 505600 (**2027-01-26 14:40:23 UTC**); hoodi and sepolia already have. **Every node
of a cluster must run charon v2.0.0, i.e. this chart, before then**: charon v1 can't follow Gloas. Charon v2.0.0 is
backwards compatible with v1 nodes (its release notes' compatibility matrix), so nodes can upgrade one by one, but
all must be done before the fork. Mainnet
disables attester slashings (EIP-8560) at epoch 501248 (**2027-01-07 06:27:35 UTC**): beacon nodes and validator
clients must be updated before then, so upgrade by that date.

- Charon: **v2.0.0 on every network** (mainnet included). An explicit `image.tag` still wins (a v2.x tag, a digest),
  but a v1 tag now fails the render on every network.
- **`helm upgrade --reuse-values` keeps the `image.tag` of the release.** From chart 0.25 (empty `image.tag`) that
  picks up v2.0.0. From chart 0.24 or older it keeps `v1.11.x`, which now fails the render, and a tag you pinned
  (say `v2.0.0-rc6`) keeps running. Use `--reset-then-reuse-values` (Helm 3.14+), or unset `image.tag`. `obol app`
  stores only your overrides, so `obol app upgrade` picks up v2.0.0 unless you pinned `image.tag`.
- Validator client defaults on every network: Lighthouse v9.0.0, Teku 26.12.1, Lodestar v2.1.1, Prysm v7.5.0,
  Nimbus v26.12.1, the first stable releases that schedule mainnet's Gloas fork and EIP-8560. A pinned
  `validatorClient.image.tag` is kept: raise it to at least these.
- **The validator client now takes its settings from charon's proposer config** (see
  [Proposer config and the validator client](#proposer-config-and-the-validator-client)): a new `vc-files`
  container writes its key shares and proposer settings with `charon alpha validator keys` and
  `charon alpha validator config`, and the validator client imports them on start. The chart no longer passes a
  fee recipient, builder flags or `--distributed`: they come from the proposer config. The `import-keystores`,
  `prysm-wallet-import` and `nimbus-import` init containers are gone. The slashing protection DB stays where it
  was; the old keystore copies in `validator-data` (Teku `keys/` and `passwords/`, the Prysm `wallet/`, Lighthouse
  `validators/keystore-*.json`) are replaced by charon's layout on the first start.
- Charon keeps the proposer config on the `charon-data` volume, at `/charon-data/vc-config/proposer-config.json`
  (where `charon dkg` writes the signed one). Before 0.26 it wrote it inside the container, where it was lost on
  every restart, and ignored the one the DKG signed. If your cluster agreed on a revision with
  `charon alpha proposer edit` under chart 0.25, fetch it again after the upgrade (see
  [TROUBLESHOOT.md](./TROUBLESHOOT.md)).
- On the first start after the upgrade, the validator client waits until charon has reached its beacon node and
  written the proposer config (it logs `Waiting for the vc-files container`).
- Builders from the fork: a cluster whose lock is older than v1.12 starts from an unsigned proposer config that
  charon writes from the lock and the `charon.proposerConfig` seeds (default: gas limit 200000000, no builders).
  To use direct builders, set `charon.proposerConfig.builderUrls` (and any other seed) **identically on every
  node before its first start of charon v2**, or agree on them later with `charon alpha proposer edit`.
- Custom `validatorClient.config.extraArgs`: remove fee recipient, builder and distributed-validator flags
  (`--suggested-fee-recipient`, `--builder-proposals`, `--distributed`, ...); a duplicate can stop the client.

## Upgrading from chart < 0.22

- Do not upgrade before `obolnetwork/charon-dkg-sidecar:1.1.0` is published (or pin `charon.dkgSidecar.image.tag`):
  the upgrade restarts the pod, and the sidecar init containers run on every start, even with a lock present.
- Existing installs keep `mode: auto`, which infers the same behaviour as before, and keep their ENR Secret.
- `dkg.runner` now defaults to `charon`. For a node that already has its cluster-lock this changes nothing at
  runtime (all DKG steps skip). For a node still waiting for its DKG, all operators should use the same runner
  and charon version; set `dkg.runner: sidecar` to keep the old flow.
- `charon.builderApi` / `charon.directConnectionEnabled` are booleans; `"true"`/`"false"` strings still work, and
  `"false"` now really disables them (previously any non-empty string enabled MEV flags on the validator client).
- The schema is strict: unknown keys are rejected. Remove typos and keys the chart never had.
- The readiness probe (`/readyz`) is on; the charon Service publishes not-ready addresses so peers and external
  validator clients are unaffected.
- PVCs are retained when the StatefulSet is deleted or scaled down (`persistence.retentionPolicy`).
- The pod no longer mounts a service account token into charon or the validator client.

## Upgrading from chart < 0.23

- The charon container no longer sees the key shares: an empty read-only tmpfs covers `/charon-data/validator_keys`
  (`charon run` never reads them). A `prepare-charon-data` init container creates that directory once
  `cluster-lock.json` exists. Back up from the `validator-client` container (below): `kubectl cp … -c dv-pod`
  now copies an empty `validator_keys/`.
- Charon commands that need the key shares (`charon exit sign`, `charon edit …`) no longer work through
  `kubectl exec -c dv-pod`; run them from a backup copy of `charon-data` instead.
- The upgrade only replaces a pod that is Ready: the StatefulSet's rolling update waits on an unready pod, which
  then keeps the old spec, with charon still seeing the key shares. After upgrading, check that this prints
  nothing, and if it lists files, delete the pod (`kubectl delete pod my-dv-pod-0 -n dv-pod`) so it restarts on
  the new spec:
  `kubectl exec my-dv-pod-0 -n dv-pod -c dv-pod -- ls -A /charon-data/validator_keys`
- `containerSecurityContext` now sets `runAsNonRoot`, `runAsUser: 1000` and `seccompProfile: RuntimeDefault`. If you
  override it, keep charon non-root and without `CAP_SYS_ADMIN`, or it could unmount the tmpfs. `helm upgrade
  --reuse-values` keeps the old release's values, including the old `containerSecurityContext`; use
  `--reset-then-reuse-values` (Helm 3.14+) to pick up the new defaults.

## Upgrading from chart < 0.25 (Hoodi Gloas)

Hoodi forks to Gloas at epoch 143616 (2026-12-15 19:12:24 UTC). **Every node of a hoodi cluster must be on charon
v2.0.0-rc5 or newer before then**, or it can't propose with upgraded nodes after the fork.

- Charon: `image.tag` now defaults to empty and the chart picks the version for `network`: **v2.0.0-rc6 on hoodi
  and sepolia** (sepolia is already past Gloas, which charon v1 doesn't support), v1.11.4 on mainnet (charon v2 is
  a release candidate). An explicit `image.tag` still wins, but a v1 tag on hoodi or sepolia fails the render.
- Validator client defaults: Lighthouse **v8.4.0-rc.1 on hoodi** (v8.3.3 elsewhere); Teku 26.11.1, Lodestar v2.0.0,
  Prysm v7.4.0 and Nimbus v26.11.2 everywhere. These are the first releases that schedule Gloas on hoodi.
- **`helm upgrade --reuse-values` keeps the old `image.tag: v1.11.4`.** On hoodi or sepolia the render then fails
  with an error instead of quietly staying on charon v1. Use `--reset-then-reuse-values` (Helm 3.14+), or
  `--set image.tag=v2.0.0-rc6`. `obol app` stores only your overrides, so `obol app upgrade` picks up the new
  default unless you pinned `image.tag`.
- The `app.kubernetes.io/version` label now reports the charon version actually deployed.
- Charon v2 removed `--p2p-allowlist` / `--p2p-denylist`: unset `charon.p2pAllowlist` / `charon.p2pDenylist`, or the
  chart refuses to render with charon v2.
- After the fork, charon v2 hands fee recipients, gas limit and builders to the validator client through its signed
  proposer config (`charon alpha validator config`). Chart 0.25 doesn't wire that in: upgrade to 0.26.

## Upgrading from chart < 0.24

- Charon v1.11.4 (DKG robustness fixes, secret redaction). It is not Gloas-ready; Gloas support comes with
  charon v2.0.0.
- Default validator client images: Lighthouse v8.3.3, Teku 26.10.3, Prysm v7.3.2, Nimbus v26.10.2,
  Lodestar v1.51.0. None of them schedules Gloas on mainnet or Hoodi. Sepolia has forked into Gloas, which
  charon v1.11.x does not support. Values that pin `validatorClient.image.tag` are unaffected. Prometheus
  (central monitoring) moves to v3.16.0.
- New `mode: enr` (identity only, phase `WaitingForDefinition`); see [Identity first](#identity-first-mode-enr).
  A release parked on a placeholder Launchpad invite can switch to it; its ENR Secret and PVCs are kept.
- The charon tag (`image.tag`) and the ENR job's kubectl digest are chart values: `helm upgrade --reuse-values`
  keeps the old ones (charon v1.11.3). Use `--reset-then-reuse-values` (Helm 3.14+), or set them explicitly. The same
  applies to deployment tools that store the chart's full defaults as user values. The validator client and
  Prometheus defaults live in the templates and always follow the chart.

## Backing up charon-data

After the DKG, `/charon-data` on the `charon-data-<fullname>-0` PVC holds `cluster-lock.json`, `validator_keys/`
(key shares) and `deposit-data*.json`. Back it up off the cluster before activating validators. Copy it from the
`validator-client` container; the charon container (`dv-pod`) can't see the key shares:

```sh
kubectl cp dv-pod/my-dv-pod-0:/charon-data ./my-dv-pod-charon-data -c validator-client
# Obol Stack: obol kubectl cp dv-pod/my-dv-pod-0:/charon-data ./my-dv-pod-charon-data -c validator-client
ls my-dv-pod-charon-data/validator_keys   # must list keystore-*.json; if empty, the backup has no key shares
tar czf my-dv-pod-charon-data.tgz my-dv-pod-charon-data && rm -rf my-dv-pod-charon-data   # store encrypted
```

With the Prysm validator client, whose image has no `tar`, copy from the `vc-files` container instead (`-c vc-files`;
the charon image has `tar` and sees the key shares read-only). With `validatorClient.enabled: false`, mount the PVC
read-only in a short-lived pod on the same node and copy from that:

```sh
NODE=$(kubectl get pod my-dv-pod-0 -n dv-pod -o jsonpath='{.spec.nodeName}')
kubectl run charon-data-backup -n dv-pod --restart=Never --image=busybox:1.37.0 --overrides='{
  "spec": {"nodeName": "'"$NODE"'", "securityContext": {"runAsUser": 1000, "runAsNonRoot": true},
    "containers": [{"name": "backup", "image": "busybox:1.37.0", "command": ["sleep", "600"],
      "securityContext": {"allowPrivilegeEscalation": false, "capabilities": {"drop": ["ALL"]}},
      "volumeMounts": [{"name": "data", "mountPath": "/charon-data", "readOnly": true}]}],
    "volumes": [{"name": "data", "persistentVolumeClaim": {"claimName": "charon-data-my-dv-pod-0", "readOnly": true}}]}}'
kubectl wait -n dv-pod --for=condition=Ready pod/charon-data-backup
kubectl cp dv-pod/charon-data-backup:/charon-data ./my-dv-pod-charon-data
kubectl delete pod -n dv-pod charon-data-backup
```

Also keep the ENR Secret (`kubectl get secret <name> -o yaml`). The PVCs and the ENR Secret survive
`helm uninstall`; delete them explicitly only once you no longer need this node's keys.

## Direct peer connections

Peers connect via Obol relays by default. To accept direct connections from outside the cluster, enable
`p2pService` (LoadBalancer or NodePort, see `values.yaml`) and advertise the address with `charon.p2pExternalIp` or
`charon.p2pExternalHostname`. QUIC: set `charon.p2pUdpAddress: 0.0.0.0:3610` and `charon.featureSetEnable: quic`
(alpha in charon v1.11). With `networkPolicy.enabled`, egress to peers and relays on 3610 TCP/UDP is allowed
(`networkPolicy.p2p`).

## Add Obol's Helm Charts Repo

```sh
helm repo add obol https://obolnetwork.github.io/helm-charts
helm repo update
```
_See [helm repo](https://helm.sh/docs/helm/helm_repo/) for command documentation._

## Install the chart
Install a distributed validator pod:
```sh
helm upgrade --install my-dv-pod obol/dv-pod \
  --set network=<mainnet|hoodi|sepolia> \
  --set='charon.beaconNodeEndpoints[0]=<BEACON_NODE_ENDPOINT>' \
  --set='charon.operatorAddress=<YOUR_OPERATOR_ADDRESS>'
```

`charon.beaconNodeEndpoints` must point at a synced consensus client for `network`. Left empty, it defaults to the
[Obol Stack](https://obol.org/stack)'s node for `network` (`http://ethereum-beacon.ethereum-<network>.svc.cluster.local:5052`);
outside the Stack, always set it.

## Validator Client

The dv-pod chart includes an integrated validator client that runs alongside Charon in the same pod. The validator client is automatically configured to connect to Charon's validator API.

### Supported Validator Clients

You can choose from the following validator clients using the `validatorClient.type` parameter:
- `lighthouse` (default)
- `teku`
- `nimbus`
- `lodestar`
- `prysm`

### Configuration Example

Changing VC with a values.yaml file:

```yaml
validatorClient:
  enabled: true
  type: lighthouse
  config:
    graffiti: "My DV Pod"
```

Fee recipients, gas limit and builders aren't validator client flags: they come from the cluster's proposer config
(below).

With a `helm install` command for pre-existing artifacts.

```sh
helm install my-dv-pod obol/dv-pod \
  --set mode=lock \
  --set configMaps.clusterLock=cluster-lock \
  --set validatorClient.keystores.secretName=validator-keys \
  --set validatorClient.type=prysm
```

> [!NOTE]
> By choosing the Prysm VC you accept their [Terms of Use](https://github.com/OffchainLabs/prysm/blob/develop/TERMS_OF_SERVICE.md); the chart passes `--accept-terms-of-use`.

### Validator Keystores

The chart supports two methods for providing validator keystores:

#### Option 1: Pre-existing Keystores (Recommended for Production)

If you have existing keystores, create a Kubernetes secret and reference it:

```sh
# Create secret with your keystores
kubectl create secret generic validator-keys \
  --from-file=keystore-0.json \
  --from-file=keystore-0.txt \
  --from-file=keystore-1.json \
  --from-file=keystore-1.txt

# Deploy the chart with the keystore secret
helm install my-dv-pod obol/dv-pod \
  --set mode=lock \
  --set validatorClient.keystores.secretName=validator-keys \
  --set configMaps.clusterLock=my-cluster-lock
```

#### Option 2: DKG-Generated Keystores (Automatic)

When running DKG through the chart, keystores are automatically generated and imported to the validator client.

Either way, the `vc-files` container lays the key shares out the way the validator client reads them
(`charon alpha validator keys`), from the Secret if it holds keystores, else from `/charon-data/validator_keys`, and
the validator client copies them into `/validator-data` on start:

- **Lighthouse**: `validators/<pubkey>/voting-keystore.json`, passwords in `secrets/`, `validators/validator_definitions.yml`
- **Lodestar**: `keystores/<pubkey>/voting-keystore.json`, passwords in `secrets/`
- **Teku**: keystores and passwords in `keystores/`
- **Prysm**: a wallet in `prysm-wallet/`, with its password file inside (no import step)
- **Nimbus**: `validators/<pubkey>/keystore.json`, passwords in `secrets/`

### Proposer config and the validator client

From the Gloas fork, charon and every validator client of the cluster take the fee recipients, gas limit and
builders from the cluster's proposer config, `/charon-data/vc-config/proposer-config.json`. No validator client
reads it directly, so the chart does what [CDVN](https://github.com/ObolNetwork/charon-distributed-validator-node)
does:

1. `charon run` writes the file on its first start if it's absent (unsigned revision 0, from the cluster lock and
   the `charon.proposerConfig` seeds), once it reaches the beacon node. `charon dkg` writes a signed one.
2. The `vc-files` container (charon image) waits for it, then runs `charon alpha validator keys <client>` and
   `charon alpha validator config <client>` into a per-pod volume. With `charon.builderApi` it passes
   `--builder-api`, so the validator client keeps requesting builder blocks before the fork, when the proposer
   config has no builders.
3. The validator client imports those files into `/validator-data` (keeping its slashing protection DB) and starts
   with the lines of `vc-flags.txt` appended to its command. If writing the files fails, a validator client that
   imported before starts with that import; one that never did stops with an error.

**A proposer config change reaches the validator client only when the pod restarts.** Charon reloads the file at
once, but the validator client keeps the settings it started with. After every operator ran
`charon alpha proposer edit` (or after `charon alpha proposer fetch`), restart the pod, which writes the files
again and restarts the validator client:

```sh
kubectl exec my-dv-pod-0 -n dv-pod -c dv-pod -- charon alpha proposer   # shows the revision charon uses
kubectl delete pod my-dv-pod-0 -n dv-pod                                # re-renders the VC settings on start
kubectl logs my-dv-pod-0 -n dv-pod -c vc-files
```

The charon container sets `CHARON_LOCK_FILE`, `CHARON_PRIVATE_KEY_FILE` and `CHARON_PROPOSER_CONFIG_FILE`, so
`charon alpha proposer ...` run with `kubectl exec -c dv-pod` uses this node's files without extra flags (`edit`
reaches the other operators through the relays, beside the running charon). A proposer config edit needs every
node of the cluster on charon v2.0.0-rc7 or newer.

**Lodestar and trusted payments:** with a builder maximum execution payment above 0 in the proposer config,
Lodestar refuses to start unless it gets `--allowDangerousTrustedPayments`. Charon adds that flag to Lodestar's
`vc-flags.txt` exactly then, so the chart needs no setting for it. It lets bids count execution layer payments
the builder promises but the protocol doesn't enforce, up to the limit the cluster agreed on.

## Namespace Requirements

### ENR Secret Management

The ENR (Ethereum Node Record) secret **MUST** be created in the same namespace as the Helm release. The chart's ENR job will only check for existing secrets within its own namespace (`.Release.Namespace`).

**Common Pitfall**: Creating the ENR secret in a different namespace (e.g., `dv-pod`) and then installing the chart in another namespace (e.g., `default`) will result in the ENR job generating a new ENR for the release instead of using yours.

**Best Practice**: Always ensure your secrets and Helm release are in the same namespace:

```bash
# Wrong approach - secret and chart in different namespaces
kubectl create secret generic charon-enr-private-key -n dv-pod --from-literal=...
helm install my-dv-pod obol/dv-pod  # Installs in default namespace - ENR will be regenerated!

# Correct approach - both in same namespace
kubectl create secret generic charon-enr-private-key -n dv-pod --from-literal=...
helm install my-dv-pod obol/dv-pod -n dv-pod  # Both in dv-pod namespace
```

## Advanced Usage

### Use an External Validator Client

While the dv-pod chart includes an integrated validator client, you may want to use an external validator client instead. To do this:

1. Disable the integrated validator client:
```yaml
validatorClient:
  enabled: false
```

2. Configure your external validator client to connect to the Charon node's validator API endpoint:
```
--beacon-node-api-endpoint="http://<RELEASE_NAME>.<NAMESPACE>.svc.cluster.local:3600"
```

For example, if you installed the chart as `my-dv-pod` in namespace `dv-pod`:
```
--beacon-node-api-endpoint="http://my-dv-pod.dv-pod.svc.cluster.local:3600"
```

Note: The Charon validator API on port 3600 provides the same interface as a beacon node API, allowing standard validator clients to connect without modification.

From the Gloas fork the external validator client also needs the cluster's proposer config in its own format: run
`charon alpha validator config <client>` (and `charon alpha validator keys <client>` for its keys) against this
node's `/charon-data/vc-config/proposer-config.json` and key shares, pass its files and `vc-flags.txt` to the
client, and repeat after every proposer config change. The chart doesn't render them without its own validator
client.

### Handling Large Cluster-Lock Files (>1MB)

If your `cluster-lock.json` file is larger than 1MB, you may encounter errors when creating the ConfigMap:

```sh
error validating data: ValidationError(ConfigMap.data.cluster-lock.json): invalid type for io.k8s.api.core.v1.ConfigMap.data: got "array", expected "string"
```

In this case, provide the lock hash instead:

1. Extract the lock_hash from your cluster-lock.json:
   ```sh
   LOCK_HASH=$(jq -r '.lock_hash' cluster-lock.json)
   echo $LOCK_HASH
   ```

2. Install the chart with the lockHash value:
   ```sh
   helm install my-dv-pod obol/dv-pod \
     --set mode=lockHash \
     --set charon.lockHash=$LOCK_HASH \
     --set validatorClient.keystores.secretName=validator-keys
   ```

The DKG sidecar will use the lock hash to fetch the full cluster lock from the Obol API.

## Uninstall the Chart
To uninstall and delete the `dv-pod` release:
```sh
helm uninstall dv-pod -n dv-pod
```
The command removes the Kubernetes components associated with the chart and deletes the release. The PVCs
(`charon-data-*`, `validator-data-*`), the ENR Secret and the `<fullname>-enr` ConfigMap are kept on purpose; see
[Backing up charon-data](#backing-up-charon-data) before deleting them.

## Full Chart Values Reference

## Values

| Key | Type | Default | Description |
|-----|------|---------|-------------|
| affinity | object | `{}` | Affinity for pod assignment # ref: https://kubernetes.io/docs/concepts/configuration/assign-pod-node/#affinity-and-anti-affinity # # Example: # affinity: #   podAntiAffinity: #     requiredDuringSchedulingIgnoredDuringExecution: #     - labelSelector: #         matchExpressions: #         - key: app.kubernetes.io/name #           operator: In #           values: #           - charon #       topologyKey: kubernetes.io/hostname # |
| centralMonitoring | object | `{"enabled":false,"existingSecret":"","existingSecretKey":"token","promEndpoint":"https://vm.monitoring.gcp.obol.tech/write","resources":{"limits":{"memory":"512Mi"},"requests":{"cpu":"50m","memory":"128Mi"}},"token":""}` | Central Monitoring |
| centralMonitoring.enabled | bool | `false` | Specifies whether central monitoring should be enabled |
| centralMonitoring.existingSecret | string | `""` | Name of an existing Secret holding the token; takes precedence over `token`. Create it from a file so the token never passes through a Helm value or a shell argument: kubectl create secret generic obol-monitoring -n <namespace> --from-file=token=<file> Prometheus re-reads the token on every write, so rotating it in the Secret needs no restart. |
| centralMonitoring.existingSecretKey | string | `"token"` | Key in `existingSecret` that holds the token |
| centralMonitoring.promEndpoint | string | `"https://vm.monitoring.gcp.obol.tech/write"` | https endpoint to obol central prometheus |
| centralMonitoring.resources | object | `{"limits":{"memory":"512Mi"},"requests":{"cpu":"50m","memory":"128Mi"}}` | Resources for the Prometheus that forwards metrics to central monitoring. It scrapes only this pod (charon and the validator client) and keeps no long-term data. |
| centralMonitoring.token | string | `""` | The authentication token to the central prometheus. Prefer `existingSecret`: a token set here is stored in the Helm release and printed by `helm get values`. |
| charon.beaconNodeEndpoints | list | `[]` | Beacon node endpoints (your own synced consensus client's beacon API). Empty means the Obol Stack's node for `network`: http://ethereum-beacon.ethereum-<network>.svc.cluster.local:5052, which is what `obol network install ethereum --network <network>` creates (its first deployment's id is the network name). Set this outside the Stack, or for a Stack deployment with another id (`obol network list`). All beacon nodes specified here will be called for every charon request, if you want to leverage fallback behaviour place secondary beacon nodes in charon.fallbackBeaconNodeEndpoints[] |
| charon.beaconNodeHeaders | string | `""` | Beacon node authentication headers WARNING: These headers will be sent to ALL beacon nodes, which could leak credentials Format: "Authorization=Basic <base64_encoded_credentials>" To generate: echo -n "username:password" | base64 Example: "Authorization=Basic am9objpkb2U=" |
| charon.beaconNodeHeadersSecretKey | string | `"headers"` | Optional: Key within the charon.beaconNodeHeaders secret to read from |
| charon.beaconNodeHeadersSecretName | string | `""` | Optional: Name of the secret containing beacon node headers Use this for secure credential storage instead of beaconNodeHeaders The secret should contain a key specified by charon.beaconNodeHeadersSecretKey |
| charon.builderApi | bool | `true` | Enables the builder api (MEV) for validator proposals. The Builder API must also be enabled on your beacon node client(s). The Beacon node must either be connected to a mev sidecar or a mev relay to access the builder network. More documentation about MEV can be found [here](https://docs.obol.org/advanced-and-troubleshooting/advanced/enable-mev). Before the Gloas fork the proposer config holds no builders, so this also enables builder proposals on the validator client (`charon alpha validator config --builder-api`). From the fork the proposer config's builders apply instead (see `charon.proposerConfig`). Accepts a boolean; the strings "true"/"false" from older values files are still understood. |
| charon.directConnectionEnabled | bool | `true` | If enabled, it will set p2pExternalHostname value to the pod name and enable direct connection between cluster nodes. This is useful for deployments where pods can directly communicate with each other. Accepts a boolean; the strings "true"/"false" from older values files are still understood. |
| charon.dkgSidecar | object | `{"apiEndpoint":"https://api.obol.tech","enabled":true,"image":{"pullPolicy":"IfNotPresent","repository":"obolnetwork/charon-dkg-sidecar","tag":"193391e@sha256:6dcb9af3701e58c1902401f9f6562bd64e412e12d32d9448944f42275fc82e59"},"initialRetryDelaySeconds":10,"maxRetryDelaySeconds":300,"pageLimit":10,"resources":{"limits":{"cpu":"200m","memory":"256Mi"},"requests":{"cpu":"50m","memory":"128Mi"}},"retryDelayFactor":2,"retryDelaySeconds":10,"serviceAccount":{"create":true},"targetConfigHash":""}` | DKG sidecar init container (obolnetwork/charon-dkg-sidecar). It prepares participation according to `mode`: exits at once if /charon-data/cluster-lock.json exists (or is mounted from `configMaps.clusterLock`), fetches the lock for `charon.lockHash`, or obtains a fully signed cluster definition (Launchpad polling by operator address, or `dkg.definition`). With `dkg.runner: charon` the DKG itself then runs in the `charon-dkg` init container. It also writes progress to the "<fullname>-dkg-status" ConfigMap (`dkg.status.enabled`). Disable it only to bring your own cluster-lock and key shares (`mode: lock`). |
| charon.dkgSidecar.apiEndpoint | string | `"https://api.obol.tech"` | API endpoint for the Obol network to fetch cluster definitions |
| charon.dkgSidecar.image.repository | string | `"obolnetwork/charon-dkg-sidecar"` | Image repository for the DKG sidecar |
| charon.dkgSidecar.image.tag | string | `"193391e@sha256:6dcb9af3701e58c1902401f9f6562bd64e412e12d32d9448944f42275fc82e59"` | DKG sidecar image tag. 193391e is v1.1.0 (DKG_RUNNER/DEFINITION_SOURCE/status reporting) plus charon v1.11.2 and node 22.23.4 (eMudhra CA fix), pinned by digest. |
| charon.dkgSidecar.initialRetryDelaySeconds | int | `10` | Initial delay in seconds before the first retry of a polling cycle. |
| charon.dkgSidecar.maxRetryDelaySeconds | int | `300` | Maximum delay in seconds for exponential backoff between polling cycles. |
| charon.dkgSidecar.pageLimit | int | `10` | Page limit for API calls when fetching cluster definitions |
| charon.dkgSidecar.resources | object | `{"limits":{"cpu":"200m","memory":"256Mi"},"requests":{"cpu":"50m","memory":"128Mi"}}` | Resources for the cluster poller init container |
| charon.dkgSidecar.retryDelayFactor | int | `2` | Factor by which the retry delay increases after each polling cycle (e.g., 2 for doubling). |
| charon.dkgSidecar.retryDelaySeconds | int | `10` | Delay in seconds between polling retries |
| charon.dkgSidecar.serviceAccount | object | `{"create":true}` | Service account settings for test pods |
| charon.dkgSidecar.targetConfigHash | string | `""` | Launchpad mode only: join just this cluster definition (optional). Must be a valid 32-byte hex hash with 0x prefix (66 characters total). Example: "0x7f0fd29abb11674b4e61000de26bff3600237aab0402427bd1409756665c2115" |
| charon.enr.existingSecret | object | `{"name":"","privateKeyDataKey":"charon-enr-private-key","publicKeyDataKey":"enr"}` | Point to an existing Kubernetes secret that holds the ENR private key. The ENR job never overwrites it; it only adds a missing public `enr` field. NOTE: If not set, see `secrets` above for how the secret name is chosen. |
| charon.enr.existingSecret.privateKeyDataKey | string | `"charon-enr-private-key"` | Key in the secret's 'data' field holding the private key hex string |
| charon.enr.existingSecret.publicKeyDataKey | string | `"enr"` | Key in the secret's 'data' field holding the public ENR string |
| charon.enr.generate | object | `{"annotations":{},"enabled":true,"kubectlImage":{"pullPolicy":"IfNotPresent","repository":"bitnamisecure/kubectl","tag":"latest@sha256:8919c149c2e3d6860e0143c117900e64d71395172aaef0e01e604bb98c8e7ce0"},"nodeSelector":{},"resources":{"limits":{"memory":"256Mi"},"requests":{"cpu":"10m","memory":"32Mi"}}}` | Enable automatic generation of an ENR private key. Only used if 'privateKey' and 'existingSecret.name' are not provided. The generated key will be stored in a secret with data keys 'charon-enr-private-key' and 'enr'. |
| charon.enr.generate.annotations | object | `{}` | Annotations to add to the ENR generation job |
| charon.enr.generate.kubectlImage | object | `{"pullPolicy":"IfNotPresent","repository":"bitnamisecure/kubectl","tag":"latest@sha256:8919c149c2e3d6860e0143c117900e64d71395172aaef0e01e604bb98c8e7ce0"}` | Image to use for kubectl operations within the ENR generation job This image must contain a compatible kubectl binary and a POSIX shell. bitnamisecure only publishes `latest`, so it is pinned by digest (kubectl 1.37.2, built 2026-11-11). |
| charon.enr.generate.nodeSelector | object | `{}` | Node selector for the ENR generation job The job generates the key with the main charon image (`image`). |
| charon.enr.generate.resources | object | `{"limits":{"memory":"256Mi"},"requests":{"cpu":"10m","memory":"32Mi"}}` | Resources for each container of the ENR generation job (it runs once, briefly, at install) |
| charon.enr.privateKey | string | `""` | Provide the ENR private key directly (hex format, e.g., 0x...). The ENR job uses it to create the ENR secret (passed via a short-lived hook Secret, not the Job spec). Ignored if the ENR secret already exists, so an existing identity is never overwritten. Prefer 'existingSecret': values are stored in the Helm release. |
| charon.enrJob.enabled | bool | `true` | Enable or disable the Kubernetes Job that generates/manages the ENR. Note: This is typically not needed as the job automatically detects existing secrets. The job will check if the ENR secret already exists and skip generation if found. Only set to false for advanced use cases where you need to completely disable the job. |
| charon.executionClientRpcEndpoint | string | `""` | Optional: Execution client RPC endpoint URL (e.g., your Ethereum execution client) Note: Charon currently only supports a single execution endpoint This is only needed if an operator in the cluster uses a smart contract wallet for an operator signature. If that does not apply to this cluster, this field can be left unset. |
| charon.fallbackBeaconNodeEndpoints | list | `[]` | Fallback beacon node endpoints (optional) These will be used if the primary beaconNodeEndpoints are unavailable. If empty and publicnodeFallback is true, the publicnode.com beacon API for `network` is used. |
| charon.featureSet | string | `"stable"` | Minimum feature set to enable by default: alpha, beta, or stable. Warning: modify at own risk. (default "stable") |
| charon.featureSetDisable | string | `""` | Comma-separated list of features to disable, overriding the default minimum feature set. |
| charon.featureSetEnable | string | `""` | Comma-separated list of features to enable, overriding the default minimum feature set. |
| charon.fetchFeeRecipientUpdates | bool | `true` | Enables polling the Obol API for signed fee recipient update messages that override the currently configured fee recipient. |
| charon.lockFile | string | `"/charon-data/cluster-lock.json"` | The path on the pod to the cluster lock file that definesthe distributed validator cluster. (default "/charon-data/cluster-lock.json") |
| charon.lockHash | string | `""` | Cluster lock hash for large cluster-lock files (>1MB); used by `mode: lockHash`. The DKG sidecar fetches the full cluster-lock from the Obol API using this hash Extract the hash from a cluster-lock.json using: `jq -r '.lock_hash' cluster-lock.json` Alternative to providing the full cluster-lock.json file via the configMaps.clusterLock value |
| charon.logFormat | string | `"json"` | Log format; console, logfmt or json (default "json") |
| charon.logLevel | string | `"info"` | Log level; debug, info, warn or error (default "info") |
| charon.lokiAddresses | string | `""` | Enables sending of logfmt structured logs to these Loki log aggregation server addresses. This is in addition to normal stderr logs. |
| charon.lokiService | string | `""` | Service label sent with logs to Loki. |
| charon.monitoringAddress | string | `"0.0.0.0:3620"` | Listening address (ip and port) for the monitoring API (prometheus, pprof). (default "127.0.0.1:3620") |
| charon.nickname | string | `""` | The nickname this Charon appears as in monitoring and its peer's logs. Maximum 32 characters. |
| charon.noVerify | bool | `false` | Disables cluster definition and lock file verification. |
| charon.operatorAddress | string | `""` | The Ethereum address of this operator (the wallet that signs the Launchpad invite). Required in `mode: launchpad` (and `mode: auto` without a lock or definition); not needed for `definition`, `lock` or `lockHash`. |
| charon.p2pAllowlist | string | `""` | Comma-separated list of CIDR subnets for allowing only certain peer connections. Example: 192.168.0.0/16 would permit connections to peers on your local network only. The default is to accept all connections. |
| charon.p2pDenylist | string | `""` | Comma-separated list of CIDR subnets for disallowing certain peer connections. Example: 192.168.0.0/16 would disallow connections to peers on your local network. The default is to accept all connections. |
| charon.p2pDisableReuseport | string | `""` | Disables TCP port reuse for outgoing libp2p connections. |
| charon.p2pExternalHostname | string | `""` | The DNS hostname advertised by libp2p. This may be used to advertise an external DNS. |
| charon.p2pExternalIp | string | `""` | The IP address advertised by libp2p. This may be used to advertise an external IP. |
| charon.p2pRelays | string | `""` | Comma-separated list of libp2p relay URLs or multiaddrs. Default list is provided by libp2p and may change over time |
| charon.p2pTcpAddress | string | `"0.0.0.0:3610"` | Comma-separated list of listening TCP addresses (ip and port) for libP2P traffic. Empty default doesn't bind to local port therefore only supports outgoing connections. |
| charon.p2pUdpAddress | string | `""` | Comma-separated list of listening UDP addresses (ip and port) for libp2p QUIC traffic, e.g. "0.0.0.0:3610". Empty (default) disables UDP. QUIC is an alpha feature: also set `featureSetEnable: quic`. Adds a `p2p-udp` container port (and a UDP port on `p2pService`) on the parsed port. |
| charon.privateKeyFile | string | `"/data/charon-enr-private-key"` | Path within the Charon container where the ENR private key file will be mounted. |
| charon.proposerConfig | object | `{"builderBoostFactor":null,"builderMaxExecutionPayment":null,"builderMinBid":null,"builderUrls":[],"gasLimit":null}` | Seeds for the cluster's proposer config (fee recipients, gas limit and builders the validator client uses from the Gloas fork onwards), passed to `charon run` as its `--proposer-config-*` flags. Unset (the default), charon's defaults apply: gas limit 200000000, no builders, boost factor 100. They only seed revision 0, the unsigned file charon writes when it starts without one, for a cluster lock older than v1.12 (a v1.12+ lock carries its own gas limit and builders, and its DKG writes a signed file). Once the cluster agrees on a revision with `charon alpha proposer edit`, they are ignored. They MUST be identical on every node of the cluster. The file lives at /charon-data/vc-config/proposer-config.json; the vc-files container turns it into the validator client's settings each time the pod starts. |
| charon.proposerConfig.builderBoostFactor | int | `nil` | Percentage applied to builder bids against the local payload (`--proposer-config-builder-boost-factor`). Needs builderUrls. Null: 100. |
| charon.proposerConfig.builderMaxExecutionPayment | int | `nil` | Maximum execution layer payment in gwei counted when valuing a builder bid (`--proposer-config-builder-max-execution-payment`). Needs builderUrls. Null: 0, trustless bids only, which counts none of a relay's payment: relays bid trusted payments. "18446744073709551615" (quoted: Helm can't hold it as a number) is uncapped. Above 0, Lodestar gets `--allowDangerousTrustedPayments` (written to its vc-flags.txt by charon). |
| charon.proposerConfig.builderMinBid | int | `nil` | Minimum builder bid in gwei (`--proposer-config-builder-min-bid`). Needs builderUrls. Null: 0. |
| charon.proposerConfig.builderUrls | list | `[]` | Builder API URLs to request execution payload bids from directly (`--proposer-config-builder-urls`), at most 32. |
| charon.proposerConfig.gasLimit | int | `nil` | Preferred target gas limit (`--proposer-config-gas-limit`). Null: charon's default, 200000000. |
| charon.publicnodeFallback | bool | `true` | When fallbackBeaconNodeEndpoints is empty, fall back to the public publicnode.com beacon API matching `network`. Set to false to run with no fallback beacon node. |
| charon.validatorApiAddress | string | `"0.0.0.0:3600"` | Listening address (ip and port) for validator-facing traffic proxying the beacon-node API. (default "127.0.0.1:3600") |
| clusterThreshold | string | `""` | Maximum number of pods that can be unavailable for cluster threshold Used in pod disruption budget when minAvailable is not specified |
| configMaps | object | `{"clusterLock":""}` | Kubernetes configMaps names for non-sensitive configuration data. |
| configMaps.clusterLock | string | `""` | Name of the ConfigMap containing the cluster-lock.json file (`mode: lock`). Set this to the name of an existing ConfigMap to skip the DKG process. Example: kubectl create configmap cluster-lock --from-file=.charon/cluster-lock.json Then set: clusterLock: "cluster-lock" If not set or if the ConfigMap doesn't exist, the DKG process will run. NOTE: For large cluster-lock files (>1MB), use charon.lockHash instead clusterLock: "cluster-lock" |
| containerSecurityContext | object | See `values.yaml` | The security context for the charon container. Charon has an empty tmpfs mounted over /charon-data/validator_keys to hide the key shares; keep it non-root and without CAP_SYS_ADMIN so it can't unmount it. |
| dkg | object | `{"definition":{"configHash":"","configMap":"","configMapKey":"cluster-definition.json","url":""},"extraArgs":[],"publish":true,"resources":{"limits":{"cpu":"1000m","memory":"1Gi"},"requests":{"cpu":"100m","memory":"256Mi"}},"retryDelaySeconds":10,"runner":"charon","status":{"enabled":true},"timeout":""}` | DKG (distributed key generation) settings. See `mode` for how the cluster definition is found. |
| dkg.definition | object | `{"configHash":"","configMap":"","configMapKey":"cluster-definition.json","url":""}` | Cluster definition for `mode: definition` (or `mode: auto`). Set exactly one source. |
| dkg.definition.configMap | string | `""` | Name of a ConfigMap in the release namespace holding the cluster-definition.json. Example: kubectl create configmap cluster-definition --from-file=cluster-definition.json |
| dkg.definition.configMapKey | string | `"cluster-definition.json"` | Key within `dkg.definition.configMap` holding the definition. |
| dkg.definition.url | string | `""` | HTTPS URL serving the cluster-definition.json. |
| dkg.extraArgs | list | `[]` | Extra arguments for `charon dkg`. Runner `charon` only. |
| dkg.resources | object | `{"limits":{"cpu":"1000m","memory":"1Gi"},"requests":{"cpu":"100m","memory":"256Mi"}}` | Resources for the `charon-dkg` init container. |
| dkg.retryDelaySeconds | int | `10` | Seconds to wait between `charon dkg` attempts while peers come online. Runner `charon` only. |
| dkg.runner | string | `"charon"` | Who runs `charon dkg`: - `charon` (default): the sidecar only fetches/validates the definition and exits; a `charon-dkg` init   container then runs `charon dkg` with this chart's charon `image`, so the DKG always uses the same   charon version as the node. A `dkg-report` init container records the result. - `sidecar`: legacy; the sidecar runs the charon binary bundled in its own image. |
| dkg.status.enabled | bool | `true` | Have the sidecar publish DKG progress to the ConfigMap "<fullname>-dkg-status" (keys: phase, message, updatedAt, enr, operatorAddress, definitionSource, configHash, clusterName, signatures, lockHash, numValidators, sidecarVersion), so agents can watch it without reading Secrets or logs. Creates a Role allowing only get/patch on that ConfigMap; the service account token is mounted only into the sidecar containers. Needs `serviceAccount.enabled` and `rbac.enabled`. In `mode: enr` no sidecar runs: the chart itself writes phase `WaitingForDefinition` (only this setting is needed). |
| dkg.timeout | string | `""` | Timeout for one `charon dkg` attempt, e.g. "5m" (empty: charon default, 2m). Runner `charon` only. |
| fullnameOverride | string | `""` | Provide a name to substitute for the full names of resources |
| global | object | `{"annotations":{}}` | Global configuration that can be referenced across the chart Used for test configurations and shared settings |
| global.annotations | object | `{}` | Global annotations applied to resources |
| image | object | `{"pullPolicy":"IfNotPresent","repository":"obolnetwork/charon","tag":""}` | Charon image repository, pull policy, and tag version |
| image.tag | string | `""` | Charon image tag. Empty picks the chart's pin, v2.0.0, on every network. Every node must run charon v2 before mainnet's Gloas fork (epoch 505600, 2027-01-26 14:40:23 UTC); hoodi and sepolia have already forked. A v1 tag fails the render. |
| imagePullSecrets | list | `[]` | Credentials to fetch images from private registry # ref: https://kubernetes.io/docs/tasks/configure-pod-container/pull-image-private-registry/ |
| initContainerResources | object | `{"limits":{"memory":"128Mi"},"requests":{"cpu":"10m","memory":"16Mi"}}` | Resources for the busybox init container that prepares the validator data directory (`prepare-validator-data`). |
| livenessProbe | object | `{"enabled":false,"httpGet":{"path":"/livez","port":3620},"initialDelaySeconds":10,"periodSeconds":5}` | Configure liveness probes # ref: https://kubernetes.io/docs/tasks/configure-pod-container/configure-liveness-readiness-startup-probes/ |
| livenessProbe.httpGet.port | int | `3620` | Port for liveness probe HTTP checks |
| mode | string | `"auto"` | How this node joins its distributed validator cluster: - `auto` (default): infer from the values set, as charts < 0.22 did:   `configMaps.clusterLock` -> lock, `charon.lockHash` -> lockHash, any `dkg.definition.*` -> definition,   otherwise launchpad. - `launchpad`: Launchpad invite. The DKG sidecar polls the Obol API for a definition containing this   node's ENR under `charon.operatorAddress` (required), waits for every operator to sign, then runs the DKG. - `definition`: direct route. The cluster definition (from `charon create dkg`) is given by exactly one of   `dkg.definition.configHash`, `.url` or `.configMap`. No operator address needed; this node's ENR must be   one of the definition's operators. - `lock`: import an existing cluster; `configMaps.clusterLock` is required. No DKG. - `lockHash`: like `lock` for large locks; `charon.lockHash` is required and the lock is fetched from the Obol API. - `enr`: identity only. The ENR job creates the ENR key Secret and publishes the ENR to the "<fullname>-enr"   ConfigMap; the StatefulSet is kept at 0 replicas (and no central-monitoring Prometheus runs), so nothing polls   the Obol API or runs a DKG, and the status ConfigMap reads `WaitingForDefinition`. Share the ENR, then upgrade to `definition` or `launchpad`: the same   ENR Secret is kept. Never set on a running validator: it stops charon and the validator client.   Only chosen explicitly; `auto` never infers it. |
| nameOverride | string | `""` | Provide a name in place of charon for `app:` labels |
| network | string | `"mainnet"` | Network name for the Ethereum network Supported values: mainnet, sepolia, hoodi The chainId is automatically derived from the network name |
| networkPolicy | object | `{"beaconNodes":{"enabled":true,"ipBlock":{},"namespaceSelector":{},"podSelector":{},"port":""},"customEgress":[],"customIngress":[],"enabled":false,"kubeApi":{"cidr":"0.0.0.0/0","enabled":true,"ports":[443,6443]},"monitoring":{"enabled":true,"extraFrom":[],"namespaceSelector":{},"podSelector":{}},"obolApi":{"cidr":"0.0.0.0/0","enabled":true,"except":[]},"p2p":{"allowInbound":false,"cidr":"0.0.0.0/0","enabled":true,"except":[],"ports":[3610]},"validatorClientNamespaceSelector":{},"validatorClientSelector":{}}` | NetworkPolicy configuration for pod network isolation |
| networkPolicy.beaconNodes | object | `{"enabled":true,"ipBlock":{},"namespaceSelector":{},"podSelector":{},"port":""}` | Beacon node configuration |
| networkPolicy.beaconNodes.enabled | bool | `true` | Enable egress to beacon nodes |
| networkPolicy.beaconNodes.ipBlock | object | `{}` | IP block for external beacon nodes |
| networkPolicy.beaconNodes.namespaceSelector | object | `{}` | Namespace selector for beacon nodes |
| networkPolicy.beaconNodes.podSelector | object | `{}` | Pod selector for beacon nodes |
| networkPolicy.beaconNodes.port | string | `""` | Port for beacon node connections (leave empty for any port) |
| networkPolicy.customEgress | list | `[]` | Custom egress rules to add |
| networkPolicy.customIngress | list | `[]` | Custom ingress rules to add |
| networkPolicy.enabled | bool | `false` | Enable NetworkPolicy to restrict network traffic |
| networkPolicy.kubeApi | object | `{"cidr":"0.0.0.0/0","enabled":true,"ports":[443,6443]}` | Kubernetes API egress for the DKG sidecar's status ConfigMap (only rendered when dkg.status is active) |
| networkPolicy.kubeApi.cidr | string | `"0.0.0.0/0"` | CIDR of the API server endpoints |
| networkPolicy.kubeApi.ports | list | `[443,6443]` | API server ports (443 for the kubernetes Service, 6443 for typical endpoints) |
| networkPolicy.monitoring | object | `{"enabled":true,"extraFrom":[],"namespaceSelector":{},"podSelector":{}}` | Monitoring configuration |
| networkPolicy.monitoring.enabled | bool | `true` | Enable access from monitoring tools |
| networkPolicy.monitoring.extraFrom | list | `[]` | Additional NetworkPolicyPeers allowed to reach port 3620 (metrics, /readyz), e.g. an agent namespace. Only applied when podSelector or namespaceSelector is set (otherwise 3620 is open to all sources). Obol Stack Hermes: [{namespaceSelector: {matchLabels: {kubernetes.io/metadata.name: hermes-obol-agent}}}] |
| networkPolicy.monitoring.namespaceSelector | object | `{}` | Namespace selector for monitoring namespace |
| networkPolicy.monitoring.podSelector | object | `{}` | Pod selector for monitoring tools (e.g., Prometheus) |
| networkPolicy.obolApi | object | `{"cidr":"0.0.0.0/0","enabled":true,"except":[]}` | Obol API configuration |
| networkPolicy.obolApi.cidr | string | `"0.0.0.0/0"` | CIDR block for Obol API access |
| networkPolicy.obolApi.enabled | bool | `true` | Enable egress to Obol API for DKG |
| networkPolicy.obolApi.except | list | `[]` | IP ranges to exclude |
| networkPolicy.p2p | object | `{"allowInbound":false,"cidr":"0.0.0.0/0","enabled":true,"except":[],"ports":[3610]}` | Charon P2P traffic outside the cluster (peers and relays) |
| networkPolicy.p2p.allowInbound | bool | `false` | Also allow inbound peers from `cidr` (always on when p2pService is enabled) |
| networkPolicy.p2p.cidr | string | `"0.0.0.0/0"` | CIDR for external peers and relays |
| networkPolicy.p2p.enabled | bool | `true` | Allow egress to peers/relays on `ports` (TCP and UDP) |
| networkPolicy.p2p.except | list | `[]` | IP ranges to exclude |
| networkPolicy.p2p.ports | list | `[3610]` | Peer/relay libp2p ports |
| networkPolicy.validatorClientNamespaceSelector | object | `{}` | Namespace selector for validator client access |
| networkPolicy.validatorClientSelector | object | `{}` | Selector for validator client pods that can access the validator API |
| nodeSelector | object | `{}` | Node labels for pod assignment # ref: https://kubernetes.io/docs/user-guide/node-selection/ |
| p2pService | object | `{"annotations":{},"enabled":false,"externalTrafficPolicy":"Local","loadBalancerIP":"","loadBalancerSourceRanges":[],"nodePorts":{"tcp":null,"udp":null},"port":3610,"type":"LoadBalancer"}` | Optional Service exposing charon's libp2p port outside the cluster, so peers can connect directly instead of via relays. Disabled by default (relays work without it). With LoadBalancer, set `charon.p2pExternalIp` (or `p2pExternalHostname`) to the load balancer address. With NodePort, peers reach the node port, so charon must listen and advertise on that same port: e.g. `nodePorts.tcp: 31610`, `charon.p2pTcpAddress: 0.0.0.0:31610`, `service.ports.p2pTcp.targetPort: 31610`, and `charon.p2pExternalIp: <node public IP>`. UDP (QUIC) is added when `charon.p2pUdpAddress` is set. |
| p2pService.annotations | object | `{}` | Service annotations (e.g. cloud load balancer settings) |
| p2pService.externalTrafficPolicy | string | `"Local"` | Cluster or Local. Local preserves the peer's source IP and avoids a second hop. |
| p2pService.loadBalancerIP | string | `""` | loadBalancerIP for providers that support it |
| p2pService.loadBalancerSourceRanges | list | `[]` | Restrict which source ranges may reach a LoadBalancer |
| p2pService.nodePorts | object | `{"tcp":null,"udp":null}` | Fixed node ports when type is NodePort (null: allocated by Kubernetes) |
| p2pService.port | int | `3610` | Service port for libp2p TCP (and UDP) |
| p2pService.type | string | `"LoadBalancer"` | NodePort or LoadBalancer |
| persistence | object | `{"accessModes":["ReadWriteOnce"],"annotations":{},"enabled":true,"retentionPolicy":{"whenDeleted":"Retain","whenScaled":"Retain"},"size":"1Gi","validatorDataSize":"500Mi"}` | Persistence configuration for DKG artifacts and charon data |
| persistence.accessModes | list | `["ReadWriteOnce"]` | Access modes for the PVC. Must be a list. Default: ["ReadWriteOnce"]. |
| persistence.annotations | object | `{}` | Annotations for the PVC Example: annotations: {"volume.beta.kubernetes.io/storage-class": "fast"} |
| persistence.enabled | bool | `true` | Enable persistence using a PersistentVolumeClaim. |
| persistence.retentionPolicy | object | `{"whenDeleted":"Retain","whenScaled":"Retain"}` | StatefulSet persistentVolumeClaimRetentionPolicy. Retain keeps charon-data (cluster-lock, key shares) and validator-data (slashing protection) when the StatefulSet is deleted or scaled down (Kubernetes >= 1.27). Set to null to omit the field. |
| persistence.size | string | `"1Gi"` | Size of the PVC for charon-data. |
| persistence.validatorDataSize | string | `"500Mi"` | Size of the PVC for validator-data. Validator data includes slashing protection DB and other validator state. NOTE: Validator data ALWAYS uses persistent storage to prevent slashing, even if persistence.enabled is false for charon-data. |
| podAnnotations | object | `{"pod-security.kubernetes.io/audit":"baseline","pod-security.kubernetes.io/audit-version":"latest","pod-security.kubernetes.io/enforce":"baseline","pod-security.kubernetes.io/enforce-version":"latest","pod-security.kubernetes.io/warn":"baseline","pod-security.kubernetes.io/warn-version":"latest"}` | Pod annotations |
| podDisruptionBudget | object | `{"enabled":true,"minAvailable":""}` | Enable pod disruption budget # ref: https://kubernetes.io/docs/tasks/run-application/configure-pdb |
| priorityClassName | string | `""` | Used to assign priority to pods # ref: https://kubernetes.io/docs/concepts/configuration/pod-priority-preemption/ |
| rbac | object | `{"clusterRules":[],"enabled":true,"name":"","rules":[]}` | RBAC configuration. # ref: https://kubernetes.io/docs/reference/access-authn-authz/rbac/ |
| rbac.clusterRules | list | `[]` | ClusterRole rules for the pod's service account. None of the chart's containers call the Kubernetes API, so this is empty by default; the ClusterRole is only created when rules are set. |
| rbac.enabled | bool | `true` | Specifies whether RBAC resources are to be created |
| rbac.name | string | `""` | The name of the cluster role to use. If not set and create is true, a name is generated using the fullname template |
| rbac.rules | list | `[]` | Role rules for the pod's service account. Empty by default; the Role is only created when rules are set. |
| readinessProbe | object | `{"enabled":true,"failureThreshold":3,"httpGet":{"path":"/readyz","port":3620},"initialDelaySeconds":10,"periodSeconds":10,"timeoutSeconds":5}` | Readiness probe on charon's /readyz (beacon node synced, peers and validator client connected). Readiness only marks the pod Ready; Services publish not-ready addresses, so peers and an external VC can still connect while charon gets ready. There is deliberately no liveness probe by default: a node that is up but waiting for peers or a syncing beacon node must not be restarted. Init containers (DKG) run first. # ref: https://kubernetes.io/docs/tasks/configure-pod-container/configure-liveness-readiness-startup-probes/ |
| readinessProbe.httpGet.port | int | `3620` | Port for readiness probe HTTP checks |
| resources | object | `{"limits":{"cpu":"2000m","ephemeral-storage":"1Gi","memory":"4Gi"},"requests":{"cpu":"1000m","ephemeral-storage":"128Mi","memory":"2Gi"}}` | Pod resources limits and requests |
| secrets | object | `{"defaultEnrPrivateKey":"charon-enr-private-key"}` | Kubernetes secrets names. The ENR private key (this node's charon identity) lives in, in order of precedence: 1. `charon.enr.existingSecret.name`, if set; 2. on upgrade, the Secret this release's StatefulSet already mounts (an identity is never replaced); 3. `secrets.defaultEnrPrivateKey` ("charon-enr-private-key") if it exists in the namespace and no other    StatefulSet uses it (a pre-created Secret for importing a cluster, or an install from chart < 0.22); 4. otherwise a per-release Secret "<fullname>-enr-key" (e.g. "my-dv-pod-enr-key"), created by the ENR job. Two releases in one namespace therefore never share an identity. The public ENR is also published to the ConfigMap "<fullname>-enr" (key `enr`), so it can be read without access to Secrets. |
| secrets.defaultEnrPrivateKey | string | `"charon-enr-private-key"` | Legacy shared ENR secret name, adopted if it exists and is not used by another release. IMPORTANT: only the release namespace is checked. Set to "" to never adopt it. |
| securityContext | object | See `values.yaml` | The security context for pods fsGroup lets the non-root containers (uid 1000) write to volumes provisioned root-owned. Note: do not set runAsNonRoot here; the prepare-validator-data init container runs as root to set file permissions. |
| service | object | `{"clusterIP":"None","ports":{"monitoring":{"name":"monitoring","port":3620,"protocol":"TCP","targetPort":3620},"p2pTcp":{"name":"p2p-tcp","port":3610,"protocol":"TCP","targetPort":3610},"validatorApi":{"name":"validator-api","port":3600,"protocol":"TCP","targetPort":3600}},"publishNotReadyAddresses":true}` | Charon service ports |
| service.clusterIP | string | `"None"` | Headless service to create DNS for each statefulset instance |
| service.publishNotReadyAddresses | bool | `true` | Publish DNS records for pods that are not Ready yet. Peers resolve each other's <pod>.<fullname>.<namespace>.svc names during the DKG and before charon is ready. |
| serviceAccount | object | `{"annotations":{},"enabled":true,"name":"","nameTest":""}` | Service account # ref: https://kubernetes.io/docs/tasks/configure-pod-container/configure-service-account/ |
| serviceAccount.annotations | object | `{}` | Annotations to add to the service account |
| serviceAccount.enabled | bool | `true` | Specifies whether a service account should be created |
| serviceAccount.name | string | `""` | The name of the service account to use. If not set, a name is generated using the default template |
| serviceAccount.nameTest | string | `""` | The name of the service account to use for test pods. If not set, uses the main service account |
| serviceMonitor | object | `{"annotations":{},"enabled":false,"interval":"1m","labels":{},"namespace":"","path":"/metrics","relabelings":[],"scheme":"http","scrapeTimeout":"30s","tlsConfig":{}}` | Prometheus Service Monitor # ref: https://github.com/coreos/prometheus-operator |
| serviceMonitor.annotations | object | `{}` | Additional ServiceMonitor annotations |
| serviceMonitor.enabled | bool | `false` | If true, a ServiceMonitor CRD is created for a prometheus operator. https://github.com/coreos/prometheus-operator TODO: SWITCH BACK TO ON FOR PRODUCTION |
| serviceMonitor.interval | string | `"1m"` | ServiceMonitor scrape interval |
| serviceMonitor.labels | object | `{}` | Additional ServiceMonitor labels |
| serviceMonitor.namespace | string | `""` | Alternative namespace for ServiceMonitor |
| serviceMonitor.path | string | `"/metrics"` | Path to scrape |
| serviceMonitor.relabelings | list | `[]` | ServiceMonitor relabelings |
| serviceMonitor.scheme | string | `"http"` | ServiceMonitor scheme |
| serviceMonitor.scrapeTimeout | string | `"30s"` | ServiceMonitor scrape timeout |
| serviceMonitor.tlsConfig | object | `{}` | ServiceMonitor TLS configuration |
| statusReaders | list | `[]` | Grant read access to this release's public ConfigMaps ("<fullname>-dkg-status" and "<fullname>-enr") to service accounts outside the release, e.g. an agent watching DKG progress. Renders a Role with get/watch restricted to those two names (no list: Kubernetes can't restrict list by name, so readers fetch them by name) and a RoleBinding. Never grants access to Secrets. Obol Stack (Hermes agent): [{namespace: hermes-obol-agent, serviceAccount: hermes}] |
| tests | object | `{"dkgSidecar":{"enabled":true,"hostNetwork":false,"mockApi":{"image":{"pullPolicy":"Always"},"port":3001},"operatorAddress":"0x3D1f0598943239806A251899016EAf4920d4726d","serviceAccount":{"create":true},"targetConfigHash":"0x7f0fd29abb11674b4e61000de26bff3600237aab0402427bd1409756665c2115"},"validatorKeystore":{"enabled":false,"mockKeystoreCount":2,"validatorClientType":"lodestar"}}` | Configuration for running Helm tests. These values are typically only used when `helm test` is run. |
| tests.dkgSidecar | object | `{"enabled":true,"hostNetwork":false,"mockApi":{"image":{"pullPolicy":"Always"},"port":3001},"operatorAddress":"0x3D1f0598943239806A251899016EAf4920d4726d","serviceAccount":{"create":true},"targetConfigHash":"0x7f0fd29abb11674b4e61000de26bff3600237aab0402427bd1409756665c2115"}` | The operator address to use for DKG sidecar tests. This should be a valid Ethereum address (0x...). |
| tests.dkgSidecar.hostNetwork | bool | `false` | Host network setting for dkgSidecar test pods |
| tests.dkgSidecar.serviceAccount | object | `{"create":true}` | Service account settings for test pods |
| tests.dkgSidecar.targetConfigHash | string | `"0x7f0fd29abb11674b4e61000de26bff3600237aab0402427bd1409756665c2115"` | Target config hash for testing (optional) When set, enables test-target-config-hash-set.yaml test and passes hash to DKG sidecar tests |
| tests.validatorKeystore | object | `{"enabled":false,"mockKeystoreCount":2,"validatorClientType":"lodestar"}` | Validator keystore configuration test |
| tests.validatorKeystore.enabled | bool | `false` | Enable validator keystore configuration tests |
| tests.validatorKeystore.mockKeystoreCount | int | `2` | Number of mock keystores to generate for testing |
| tests.validatorKeystore.validatorClientType | string | `"lodestar"` | Validator client type to test (lodestar, lighthouse, teku, prysm, nimbus) lodestar, prysm and nimbus are started; lighthouse and teku only have their import checked |
| tolerations | object | `{}` | Tolerations for pod assignment # ref: https://kubernetes.io/docs/concepts/configuration/taint-and-toleration/ |
| updateStrategy | string | `"RollingUpdate"` | allows you to configure and disable automated rolling updates for containers, labels, resource request/limits, and annotations for the Pods in a StatefulSet. |
| validatorClient | object | `{"config":{"extraArgs":[],"graffiti":"","network":"","prysm":{"extraArgs":[]}},"enabled":true,"files":{"resources":{"limits":{"ephemeral-storage":"1Gi","memory":"1Gi"},"requests":{"cpu":"10m","ephemeral-storage":"64Mi","memory":"32Mi"}},"sizeLimit":"256Mi"},"image":{"pullPolicy":"IfNotPresent","repository":"","tag":""},"keystores":{"secretName":""},"resources":{"limits":{"cpu":"1000m","ephemeral-storage":"2Gi","memory":"2Gi"},"requests":{"cpu":"500m","ephemeral-storage":"128Mi","memory":"1Gi"}},"type":"lighthouse"}` | Validator client configuration |
| validatorClient.config | object | `{"extraArgs":[],"graffiti":"","network":"","prysm":{"extraArgs":[]}}` | Validator client specific configuration |
| validatorClient.config.extraArgs | list | `[]` | Additional CLI arguments passed to the validator client (regardless of type). Don't pass fee recipient, gas limit, builder or distributed-validator flags: the validator client gets them from charon's proposer config (its settings files and vc-flags.txt), and a duplicate can stop it. |
| validatorClient.config.graffiti | string | `""` | Graffiti to include in proposed blocks Leaving it unset will result in charon defaults. |
| validatorClient.config.network | string | `""` | Unused: validator clients take `network`. |
| validatorClient.config.prysm | object | `{"extraArgs":[]}` | Configuration for the prysm validator client specifically Used to pass Prysm VC specific configuration NOTE: By using Prysm, you automatically accept the Terms of Service: https://github.com/prysmaticlabs/prysm/blob/develop/TERMS_OF_SERVICE.md |
| validatorClient.config.prysm.extraArgs | list | `[]` | Additional CLI arguments passed to the Prysm validator client only |
| validatorClient.enabled | bool | `true` | Enable the validator client container If you want to use an externally managed validator client. Set this to false, and set your external validator to communicate with the 'validator-api' service created by this chart as if it were a beacon node API. |
| validatorClient.files | object | `{"resources":{"limits":{"ephemeral-storage":"1Gi","memory":"1Gi"},"requests":{"cpu":"10m","ephemeral-storage":"64Mi","memory":"32Mi"}},"sizeLimit":"256Mi"}` | The vc-files container (charon image): waits for charon's proposer config, then writes the validator client's key shares in its layout (`charon alpha validator keys`) and its proposer settings and flags (`charon alpha validator config`), which the validator client imports when it starts. |
| validatorClient.files.resources | object | `{"limits":{"ephemeral-storage":"1Gi","memory":"1Gi"},"requests":{"cpu":"10m","ephemeral-storage":"64Mi","memory":"32Mi"}}` | Resources of the vc-files container. Only Prysm's wallet needs the keystores decrypted: cheap for the pbkdf2 keystores charon's DKG writes, but a scrypt keystore (the EIP-2335 default, N=2^18, r=8) takes 256MiB and charon decrypts up to 10 at once. With Prysm and scrypt keystores from `keystores.secretName`, raise the memory limit to about 3Gi. ephemeral-storage covers the files emptyDir (sizeLimit above) as well as the container's own logs. |
| validatorClient.files.sizeLimit | string | `"256Mi"` | Size limit of the emptyDir handing the files to the validator client |
| validatorClient.image | object | `{"pullPolicy":"IfNotPresent","repository":"","tag":""}` | Image configuration for validator client Repository and tag will be auto-selected based on validator client type if not specified: sigp/lighthouse:v9.0.0, consensys/teku:26.12.1, gcr.io/prysmaticlabs/prysm/validator:v7.5.0, statusim/nimbus-validator-client:multiarch-v26.12.1, chainsafe/lodestar:v2.1.1 (the first stable releases that schedule Gloas on mainnet). The start script needs a /bin/sh in the image. |
| validatorClient.keystores | object | `{"secretName":""}` | Validator keystores configuration |
| validatorClient.keystores.secretName | string | `""` | Name of the Secret containing validator keystores If provided, skip keystore generation and use existing keys The secret should contain keystore-*.json and keystore-*.txt files Example: kubectl create secret generic validator-keys --from-file=keystore-0.json --from-file=keystore-0.txt secretName: "validator-keys" |
| validatorClient.resources | object | `{"limits":{"cpu":"1000m","ephemeral-storage":"2Gi","memory":"2Gi"},"requests":{"cpu":"500m","ephemeral-storage":"128Mi","memory":"1Gi"}}` | Resource limits and requests for validator client Its data (keys, slashing protection DB) is on the validator-data PVC; ephemeral-storage covers the container's writable layer and logs. |
| validatorClient.type | string | `"lighthouse"` | Type of validator client to use Options: lighthouse, teku, prysm, nimbus, lodestar |