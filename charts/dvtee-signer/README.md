dvtee-signer
============

![Version: 0.1.0](https://img.shields.io/badge/Version-0.1.0-informational?style=flat-square) ![Type: application](https://img.shields.io/badge/Type-application-informational?style=flat-square) ![AppVersion: 0.1.0](https://img.shields.io/badge/AppVersion-0.1.0-informational?style=flat-square)

DVTEE BLS signer (Web3Signer API) for one distributed-validator operator. Development chart - runs the insecure-dev TEE stand-in, so it gives none of DVTEE's TEE guarantees.

> [!WARNING]
> This chart runs dvtee with `--platform insecure-dev`: a software stand-in for the TEE with **no security**.
> The key shares sit in a Kubernetes Secret and on the node's disk. Use it to develop and test a `dv-pod` against
> dvtee's signing API and policy (cluster-lock pinning, fee-recipient checks, slashing protection,
> anti-rollback). Real key shares belong in a measured SEV-SNP guest (see the dvtee repo).

## How it fits with dv-pod

One release per operator. The `dv-pod` release runs charon and a Lighthouse validator client with
`validatorClient.externalSigner` pointing at this signer:

```
dv-pod (charon + Lighthouse VC) --mTLS + token--> dvtee-signer:9000   (key share, slashing DB)
peers, monitoring ----------------------------> dvtee-signer:9001   (/upcheck, attestation evidence)
```

1. Create the inputs in the signer's namespace: a ConfigMap with this operator's `cluster-lock.json`, a Secret
   with `keystore-N.json` + `keystore-N.txt`, and a Secret with `knownClients.txt` (client certificate
   fingerprints) and `tokens.txt` (`<name> <token> [roles]`).
2. Install this chart with `networkPolicy.signingClientNamespaces` set to the dv-pod's namespace.
3. Fetch the generated certificate from the public port (see the install notes) and create the dv-pod's
   Secret with `ca.crt`, `client.p12`, `client.p12.password` and `token`.
4. Install `dv-pod` in `lock` mode with `validatorClient.externalSigner` set (URL, public key shares,
   Secret name, the lock's fee recipient).

There is no published image yet; build one from the dvtee repo's `signer/` with
`cargo build --release --locked --features insecure-dev` on top of the repo's `signer/Dockerfile`.

## Values

| Key | Type | Default | Description |
|-----|------|---------|-------------|
| allowDeposits | bool | `false` | Allow signing deposits |
| allowVoluntaryExits | bool | `false` | Allow signing voluntary exits. Off by default: turn it on deliberately, for a node whose exit you mean to sign through this signer. |
| antiRollback | string | `""` | Roughtime anti-rollback (`on`/`off`; empty uses dvtee's default, on for public networks). Needs UDP egress to the Roughtime servers. |
| auth.knownClients | bool | `true` | Require a client certificate listed in `knownClients.txt` (mTLS) |
| auth.secretName | string | `""` | Secret with the signing API's client allow-lists. Keys: `knownClients.txt` (client certificate fingerprints, Web3Signer format, for mTLS) and/or `tokens.txt` (`<name> <token> [roles]` per line). At least one is required: the signing API never runs open. |
| auth.tokens | bool | `true` | Require a bearer token listed in `tokens.txt` |
| clusterLock | object | `{"configMap":"","key":"cluster-lock.json"}` | ConfigMap holding this operator's cluster-lock.json. dvtee pins it on first start and refuses any other lock afterwards; every loaded key must be one of its public shares. |
| containerSecurityContext.allowPrivilegeEscalation | bool | `false` |  |
| containerSecurityContext.capabilities.drop[0] | string | `"ALL"` |  |
| containerSecurityContext.readOnlyRootFilesystem | bool | `true` |  |
| env | list | `[{"name":"RUST_LOG","value":"dvtee=info,tower_http=info"}]` | Extra environment variables (e.g. RUST_LOG) |
| extraArgs | list | `[]` | Extra arguments for `dvtee serve` |
| fullnameOverride | string | `""` | Override the full release name |
| image.pullPolicy | string | `"IfNotPresent"` | Image pull policy |
| image.repository | string | `"dvtee-signer"` | dvtee image. No image is published yet: build one from the dvtee repo with `cargo build --release --features insecure-dev` (see the chart README) and load it into the cluster. |
| image.tag | string | `""` | Image tag |
| keystores | object | `{"secretName":""}` | Secret holding this operator's key shares: keystore-N.json plus keystore-N.txt (charon's validator_keys layout). |
| metricsPort | int | `9090` | Serve Prometheus metrics on this port (0 turns them off) |
| nameOverride | string | `""` | Override the chart name |
| network | string | `"hoodi"` | Network preset (mainnet, hoodi, sepolia) |
| networkPolicy.enabled | bool | `true` | Only let the listed namespaces reach the signing port. The public port stays open in-cluster. |
| networkPolicy.signingClientNamespaces | list | `[]` | Namespaces (by name) whose pods may call the signing API, e.g. the dv-pod's namespace |
| persistence.size | string | `"1Gi"` | Size of the volume holding the slashing protection database, TLS key and the insecure-dev root key |
| persistence.storageClassName | string | `""` | Storage class ("" uses the cluster default) |
| platform | string | `"insecure-dev"` | `insecure-dev` is the only platform that runs in a normal Kubernetes pod. It is a software stand-in for the TEE: NO SECURITY. Use it for development and for testing a dv-pod against dvtee; real key shares belong in a measured SEV-SNP guest. |
| podSecurityContext.fsGroup | int | `65532` |  |
| podSecurityContext.runAsGroup | int | `65532` |  |
| podSecurityContext.runAsNonRoot | bool | `true` |  |
| podSecurityContext.runAsUser | int | `65532` |  |
| podSecurityContext.seccompProfile.type | string | `"RuntimeDefault"` |  |
| resources.limits.memory | string | `"256Mi"` |  |
| resources.requests.cpu | string | `"50m"` |  |
| resources.requests.memory | string | `"64Mi"` |  |
| service.port | int | `9000` | Signing API (mTLS and/or token) |
| service.publicPort | int | `9001` | Public TLS listener: /upcheck, /healthcheck and /api/v1/tee/attestation only |
| tls.extraSans | list | `[]` | Extra subject alternative names for the generated certificate. The service's DNS names, localhost and 127.0.0.1 are always included. |
