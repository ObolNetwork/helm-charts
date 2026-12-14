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
{{- with .Values.validatorClient.externalSigner -}}
{{- if .enabled -}}
{{- if ne $currentType "lighthouse" -}}
{{- fail (printf "ERROR: validatorClient.externalSigner supports validatorClient.type=lighthouse only (got '%s')." $currentType) -}}
{{- end -}}
{{- if not (hasPrefix "https://" .url) -}}
{{- fail "ERROR: validatorClient.externalSigner.url must be an https:// URL." -}}
{{- end -}}
{{- if not .publicKeys -}}
{{- fail "ERROR: validatorClient.externalSigner.publicKeys must list this node's public key shares." -}}
{{- end -}}
{{- range .publicKeys -}}
{{- if not (regexMatch "^0x[0-9a-fA-F]{96}$" (toString .)) -}}
{{- fail (printf "ERROR: validatorClient.externalSigner.publicKeys entry %q is not a 0x-prefixed 48-byte BLS public key." (toString .)) -}}
{{- end -}}
{{- end -}}
{{- if not .secretName -}}
{{- fail "ERROR: validatorClient.externalSigner.secretName is required (it holds ca.crt)." -}}
{{- end -}}
{{- end -}}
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
Charon image tag: .Values.image.tag if set, else the chart's pin for the network.
Hoodi forks to Gloas at epoch 143616 (2026-12-15 19:12:24 UTC); every node of a
hoodi cluster must run charon v2.0.0-rc5 or newer by then (pinned: rc6). Sepolia
has already forked to Gloas, which charon v1 doesn't support, so it gets the same
pin. Charon v2 is a release candidate, so mainnet stays on v1.11.4.
*/}}
{{- define "dv-pod.charonImageTag" -}}
{{- if .Values.image.tag -}}
{{- .Values.image.tag -}}
{{- else if has .Values.network (list "hoodi" "sepolia") -}}
v2.0.0-rc6
{{- else -}}
v1.11.4
{{- end -}}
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
Default Lighthouse VC tag: its first release that schedules hoodi's Gloas fork is a
release candidate, so pin it on hoodi only.
*/}}
{{- define "dv-pod.lighthouseDefaultTag" -}}
{{- if eq .Values.network "hoodi" -}}v8.4.0-rc.1{{- else -}}v8.3.3{{- end -}}
{{- end -}}

{{/*
Charon on hoodi and sepolia must be v2: a v1 tag there (typically an old image.tag kept
by `helm upgrade --reuse-values` or a GitOps copy of the 0.24 defaults) can't follow
Gloas. And charon v2 removed --p2p-allowlist/--p2p-denylist; it refuses to start with
them. On hoodi and sepolia any tag that isn't v1.x (a digest, a commit tag) counts as v2;
elsewhere only an explicit v2.x tag does, since a mainnet v1 image may use another tag.
*/}}
{{- define "dv-pod.validateCharonV2Flags" -}}
{{- $tag := include "dv-pod.charonImageTag" . -}}
{{- $v1 := hasPrefix "v1." $tag -}}
{{- $gloasNet := has .Values.network (list "hoodi" "sepolia") -}}
{{- if and $v1 $gloasNet -}}
{{- fail (printf "ERROR: %s needs charon v2 (v2.0.0-rc5 or newer on hoodi before its Gloas fork on 2026-12-15), but image.tag resolves to %s, likely kept by `helm upgrade --reuse-values`. Unset image.tag, or upgrade with --reset-then-reuse-values." .Values.network $tag) -}}
{{- end -}}
{{- $v2 := or (hasPrefix "v2." $tag) (and $gloasNet (not $v1)) -}}
{{- if and $v2 (or .Values.charon.p2pAllowlist .Values.charon.p2pDenylist) -}}
{{- fail "ERROR: charon.p2pAllowlist and charon.p2pDenylist were removed in charon v2 (the default on hoodi and sepolia). Unset them." -}}
{{- end -}}
{{- end -}}

