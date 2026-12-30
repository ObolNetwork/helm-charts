{{/*
Expand the name of the chart.
*/}}
{{- define "dv-pod.name" -}}
{{- default .Chart.Name .Values.nameOverride | trunc 63 | trimSuffix "-" }}
{{- end }}

{{/*
Expand the release name of the chart.
*/}}
{{- define "release.name" -}}
{{- default .Release.Name .Values.nameOverride | trunc 63 | trimSuffix "-" }}
{{- end }}

{{/*
Create a default fully qualified app name.
We truncate at 63 chars because some Kubernetes name fields are limited to this (by the DNS naming spec).
If release name contains chart name it will be used as a full name.
*/}}
{{- define "dv-pod.fullname" -}}
{{- if .Values.fullnameOverride }}
{{- .Values.fullnameOverride | trunc 63 | trimSuffix "-" }}
{{- else }}
{{- $name := default .Chart.Name .Values.nameOverride }}
{{- if contains $name .Release.Name }}
{{- .Release.Name | trunc 63 | trimSuffix "-" }}
{{- else }}
{{- printf "%s-%s" .Release.Name $name | trunc 63 | trimSuffix "-" }}
{{- end }}
{{- end }}
{{- end }}

{{/*
Create chart name and version as used by the chart label.
*/}}
{{- define "dv-pod.chart" -}}
{{- printf "%s-%s" .Chart.Name .Chart.Version | replace "+" "_" | trunc 63 | trimSuffix "-" }}
{{- end }}

{{/*
Common labels
*/}}
{{- define "dv-pod.labels" -}}
helm.sh/chart: {{ include "dv-pod.chart" . }}
{{ include "dv-pod.selectorLabels" . }}
app.kubernetes.io/version: {{ include "dv-pod.charonVersionLabel" . | quote }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
{{- end }}

{{/*
Selector labels
*/}}
{{- define "dv-pod.selectorLabels" -}}
app.kubernetes.io/name: {{ include "dv-pod.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end }}

{{/*
Create the name of the service account to use
*/}}
{{- define "dv-pod.serviceAccountName" -}}
{{- if and (.Values.serviceAccount.enabled) (.Values.serviceAccount.name) }}
{{- default .Values.serviceAccount.name }}
{{- else }}
{{- default .Release.Name }}
{{- end }}
{{- end }}

{{/*
Per-release ENR secret name used for new installs.
*/}}
{{- define "dv-pod.enrReleaseSecretName" -}}
{{- printf "%s-enr-key" (include "dv-pod.fullname" .) | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{/*
Name of the Secret holding this node's ENR private key (its charon identity).
An existing identity is never replaced, and two releases never share one:
1. charon.enr.existingSecret.name, if set (explicit).
2. Else, on upgrade, whatever Secret this release's StatefulSet already mounts (sticky identity).
3. Else the legacy shared name (secrets.defaultEnrPrivateKey, "charon-enr-private-key") if that Secret
   exists in the namespace and no other StatefulSet mounts it (pre-created for import, or a pre-0.22 install).
4. Else "<fullname>-enr-key".
Steps 2 and 3 use `lookup`, which is empty under `helm template`/`--dry-run`/GitOps renderers; there the
name falls through to step 4 and the ENR hook Job performs the same migration check at runtime, copying
the legacy identity into "<fullname>-enr-key" instead of generating a new one.
*/}}
{{- define "dv-pod.enrSecretName" -}}
{{- $release := include "dv-pod.enrReleaseSecretName" . -}}
{{- $legacy := .Values.secrets.defaultEnrPrivateKey -}}
{{- $sts := include "dv-pod.fullname" . -}}
{{- $name := "" -}}
{{- if .Values.charon.enr.existingSecret.name -}}
{{- $name = .Values.charon.enr.existingSecret.name -}}
{{- else -}}
{{- $own := lookup "apps/v1" "StatefulSet" .Release.Namespace $sts -}}
{{- if $own -}}
{{- range $own.spec.template.spec.volumes -}}
{{- if and (eq .name "charon-enr-private-key") .secret -}}
{{- $name = .secret.secretName -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- if and (not $name) $legacy (ne $legacy $release) (lookup "v1" "Secret" .Release.Namespace $legacy) -}}
{{- $claimed := false -}}
{{- $all := lookup "apps/v1" "StatefulSet" .Release.Namespace "" -}}
{{- range ($all.items | default list) -}}
{{- if ne .metadata.name $sts -}}
{{- range .spec.template.spec.volumes -}}
{{- if and (eq .name "charon-enr-private-key") .secret (eq .secret.secretName $legacy) -}}
{{- $claimed = true -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- if not $claimed -}}
{{- $name = $legacy -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- $name | default $release -}}
{{- end -}}

{{/*
Name of the ConfigMap holding this node's public ENR (key "enr"), written by the ENR hook Job.
Lets agents and humans read the ENR without access to Secrets.
*/}}
{{- define "dv-pod.enrConfigMapName" -}}
{{- printf "%s-enr" (include "dv-pod.fullname" .) | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{/*
Name of the DKG status ConfigMap written by the sidecar.
*/}}
{{- define "dv-pod.statusConfigMapName" -}}
{{- printf "%s-dkg-status" (include "dv-pod.fullname" .) | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{/*
"true" when the sidecar should publish DKG status to the status ConfigMap. Needs the chart's
ServiceAccount and RBAC, since the sidecar authenticates with the pod's service account token.
*/}}
{{- define "dv-pod.statusEnabled" -}}
{{- if and .Values.dkg.status.enabled .Values.charon.dkgSidecar.enabled .Values.serviceAccount.enabled .Values.rbac.enabled -}}
true
{{- end -}}
{{- end -}}

{{/*
"true" when the chart renders the status ConfigMap: whenever the sidecar reports to it, and in `mode: enr`,
where no pod runs and the chart writes the status itself.
*/}}
{{- define "dv-pod.statusConfigMapRendered" -}}
{{- if or (eq (include "dv-pod.statusEnabled" .) "true") (and .Values.dkg.status.enabled (eq (include "dv-pod.mode" .) "enr")) -}}
true
{{- end -}}
{{- end -}}

{{/*
Normalise a boolean-ish value: true, "true" -> "true"; false, "false", "", null -> "".
Older values files pass charon.builderApi / directConnectionEnabled as strings.
*/}}
{{- define "dv-pod.truthy" -}}
{{- if kindIs "bool" . -}}
{{- if . }}true{{ end -}}
{{- else if kindIs "string" . -}}
{{- if eq (lower (trim .)) "true" }}true{{ end -}}
{{- end -}}
{{- end -}}

{{/*
Effective participation mode. `auto` keeps the pre-0.22 inference:
configMaps.clusterLock -> lock, charon.lockHash -> lockHash, any dkg.definition source -> definition,
otherwise launchpad (poll the Obol API by operator address). `enr` is never inferred.
*/}}
{{- define "dv-pod.mode" -}}
{{- $mode := .Values.mode | default "auto" -}}
{{- if ne $mode "auto" -}}
{{- $mode -}}
{{- else if .Values.configMaps.clusterLock -}}
lock
{{- else if .Values.charon.lockHash -}}
lockHash
{{- else if or .Values.dkg.definition.configHash .Values.dkg.definition.url .Values.dkg.definition.configMap -}}
definition
{{- else -}}
launchpad
{{- end -}}
{{- end -}}

{{/*
"true" when this release may run a DKG ceremony (launchpad or definition mode, with the sidecar enabled).
*/}}
{{- define "dv-pod.runsDkg" -}}
{{- if and .Values.charon.dkgSidecar.enabled (has (include "dv-pod.mode" .) (list "launchpad" "definition")) -}}
true
{{- end -}}
{{- end -}}

{{/*
DEFINITION_SOURCE for the sidecar (empty = leave the sidecar default, "auto").
*/}}
{{- define "dv-pod.definitionSource" -}}
{{- $mode := include "dv-pod.mode" . -}}
{{- if eq $mode "definition" -}}
{{- if .Values.dkg.definition.configHash -}}
config-hash
{{- else if .Values.dkg.definition.url -}}
url
{{- else if .Values.dkg.definition.configMap -}}
file
{{- end -}}
{{- else if and (eq $mode "launchpad") (eq (.Values.mode | default "auto") "launchpad") -}}
operator
{{- end -}}
{{- end -}}

{{/*
Obol API base URL (no trailing slash), used for `charon dkg --publish-address`.
*/}}
{{- define "dv-pod.apiBaseUrl" -}}
{{- .Values.charon.dkgSidecar.apiEndpoint | trimSuffix "/" | trimSuffix "/v1" -}}
{{- end -}}

{{/*
Sidecar image reference.
*/}}
{{- define "dv-pod.sidecarImage" -}}
{{- printf "%s:%s" .Values.charon.dkgSidecar.image.repository (.Values.charon.dkgSidecar.image.tag | default .Chart.AppVersion) -}}
{{- end -}}

{{/*
Projected service account token, mounted only into the sidecar containers that write the status
ConfigMap (the pod sets automountServiceAccountToken: false, so charon and the VC get no token).
*/}}
{{- define "dv-pod.kubeApiAccessVolume" -}}
- name: kube-api-access
  projected:
    defaultMode: 0444
    sources:
      - serviceAccountToken:
          path: token
          expirationSeconds: 3607
      - configMap:
          name: kube-root-ca.crt
          items:
            - key: ca.crt
              path: ca.crt
      - downwardAPI:
          items:
            - path: namespace
              fieldRef:
                fieldPath: metadata.namespace
{{- end -}}

{{- define "dv-pod.kubeApiAccessMount" -}}
- name: kube-api-access
  mountPath: /var/run/secrets/kubernetes.io/serviceaccount
  readOnly: true
{{- end -}}

{{/*
Return the data key for the ENR private key within the shared secret.
*/}}
{{- define "dv-pod.enrSecretDataKey" -}}
{{- .Values.charon.enr.existingSecret.privateKeyDataKey | default "charon-enr-private-key" -}}
{{- end -}}

{{/*
Return the data key for the ENR public key within the shared secret.
*/}}
{{- define "dv-pod.enrSecretPublicDataKey" -}}
{{- .Values.charon.enr.existingSecret.publicKeyDataKey | default "enr" -}}
{{- end -}}

{{/*
Determine if the ENR generation job should be created.
The job should be created if the ENR job is enabled AND either generation is enabled
or a private key is provided (the job derives the public ENR and creates the secret).
Note: The job will run even if an existing secret is specified, as it can handle incomplete secrets
(secrets with only private key missing the public ENR field)
*/}}
{{- define "dv-pod.shouldCreateEnrJob" -}}
{{- if and .Values.charon.enrJob.enabled (or .Values.charon.enr.generate.enabled .Values.charon.enr.privateKey) -}}
true
{{- end -}}
{{- end -}}

{{/*
Name of the hook Secret that carries charon.enr.privateKey to the ENR job.
*/}}
{{- define "dv-pod.enrProvidedKeySecretName" -}}
{{- printf "%s-enr-provided-key" (include "dv-pod.fullname" .) | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{/*
Create the name of the service account to use for tests
*/}}
{{- define "dv-pod.serviceAccountNameTest" -}}
{{- if and (.Values.serviceAccount.enabled) (.Values.serviceAccount.nameTest) }}
{{- default .Values.serviceAccount.nameTest }}
{{- else }}
{{- printf "%s-test" (include "dv-pod.fullname" .) }}
{{- end -}}
{{- end -}}

{{/*
Create comma-separated list of primary beacon node endpoints
*/}}
{{- define "dv-pod.beaconNodeEndpoints" -}}
{{- if .Values.charon.beaconNodeEndpoints -}}
{{- join "," .Values.charon.beaconNodeEndpoints -}}
{{- else -}}
{{- include "dv-pod.obolStackBeaconNode" . -}}
{{- end -}}
{{- end -}}

{{/*
Beacon node of the Obol Stack's ethereum deployment for `network`. `obol network install ethereum
--network <n>` names the first deployment of each network after it (namespace ethereum-<n>).
*/}}
{{- define "dv-pod.obolStackBeaconNode" -}}
{{- printf "http://ethereum-beacon.ethereum-%s.svc.cluster.local:5052" (include "dv-pod.network" .) -}}
{{- end -}}

{{/*
Create comma-separated list of fallback beacon node endpoints
*/}}
{{- define "dv-pod.fallbackBeaconNodeEndpoints" -}}
{{- if .Values.charon.fallbackBeaconNodeEndpoints -}}
{{- join "," .Values.charon.fallbackBeaconNodeEndpoints -}}
{{- else if .Values.charon.publicnodeFallback -}}
{{- $network := include "dv-pod.network" . -}}
{{- if eq $network "mainnet" -}}
https://ethereum-beacon-api.publicnode.com
{{- else -}}
{{- printf "https://ethereum-%s-beacon-api.publicnode.com" $network -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{/*
Obol launchpad for `network`: mainnet is launchpad.obol.org, testnets are <network>.launchpad.obol.org.
*/}}
{{- define "dv-pod.launchpadURL" -}}
{{- $network := include "dv-pod.network" . -}}
{{- if eq $network "mainnet" -}}
https://launchpad.obol.org
{{- else -}}
{{- printf "https://%s.launchpad.obol.org" $network -}}
{{- end -}}
{{- end -}}

{{/*
Validate validator client type
*/}}
{{- define "dv-pod.validateValidatorClientType" -}}
{{- if .Values.validatorClient.enabled -}}
{{- $validTypes := list "lighthouse" "lodestar" "teku" "prysm" "nimbus" -}}
{{- $currentType := .Values.validatorClient.type -}}
{{- if not (has $currentType $validTypes) -}}
{{- fail (printf "ERROR: Invalid validator client type '%s'. Valid options are: %s" $currentType (join ", " $validTypes)) -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{/*
Derive chainId from network name
Maps network name to the corresponding chainId for DKG and chain configuration
*/}}
{{- define "dv-pod.chainIdFromNetwork" -}}
{{- $network := .Values.network -}}
{{- if eq $network "mainnet" -}}
1
{{- else if eq $network "sepolia" -}}
11155111
{{- else if eq $network "hoodi" -}}
560048
{{- else -}}
{{- fail (printf "ERROR: Unknown network '%s'. Supported networks: mainnet, sepolia, hoodi" $network) -}}
{{- end -}}
{{- end -}}

{{/*
Get the network name
Returns the network value from .Values.network
*/}}
{{- define "dv-pod.network" -}}
{{- if not .Values.network -}}
{{- fail "ERROR: network parameter is required. Please set --set network=<mainnet|sepolia|hoodi>" -}}
{{- end -}}
{{- .Values.network -}}
{{- end -}}

{{/*
Get the chainId
Derives chainId from the network name
*/}}
{{- define "dv-pod.chainId" -}}
{{- include "dv-pod.chainIdFromNetwork" . -}}
{{- end -}}

{{/*
Selector labels for the central-monitoring Prometheus. Must not overlap dv-pod.selectorLabels,
which select the charon StatefulSet pods (Service, PDB, ServiceMonitor).
*/}}
{{- define "dv-pod.prometheusSelectorLabels" -}}
app.kubernetes.io/name: {{ include "dv-pod.name" . }}-prometheus
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end }}

{{- define "dv-pod.prometheusLabels" -}}
helm.sh/chart: {{ include "dv-pod.chart" . }}
{{ include "dv-pod.prometheusSelectorLabels" . }}
app.kubernetes.io/component: prometheus
app.kubernetes.io/managed-by: {{ .Release.Service }}
{{- end }}

{{/*
Shell snippet: copy the ENR private key into /charon-data, where `charon dkg` requires it.
Refuses to continue if a different key is already there (identity mismatch).
*/}}
{{- define "dv-pod.stageEnrKey" -}}
ENR_SRC="/enr-from-job/{{ include "dv-pod.enrSecretDataKey" . }}"
ENR_DST="/charon-data/charon-enr-private-key"
if [ -f "$ENR_DST" ]; then
  if [ "$(cat "$ENR_DST")" != "$(cat "$ENR_SRC")" ]; then
    echo "ERROR: $ENR_DST differs from the ENR private key in Secret {{ include "dv-pod.enrSecretName" . }}."
    echo "This node would join the DKG with the wrong identity. Resolve manually; nothing was changed."
    exit 1
  fi
else
  cp "$ENR_SRC" "$ENR_DST" && chmod 600 "$ENR_DST"
fi
{{- end -}}

{{/*
Shell snippet for the DKG paths: removes the empty validator_keys/ that prepare-charon-data leaves as a mount
point, for a data dir whose cluster-lock.json was removed. charon dkg refuses any validator_keys/ entry.
rmdir only removes an empty directory, so key shares are never touched.
*/}}
{{- define "dv-pod.removeEmptyKeysMountPoint" -}}
rmdir /charon-data/validator_keys 2>/dev/null || true
{{- end -}}

{{/*
UDP (QUIC) listen port, parsed from the first charon.p2pUdpAddress entry ("" when UDP is off).
*/}}
{{- define "dv-pod.p2pUdpPort" -}}
{{- with .Values.charon.p2pUdpAddress -}}
{{- regexFind "[0-9]+$" (first (splitList "," .)) -}}
{{- end -}}
{{- end -}}

{{/*
Charon image tag: .Values.image.tag if set, else the chart's pin, v2.0.0 on every network.
Gloas forks mainnet at epoch 505600 (2027-01-26 14:40:23 UTC); hoodi and sepolia have
already forked. Charon v1 can't follow Gloas, so every node must run charon v2 by then.
*/}}
{{- define "dv-pod.charonImageTag" -}}
{{- .Values.image.tag | default "v2.0.0" -}}
{{- end -}}

{{/*
app.kubernetes.io/version: the charon version actually deployed (the tag without a
leading v or a @digest; at most 63 label characters).
*/}}
{{- define "dv-pod.charonVersionLabel" -}}
{{- (include "dv-pod.charonImageTag" .) | splitList "@" | first | trimPrefix "v" | trunc 63 | trimSuffix "-" | trimSuffix "." -}}
{{- end -}}

{{- define "dv-pod.charonImage" -}}
{{- printf "%s:%s" .Values.image.repository (include "dv-pod.charonImageTag" .) -}}
{{- end -}}

{{/*
Charon must be v2 on every network: a v1 tag (typically an old image.tag kept by
`helm upgrade --reuse-values` or a GitOps copy of older defaults) can't follow Gloas.
Any tag that isn't v1.x (v2.x, a digest, a commit tag) counts as v2. Charon v2 removed
--p2p-allowlist/--p2p-denylist and refuses to start with them.
*/}}
{{- define "dv-pod.validateCharonV2Flags" -}}
{{- $tag := include "dv-pod.charonImageTag" . -}}
{{- if regexMatch "^v?[01]\\." $tag -}}
{{- fail (printf "ERROR: charon v1 can't follow the Gloas fork (mainnet epoch 505600, 2027-01-26 14:40:23 UTC; hoodi and sepolia have already forked), but image.tag resolves to %s, likely kept by `helm upgrade --reuse-values`. Unset image.tag to use the chart's v2.0.0, or upgrade with --reset-then-reuse-values." $tag) -}}
{{- end -}}
{{- if or .Values.charon.p2pAllowlist .Values.charon.p2pDenylist -}}
{{- fail "ERROR: charon.p2pAllowlist and charon.p2pDenylist were removed in charon v2. Unset them." -}}
{{- end -}}
{{- end -}}

{{/*
Default validator client image for validatorClient.type: the first stable releases that
schedule Gloas on mainnet (as CDVN pins them). validatorClient.image.repository/tag override it.
*/}}
{{- define "dv-pod.vcImage" -}}
{{- $defaults := dict
  "lighthouse" (list "sigp/lighthouse" "v9.0.0")
  "teku" (list "consensys/teku" "26.12.1")
  "prysm" (list "gcr.io/prysmaticlabs/prysm/validator" "v7.5.0")
  "nimbus" (list "statusim/nimbus-validator-client" "multiarch-v26.12.1")
  "lodestar" (list "chainsafe/lodestar" "v2.1.1") -}}
{{- $d := get $defaults .Values.validatorClient.type -}}
{{- printf "%s:%s" (.Values.validatorClient.image.repository | default (index $d 0)) (.Values.validatorClient.image.tag | default (index $d 1)) -}}
{{- end -}}

{{/*
Environment of the charon container: the paths `charon run` and the `charon alpha proposer` / `charon alpha
validator` commands run with `kubectl exec` share, and the proposer config seeds (charon.proposerConfig).
The proposer config lives on the charon-data volume, where `charon dkg` writes the signed one, so revisions
agreed with `charon alpha proposer edit` survive restarts.
*/}}
{{- define "dv-pod.charonEnv" -}}
- name: CHARON_LOCK_FILE
  value: {{ .Values.charon.lockFile | quote }}
- name: CHARON_PRIVATE_KEY_FILE
  value: {{ .Values.charon.privateKeyFile | quote }}
- name: CHARON_PROPOSER_CONFIG_FILE
  value: {{ include "dv-pod.proposerConfigFile" . | quote }}
{{- with .Values.charon.proposerConfig }}
{{- if .builderUrls }}
- name: CHARON_PROPOSER_CONFIG_BUILDER_URLS
  value: {{ join "," .builderUrls | quote }}
{{- end }}
{{- if not (kindIs "invalid" .gasLimit) }}
- name: CHARON_PROPOSER_CONFIG_GAS_LIMIT
  value: {{ include "dv-pod.proposerConfigNumber" (list "gasLimit" .gasLimit) | quote }}
{{- end }}
{{- if not (kindIs "invalid" .builderMinBid) }}
- name: CHARON_PROPOSER_CONFIG_BUILDER_MIN_BID
  value: {{ include "dv-pod.proposerConfigNumber" (list "builderMinBid" .builderMinBid) | quote }}
{{- end }}
{{- if not (kindIs "invalid" .builderBoostFactor) }}
- name: CHARON_PROPOSER_CONFIG_BUILDER_BOOST_FACTOR
  value: {{ include "dv-pod.proposerConfigNumber" (list "builderBoostFactor" .builderBoostFactor) | quote }}
{{- end }}
{{- if not (kindIs "invalid" .builderMaxExecutionPayment) }}
- name: CHARON_PROPOSER_CONFIG_BUILDER_MAX_EXECUTION_PAYMENT
  value: {{ include "dv-pod.proposerConfigNumber" (list "builderMaxExecutionPayment" .builderMaxExecutionPayment) | quote }}
{{- end }}
{{- end }}
{{- end -}}

{{/*
A charon.proposerConfig number as decimal digits. Helm reads YAML numbers as float64, which is exact only up to
2^53 and turns 2^64-1 (an uncapped builderMaxExecutionPayment) into garbage, so larger values must be quoted strings.
Called with (list <name> <value>).
*/}}
{{- define "dv-pod.proposerConfigNumber" -}}
{{- $name := index . 0 -}}
{{- $v := index . 1 -}}
{{- if kindIs "string" $v -}}
{{- if not (regexMatch "^[0-9]{1,20}$" $v) -}}
{{- fail (printf "ERROR: charon.proposerConfig.%s must be a whole number, got %q." $name $v) -}}
{{- end -}}
{{- $v -}}
{{- else -}}
{{- if or (lt (float64 $v) 0.0) (ge (float64 $v) 9007199254740992.0) (ne (float64 $v) (float64 (int64 $v))) -}}
{{- fail (printf "ERROR: charon.proposerConfig.%s must be a whole number from 0 to 2^53; quote larger values as a string, e.g. builderMaxExecutionPayment: \"18446744073709551615\" (uncapped)." $name) -}}
{{- end -}}
{{- int64 $v | toString -}}
{{- end -}}
{{- end -}}

{{/*
Path of the proposer config file: <data dir>/vc-config/proposer-config.json, where `charon dkg` writes it.
*/}}
{{- define "dv-pod.proposerConfigFile" -}}
/charon-data/vc-config/proposer-config.json
{{- end -}}

{{/*
charon.proposerConfig seeds, checked as charon run checks them: it refuses to start otherwise.
*/}}
{{- define "dv-pod.validateProposerConfigSeeds" -}}
{{- with .Values.charon.proposerConfig -}}
{{- range $i, $u := .builderUrls -}}
{{- if not (regexMatch "^https?://[^\\s,]+$" (toString $u)) -}}
{{- fail (printf "ERROR: charon.proposerConfig.builderUrls[%d] must be an http(s) URL without spaces or commas." $i) -}}
{{- end -}}
{{- end -}}
{{- if gt (len (.builderUrls | default list)) 32 -}}
{{- fail "ERROR: charon.proposerConfig.builderUrls takes at most 32 URLs." -}}
{{- end -}}
{{- if and (not .builderUrls) (or (not (kindIs "invalid" .builderMinBid)) (not (kindIs "invalid" .builderBoostFactor)) (not (kindIs "invalid" .builderMaxExecutionPayment))) -}}
{{- fail "ERROR: charon.proposerConfig.builderMinBid, builderBoostFactor and builderMaxExecutionPayment require charon.proposerConfig.builderUrls." -}}
{{- end -}}
{{- if and (not (kindIs "invalid" .gasLimit)) (eq (include "dv-pod.proposerConfigNumber" (list "gasLimit" .gasLimit)) "0") -}}
{{- fail "ERROR: charon.proposerConfig.gasLimit must be greater than 0." -}}
{{- end -}}
{{- if and (not (kindIs "invalid" .builderBoostFactor)) (eq (include "dv-pod.proposerConfigNumber" (list "builderBoostFactor" .builderBoostFactor)) "0") -}}
{{- fail "ERROR: charon.proposerConfig.builderBoostFactor must be greater than 0." -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{/*
Script of the vc-files container (charon image). Like CDVN's vc-files service, it leaves what the validator
client consumes in /vc-files/bundle: its key shares in its own layout (`charon alpha validator keys`) and its
proposer settings and flags (`charon alpha validator config`) from the proposer config. It waits for
charon run to write the proposer config, which it does once it reaches the beacon node, unless `charon dkg`
or an earlier start already wrote it. It writes the files once per pod start: after a proposer config change,
restart the pod.
Environment: VC_CLIENT, VC_FILES_DIR, VC_KEYS_DIRS (directories tried in order, the first holding keystores
wins), PROPOSER_CONFIG_FILE, LIGHTHOUSE_DIR, BUILDER_API, and VC_FILES_ONESHOT=true to exit when done.
*/}}
{{- define "dv-pod.vcFilesScript" -}}
set -u
FILES="$VC_FILES_DIR"
KEYS=""
for dir in $VC_KEYS_DIRS; do
  if ls "$dir"/keystore-*.json >/dev/null 2>&1; then
    KEYS="$dir"
    break
  fi
done
# The validator client waits for one of these markers, so a bundle left from before is never taken for this start's.
rm -f "$FILES/ready" "$FILES/failed"

waited=0
while [ ! -f "$PROPOSER_CONFIG_FILE" ]; do
  if [ $((waited % 60)) -eq 0 ]; then
    echo "Waiting for charon to write $PROPOSER_CONFIG_FILE, which it does once it reaches the beacon node (${waited}s)"
  fi
  sleep 5
  waited=$((waited + 5))
done

# Written to new and published as bundle with one rename; the validator client claims it with a rename too, so it
# never imports a half-written bundle. An unclaimed bundle from before is replaced.
NEW="$FILES/new"
mv "$FILES/bundle" "$FILES/old" 2>/dev/null || true
rm -rf "$FILES/old" "$NEW"
if [ -z "$KEYS" ]; then
  echo "ERROR: no keystore-*.json in any of: $VC_KEYS_DIRS" >&2
  touch "$FILES/failed"
elif charon alpha validator keys "$VC_CLIENT" \
    --output-dir="$NEW/keys" \
    --validator-keys-dir="$KEYS" \
    --yes &&
  charon alpha validator config "$VC_CLIENT" \
    --output-dir="$NEW/config" \
    --proposer-config-file="$PROPOSER_CONFIG_FILE" \
    --validator-keys-dir="$KEYS" \
    --lighthouse-dir="$LIGHTHOUSE_DIR" \
    --builder-api="$BUILDER_API"; then
  echo "$VC_CLIENT" >"$NEW/client"
  mv "$NEW" "$FILES/bundle"
  touch "$FILES/ready"
  echo "Wrote the $VC_CLIENT keys and proposer settings from $KEYS and $PROPOSER_CONFIG_FILE for the validator client"
else
  rm -rf "$NEW"
  touch "$FILES/failed"
  echo "ERROR: writing the $VC_CLIENT keys and proposer settings failed (see above). A validator client that imported before starts with that; one that never did stops." >&2
fi

if [ "${VC_FILES_ONESHOT:-false}" = "true" ]; then
  [ -e "$FILES/ready" ]
  exit
fi
# Stay up, so Kubernetes doesn't restart this container (and rewrite the files) in a loop.
trap 'exit 0' TERM INT
while :; do
  sleep 3600 &
  wait $!
done
{{- end -}}

{{/*
Start script of the validator client container (its image's /bin/sh), run as `sh -c <script> validator-client
<command...>`. Like CDVN's <client>/run.sh, it claims the bundle the vc-files container wrote, moves the key
shares and proposer settings into the client's data directory, keeping its slashing protection DB, then runs
the command with the lines of vc-flags.txt appended. Without a new bundle (the container restarted, or writing
the files failed) it starts with what it imported before; with neither it stops.
Set VC_IMPORT_ONLY=true to import and exit without starting the client.
*/}}
{{- define "dv-pod.vcStartScript" -}}
{{- $client := .Values.validatorClient.type -}}
set -eu
CLIENT={{ $client | quote }}
FILES=/vc-files
DATA=/validator-data
MARKER="$DATA/.vc-files-imported"
CLAIMED="$FILES/claimed"
{{- if eq $client "lodestar" }}
# Remove the cache and the keystore locks a killed Lodestar leaves behind.
rm -rf "$DATA/cache" "$DATA"/keystores/*/voting-keystore.json.lock
{{- end }}

waited=0
while :; do
  finished=""
  if [ -e "$FILES/ready" ] || [ -e "$FILES/failed" ]; then
    finished=1
  fi
  # Claim the bundle with one rename. Without a new one, an import that was interrupted starts over from the
  # bundle it claimed.
  rm -rf "$CLAIMED.new"
  if mv "$FILES/bundle" "$CLAIMED.new" 2>/dev/null; then
    rm -rf "$CLAIMED"
    mv "$CLAIMED.new" "$CLAIMED"
  fi
  if [ -d "$CLAIMED" ] || [ -n "$finished" ]; then
    break
  fi
  if [ $((waited % 60)) -eq 0 ]; then
    echo "Waiting for the vc-files container to write the keys and proposer settings (${waited}s); on a first start it waits for charon to reach the beacon node"
  fi
  sleep 2
  waited=$((waited + 2))
done

if [ -d "$CLAIMED" ]; then
  if [ "$(cat "$CLAIMED/client" 2>/dev/null || true)" != "$CLIENT" ]; then
    echo "ERROR: $CLAIMED holds the files of another validator client than $CLIENT" >&2
    exit 1
  fi
  # The earlier import is replaced from here on.
  rm -f "$MARKER"
  K="$CLAIMED/keys"
  C="$CLAIMED/config"
  echo "Importing the validator keys and proposer settings for $CLIENT"
  {{- if eq $client "lighthouse" }}
  # Replace the keystores, secrets and definitions; keep validators/slashing_protection.sqlite. keystore-*.json
  # and keystore-source are where chart versions before 0.26 put the keystores.
  rm -rf "$DATA/secrets" "$DATA"/validators/0x* "$DATA"/validators/keystore-*.json "$DATA/keystore-source"
  mkdir -p "$DATA/validators"
  cp -r "$K/secrets" "$DATA/secrets"
  cp -r "$K/validators"/0x* "$DATA/validators/"
  cp "$C/validators/validator_definitions.yml" "$C/validators/builder_definitions.yml" "$DATA/validators/"
  {{- else if eq $client "lodestar" }}
  # Replace the keystores and secrets; keep the slashing protection DB in the data directory.
  rm -rf "$DATA/keystores" "$DATA/secrets" "$DATA/keystore-source"
  cp -r "$K/keystores" "$DATA/keystores"
  cp -r "$K/secrets" "$DATA/secrets"
  cp "$C/lodestar-proposer-settings.yml" "$DATA/"
  {{- else if eq $client "teku" }}
  # Replace the keystores (keys/ and passwords/ before chart 0.26); keep the slashing protection DB in validator/.
  rm -rf "$DATA/keystores" "$DATA/keys" "$DATA/passwords" "$DATA/keystore-source"
  cp -r "$K/keystores" "$DATA/keystores"
  cp "$C/teku-proposer-config.json" "$DATA/"
  {{- else if eq $client "prysm" }}
  # Charon writes Prysm's wallet with its password file inside, no import needed. Replace it and remove the
  # wallet chart versions before 0.26 created; keep the slashing protection DB in the data directory.
  rm -rf "$DATA/prysm-wallet" "$DATA/wallet" "$DATA/wallet-password.txt" "$DATA/keystore-source"
  cp -r "$K/prysm-wallet" "$DATA/prysm-wallet"
  cp "$C/prysm-proposer-settings.json" "$DATA/"
  {{- else if eq $client "nimbus" }}
  # Replace the keystores and secrets; keep validators/slashing_protection.sqlite3. Each validator's settings go
  # beside its keystore.
  rm -rf "$DATA/secrets" "$DATA"/validators/0x* "$DATA/keystore-source"
  mkdir -p "$DATA/validators"
  cp -r "$K/secrets" "$DATA/secrets"
  cp -r "$K/validators"/0x* "$DATA/validators/"
  cp -r "$C/validators"/0x* "$DATA/validators/"
  {{- end }}
  cp "$C/vc-flags.txt" "$DATA/vc-flags.txt"
  echo "$CLIENT" >"$MARKER"
  rm -rf "$CLAIMED"
  echo "Imported the validator keys and proposer settings"
elif [ "$(cat "$MARKER" 2>/dev/null || true)" = "$CLIENT" ]; then
  if [ -e "$FILES/failed" ]; then
    echo "WARNING: the vc-files container could not write new files, starting with the keys and settings imported before"
  else
    echo "Nothing new to import, starting with the keys and settings imported before"
  fi
else
  echo "ERROR: the vc-files container wrote no keys and proposer settings and $CLIENT has no earlier import to start from." >&2
  echo "ERROR: check its logs (kubectl logs <pod> -c vc-files) and charon's." >&2
  exit 1
fi

if [ "${VC_IMPORT_ONLY:-false}" = "true" ]; then
  exit 0
fi

# Append the flags charon derived from the proposer config, one per line.
while IFS= read -r flag || [ -n "$flag" ]; do
  if [ -n "$flag" ]; then
    set -- "$@" "$flag"
  fi
done <"$DATA/vc-flags.txt"
# Not echoed: builder URLs in vc-flags.txt can hold credentials.
echo "Starting $CLIENT with the flags in $DATA/vc-flags.txt appended"
exec "$@"
{{- end -}}
