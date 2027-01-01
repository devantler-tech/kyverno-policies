# Kyverno policies

[![Artifact Hub](https://img.shields.io/endpoint?url=https://artifacthub.io/badge/repository/devantler-tech-kyverno-policies)](https://artifacthub.io/packages/search?repo=devantler-tech-kyverno-policies)

Shared, tested Kyverno policies for the devantler-tech platform repositories. This repository is the
single source for policy behavior that would otherwise drift between `platform` and `platform-template`.

Policies are catalogued through the root [`kustomization.yaml`](kustomization.yaml). Adding a policy here
does not deploy it anywhere: each consumer adopts a catalog revision explicitly in a separate, validated
change.

## Try or adopt a policy

```mermaid
flowchart TD
    P["Pin one policy"]
    P --> O["Try offline"]
    P --> A["Adopt"]
    O --> C["Check a manifest"]
    A --> R["Add to your repo"]
    R --> V["Validate"]
    V --> D["Review and deploy"]
```

- [Try offline](#check-your-manifests-without-a-cluster) with `kyverno apply` and your manifest.
- [Adopt a policy](#add-it-to-a-cluster) by referencing the pinned file in your repository's
  `kustomization.yaml`. The cluster changes when you deploy that repository's validated overlay.

## Try a local render

You need Git and [kubectl](https://kubernetes.io/docs/tasks/tools/) with built-in Kustomize.
No Kubernetes context, cloud credentials or running cluster is needed:

```sh
git clone https://github.com/devantler-tech/kyverno-policies.git
cd kyverno-policies
kubectl kustomize .
```

Success is exit 0 and the catalog's policy resources printed as YAML. This checks the Kustomize
build, not behavior fixtures, CRD admission or a live rollout. Do not apply the floating catalog
to a cluster. Consumers pin an immutable revision and choose policies in their own validated change.

## Use one policy

You do not need the whole catalog. Pin a commit, so that a later change here cannot surprise you.

### Check your manifests without a cluster

You need the [Kyverno CLI](https://kyverno.io/docs/subprojects/kyverno-cli/) and a file with a Pod,
here `pod.yaml`:

```sh
rev=6dadc4824a80322f29bdef4d0e405181d8ee7d87
curl -fsSLO "https://raw.githubusercontent.com/devantler-tech/kyverno-policies/$rev/policies/best-practices/disallow-latest-tag-validating-policy.yaml"
kyverno apply disallow-latest-tag-validating-policy.yaml --resource pod.yaml
```

A Pod that runs `nginx:latest` fails with `The mutable latest tag is not allowed; use a versioned image
tag.` and exit code 1.

This policy checks Pods only. A Deployment is not checked: the result is `pass: 0, fail: 0` with exit
code 0, which does not mean that its images are fine. Look at the counts, not only the exit code. In a
cluster, Kyverno checks the Pods that a Deployment creates.

### Add it to a cluster

The cluster needs Kyverno 1.19 or later. Reference the pinned file from your own
`kustomization.yaml`:

```yaml
resources:
  - https://raw.githubusercontent.com/devantler-tech/kyverno-policies/6dadc4824a80322f29bdef4d0e405181d8ee7d87/policies/best-practices/disallow-latest-tag-validating-policy.yaml
```

This policy starts in `Audit` mode: it reports and refuses nothing. When the reports are clean, add this
patch to refuse new violations. It changes every `ValidatingPolicy` in the same `kustomization.yaml`, so
keep policies that must stay in `Audit` mode in another one:

```yaml
patches:
  - target:
      kind: ValidatingPolicy
    patch: |-
      - op: replace
        path: /spec/validationActions
        value: [Deny]
```

Not every policy starts in `Audit` mode, and some need more than Kyverno. Read its row in the
[catalog](#catalog) first.

## Contributing and license

To improve the library, start with [CONTRIBUTING.md](CONTRIBUTING.md). The catalog and behavior
reference below explain what each policy does and what a consumer must supply.

This library is licensed under [Apache-2.0](LICENSE). Some policies are modified versions of the
[Kyverno sample policies](https://github.com/kyverno/policies), which use the same license.

## Catalog

| Policy                                                                                                    | Behavior                                                                                                                   | Prerequisites                                                                                                                     |
|-----------------------------------------------------------------------------------------------------------|----------------------------------------------------------------------------------------------------------------------------|-----------------------------------------------------------------------------------------------------------------------------------|
| [`add-default-limitrange`](policies/best-practices/add-default-limitrange.yaml)                           | Generates a `default-limitrange` LimitRange with per-container request and limit defaults in every namespace               | Kyverno 1.19+ and Kyverno background-controller RBAC for LimitRanges; see [Platform default policies](#platform-default-policies) |
| [`add-ns-quota`](policies/best-practices/add-ns-quota.yaml)                                               | Generates a `default-resourcequota` ResourceQuota bounding requested CPU and memory in every namespace                     | Kyverno 1.19+ and Kyverno background-controller RBAC for ResourceQuotas                                                           |
| [`add-recommended-labels`](policies/best-practices/add-recommended-labels-mutating-policy.yaml)           | Adds missing Kubernetes identity labels to Deployments, StatefulSets, and DaemonSets without replacing authored values     | Kyverno 1.19+ and admission processing that includes the target workload                                                          |
| [`add-resource-defaults`](policies/best-practices/add-resource-defaults.yaml)                             | Defaults missing requests and limits in Pods and workload templates. The same file covers ReplicationControllers.          | Kyverno 1.19+ and admission processing that includes Pods and workload controllers                                                |
| [`audit-privileged-rbac`](policies/security/audit-privileged-rbac.yaml)                                   | Denies wildcard administration, bind, escalate and impersonate grants in Roles and ClusterRoles, with reviewed exceptions. | Kyverno 1.19+, RBAC admission and [reviewed consumer identities](#platform-validation-policies)                                   |
| [`auto-vpa`](policies/best-practices/auto-vpa-generating-policy.yaml)                                     | Generates recommendation-bounded VPAs for Deployments, StatefulSets, and DaemonSets                                        | Kyverno 1.19+, VPA 1.5+ with its CRD/controller, a `metrics.k8s.io` provider, and Kyverno background-controller RBAC for VPAs     |
| [`disable-default-sa-automount`](policies/best-practices/disable-default-sa-automount.yaml)               | Turns off the API token mount on every namespace's `default` ServiceAccount, including existing ones                       | Kyverno 1.19+ and Kyverno background-controller RBAC to update ServiceAccounts                                                    |
| [`disallow-latest-tag`](policies/best-practices/disallow-latest-tag-validating-policy.yaml)               | Audits Pod images that are pinned by neither a tag nor a digest, or that use the mutable `:latest` tag                     | Kyverno 1.19+ and admission/background processing that includes Pods                                                              |
| [`enforce-flux-best-practices`](policies/flux/enforce-flux-best-practices-validating-policy.yaml)         | Validates reliability settings on Flux Kustomizations and HelmReleases                                                     | Kyverno 1.19+ and the Flux Kustomization v1 and HelmRelease v2 CRDs                                                               |
| [`helm-release-enable-tests`](policies/flux/helm-release-enable-tests-mutating-policy.yaml)               | Enables Helm test actions for explicitly labelled Flux HelmReleases                                                        | Kyverno 1.19+, the Flux HelmRelease v2 CRD, and admission filters which permit the target resource                                |
| [`helm-release-install-crds`](policies/flux/helm-release-install-crds-mutating-policy.yaml)               | Creates and replaces chart CRDs for explicitly labelled Flux HelmReleases                                                  | Kyverno 1.19+, the Flux HelmRelease v2 CRD, and admission filters which permit the target resource                                |
| [`helm-release-remediation-retries`](policies/flux/helm-release-remediation-retries-mutating-policy.yaml) | Supplies safe install and upgrade remediation defaults for explicitly labelled Flux HelmReleases                           | Kyverno 1.19+, the Flux HelmRelease v2 CRD, and admission filters which permit the target resource                                |
| [`insert-pod-antiaffinity`](policies/best-practices/insert-pod-antiaffinity.yaml)                         | Adds a preferred node anti-affinity to named Deployments and StatefulSets without an affinity                              | Kyverno 1.19+ and admission processing that includes Deployments and StatefulSets                                                 |
| [`spread-pods`](policies/best-practices/spread-pods.yaml)                                                 | Adds a hard node topology spread constraint to named Deployments and StatefulSets without one                              | Kyverno 1.19+ and admission processing that includes Deployments and StatefulSets                                                 |
| [`validate-host-restrictions`](policies/security/validate-host-restrictions.yaml)                         | Denies hostPath, hostNetwork, hostPID, hostIPC and `hostUsers: true` in a namespace opted into user namespaces             | Kyverno 1.19+, admission processing that includes Pods, and the consumer's infrastructure namespaces patched in                   |
| [`validate-pdb-drain-safe`](policies/best-practices/validate-pdb-drain-safe.yaml)                         | Audits PodDisruptionBudgets that block node drains: any `minAvailable`, or a `maxUnavailable` of zero                      | Kyverno 1.19+ and a consumer `PolicyException` for operator-owned PDBs                                                            |
| [`validate-pod-security`](policies/security/validate-pod-security.yaml)                                   | Denies pods and workload pod templates that override the Pod Security Standards restricted profile                         | Kyverno 1.19+, Pod and workload admission, and a `PolicyException` for infrastructure namespaces                                  |

## Image tag behavior

`disallow-latest-tag` audits every image reference in a Pod's normal, init, and ephemeral containers.
Images must be pinned by an explicit tag after the final path segment or by a digest; a registry port
does not count as a tag. A versioned tag, a versioned tag-plus-digest reference, and a digest-only
reference (the pin format the portfolio's `publish-app` workflow produces) all pass. References with
neither a tag nor a digest fail; `:latest` references fail even when paired with a digest.

The catalog ships it as two `ValidatingPolicy` objects, one per check: `require-image-tag` (a tag or a
digest is present) and `disallow-latest-tag` (the tag is not `latest`). Each audits Pods only, not the
Deployments and other controllers that create them.

The shared policy deliberately contains no namespace exclusions. Consumers own any environment-specific
exceptions and the separately validated decision to promote either check beyond `Audit`. Kyverno's global
resource filters still win, so a filtered Pod remains unreachable by this policy.

## Recommended label behavior

`add-recommended-labels` fills only missing identity labels on Deployments, StatefulSets, and DaemonSets.
It sets `app` and `app.kubernetes.io/name` on workload metadata and
`app.kubernetes.io/name` on the pod template, using the workload name for each added value. A label is
added only when its key is missing, so every explicitly authored value stays unchanged. The catalog ships
it as a `MutatingPolicy`; see
[Migrating the mutate policies to the MutatingPolicy form](#migrating-the-mutate-policies-to-the-mutatingpolicy-form).

The policy excludes `kube-system`, `kube-public`, and `kube-node-lease`. It runs on create and update
admission only, so existing workloads receive missing labels on their next admitted update. Kyverno's
global admission filters still win. A `generateName`-only create is skipped until the API server assigns
the workload name, then a later update can add the labels. Names longer than the 63-character Kubernetes
label-value limit are also skipped rather than turning an otherwise valid workload into an invalid
admission. Consumer-specific exclusions or rollout choices remain in the consumer repository.

## Auto VPA behavior

`auto-vpa` generates and synchronizes a `VerticalPodAutoscaler` for new and existing workloads that
Kyverno processes. The catalog ships it as three `GeneratingPolicy` objects, one per workload kind
(`auto-vpa-deployment`, `auto-vpa-statefulset`, `auto-vpa-daemonset`). Kyverno 1.20 no longer
executes classic `ClusterPolicy`. Consumers moving from a classic auto-vpa policy
follow [Migrating to the GeneratingPolicy form](#migrating-to-the-generatingpolicy-form).

Each generated VPA has a same-namespace `ownerReferences` entry for its target's actual UID.
Kubernetes garbage collection can therefore remove the VPA when that workload is deleted,
independently of Kyverno's synchronization cleanup. No controlling-owner or deletion-blocking
flag is added. A missing, empty or non-string workload UID fails generation; it is never replaced
with a name or a synthetic identity. A replacement workload uses its new UID.

Consumers upgrading an existing GeneratingPolicy must verify owner references on the generated
VPAs after synchronization. A VPA whose target has already disappeared cannot be repaired by
regenerating from that target: inventory these orphans separately and use a reviewed cleanup
that verifies policy provenance, exact VPA identity and a confirmed missing target. Do not delete
manual VPAs or treat a failed target read as absence. This catalog change alone does not clean up
an existing consumer orphan.

| Workload    | Update mode         | Controlled resources | Recommendation bounds     |
|-------------|---------------------|----------------------|---------------------------|
| Deployment  | `InPlaceOrRecreate` | CPU and memory       | `50m`/`64Mi` to `3`/`6Gi` |
| StatefulSet | `Initial`           | CPU and memory       | `50m`/`64Mi` to `3`/`6Gi` |
| DaemonSet   | `InPlaceOrRecreate` | CPU only             | `50m` to `1` CPU          |

Important operating constraints:

- Kyverno's global resource filters still win. A namespace or kind filtered by the Kyverno installation
  will not receive a generated VPA even though the policy itself matches it.
- VPA 1.5+ enables `InPlaceOrRecreate` by default. In-place operation requires Kubernetes 1.33+ with
  `InPlacePodVerticalScaling`; even on a compatible cluster, an infeasible resize can fall back to pod
  recreation. This policy does not override the updater's global minimum-replica guard, and
  PodDisruptionBudgets still govern disruptive updates.
- The generated VPAs set no `updatePolicy.minReplicas`, so the updater's `--min-replicas` flag decides
  which workloads it acts on. Its default is 2, so a single-replica Deployment is resized only when its
  pod is recreated for another reason. Run the updater with `--min-replicas=1` if single-replica
  workloads should be right-sized too.
- `RequestsAndLimits` preserves the authored limit-to-request ratio. `minAllowed` and `maxAllowed` bound
  recommendations and requests, not the proportional limits; workloads need sensible starting ratios and
  a `LimitRange` or admission policy when hard limit ceilings are required.
- StatefulSets use `Initial` to avoid policy-driven eviction of single-writer workloads.
- DaemonSet memory stays workload-owned because one usage histogram covers all replicas; sizing every
  node from the busiest node's memory peak can block cluster scale-down.
- Horizontal autoscaling on CPU or memory conflicts when VPA controls that same resource metric. Exclude
  or adapt those workloads in the consuming repository; custom or external HPA metrics are compatible.
- Consumers must inventory existing VPAs and exclude their targets before adoption. Multiple VPAs matching
  one pod have undefined behavior.
- Exclude workloads that define pod-level `resources`; upstream VPA does not yet support them and its
  container-level recommendation can prevent replacement pods from being admitted.
- Generated VPA names are suffixed with the workload kind (`<name>-deployment`, `<name>-statefulset`,
  `<name>-daemonset`) so a Deployment, StatefulSet, and DaemonSet that legally share one name in a
  namespace each get their own VPA instead of contending for one. When the suffixed name would be longer
  than 253 characters, the workload part is shortened and a 10-digit hash of the full workload name is added
  after the suffix, so every workload still gets a valid VPA and two long names sharing a prefix get
  different ones. A shortened name ends in hex digits and a name that fits ends in the kind, so the two
  can never collide. Names that fit are unchanged. Consumers adopting this from an earlier workload-name-only
  version must clean up the previously generated `<name>` VPAs, which the new rules no longer manage
  (migration/cleanup tracked in
  [issue #2](https://github.com/devantler-tech/kyverno-policies/issues/2)).
- The auto-vpa form needs **Kyverno 1.19 or later**. On 1.18.x, `generateExisting` is accepted but does
  nothing for workloads that already exist
  ([kyverno/kyverno#15722](https://github.com/kyverno/kyverno/issues/15722); fixed for 1.19 by
  [#16041](https://github.com/kyverno/kyverno/pull/16041) and never backported), so existing workloads
  would get no VPA until their next update.

### Migrating to the GeneratingPolicy form

The catalog ships only the `GeneratingPolicy` form of auto-vpa. The complete ownership fixtures
under `tests/auto-vpa-generating-policy-*/generated-vpa.yaml` preserve the names and sizing recorded
in the legacy `tests/auto-vpa/generated-*-vpa.yaml` fixtures and add the workload ownership reference
described above.
A longer-named workload gets no VPA from the classic form, whose name would be longer than 253
characters, and a shortened name from this one. The last catalog revision that still carries the classic
form is
[`44ed118`](https://github.com/devantler-tech/kyverno-policies/blob/44ed11893f4b56cdc5634159a278407ada1bf70e/policies/best-practices/auto-vpa.yaml);
pin it if you need the classic file, or keep your own copy as both current consumers do.

The two forms cannot take over each other's VPAs, so a consumer moves in two separately reconciled
steps and never runs both at once:

- Kyverno labels each generated VPA with the policy that owns it. A `GeneratingPolicy` leaves alone any
  VPA it does not own, without reporting an error, and only creates the ones that are missing.
- Deleting a classic policy whose rules synchronize also deletes the VPAs it generated, unless the rule
  sets `orphanDownstreamOnPolicyDelete: true`. The classic file at catalog revision `44ed118` does not set it.
- While both forms exist, the classic policy keeps rewriting the VPAs it owns, and the new form skips
  them.

If both changes land in one reconcile, the new policies skip the old VPAs, the old policy's cleanup then
deletes them, and they come back only when the background controller next re-scans its policies (by
default up to an hour later).

**Rollout, per cluster:**

1. Confirm the cluster runs Kyverno 1.19.0 or later and meets the prerequisites in the catalog table.
   Inventory every VPA you did not generate with auto-vpa and exclude its target, as for the classic form.
2. Remove the classic auto-vpa policy and let it reconcile. Wait until no VPA labelled
   `generate.kyverno.io/policy-name=auto-vpa` remains. Pods keep their current requests while they have
   no VPA.
3. Reference this catalog's `auto-vpa-generating-policy.yaml` and let it reconcile. Kyverno generates a
   VPA for every existing matching workload straight away.
4. Check that every matching workload has exactly one VPA, labelled with the policy for its kind
   (`auto-vpa-deployment`, `auto-vpa-statefulset` or `auto-vpa-daemonset`).

**Rollback** is the same two steps in reverse: remove the three `GeneratingPolicy` objects and wait until
their VPAs are gone, then re-reference your classic auto-vpa policy (your own copy, or the catalog file at
revision `44ed118`).

A consumer whose own classic copy names VPAs differently (for example without the `-<kind>` suffix) still
follows step 2 first, so that no workload ends up with two VPAs. The migration is tracked in
[issue #1](https://github.com/devantler-tech/kyverno-policies/issues/1), and consumer adoption in
[issue #9](https://github.com/devantler-tech/kyverno-policies/issues/9).

One translation note for anyone extending it: CEL infers a map's value type from its first entry, so
resource literals wrap every value in `dyn(...)`, and fields read off `object` need `string(...)` before
being concatenated.

## Platform validation policies

`validate-pod-security`, `validate-host-restrictions`, `audit-privileged-rbac` and
`validate-pdb-drain-safe` graduated from devantler-tech/platform's own `ValidatingPolicy` copies, with
the same checks, messages, match scope and failure actions (`Deny` for the first three, `Audit` for the
PDB check). `validate-pod-security` is stricter than the platform's copy in two ways: it denies a
capability added back after dropping `ALL` (the restricted profile allows only `NET_BIND_SERVICE`),
and it also matches the `pods/ephemeralcontainers` subresource, through which a debug container is
added to a running Pod. `validate-pdb-drain-safe` also flags a `maxUnavailable` of zero, which the
platform's copy passed.

What moved out is everything specific to one platform: its infrastructure namespaces, its reviewed
controller roles and the operator-owned PDBs it accepts. The catalog copies exclude only what
Kubernetes itself owns, so **a consumer must add its own exclusions before it adopts them**: the
`Deny` policies otherwise refuse that consumer's own infrastructure at admission.

Each policy takes exclusions the way its reports need them:

- **`validate-pod-security` and `validate-pdb-drain-safe`: a `PolicyException`.** Add a
  `policies.kyverno.io/v1` `PolicyException` whose `policyRefs` name the policy and whose
  `matchConditions` select what it exempts. An exempt resource reports `skip`. The platform's own
  exceptions are the examples:
  [pod security](tests/validate-pod-security/consumer-exception.yaml) and
  [drain-safe PDBs](tests/validate-pdb-drain-safe/consumer-exception.yaml). Exclude pods by namespace,
  never by name alone, since any pod can take a name in any namespace.
- **`validate-host-restrictions` and `audit-privileged-rbac`: a patch to the policy's first variable.**
  These evaluate their exclusions inside the policy, so a background scan records a current `pass`
  for an exempt object instead of leaving an earlier failure in its report. Replace
  `/spec/variables/0/expression` with your full list, `excludedNamespaces` for host access and
  `reviewedExclusions` (exact `kind|namespace|name` identities) for RBAC, and keep a `test` operation
  on `/spec/variables/0/name` so the patch fails to apply rather than replacing the wrong variable if
  the catalog ever moves it. Keep the catalog's defaults in your list. The platform's own overlays are
  the examples: [host access](tests/validate-host-restrictions/consumer/kustomization.yaml) and
  [RBAC](tests/audit-privileged-rbac/consumer/kustomization.yaml).

`validate-host-restrictions` also denies an explicit `hostUsers: true` in a namespace labelled
`pod-security.devantler.tech/user-namespaces: enabled`. Pair that label with a mutation that sets
`hostUsers: false` where the field is absent; CloudNativePG instance pods (`cnpg.io/cluster`) are out of
that check's scope.

The tests hold the catalog copies to the platform's decisions twice. `tests/<policy>/kyverno-test.yaml`
runs the platform's fixtures, copied unchanged, against the catalog copy: with the platform's exception
for the two `PolicyException` policies, and without any consumer list for the two patched ones, where
the platform-only exemptions are expected to fail. `tests/<policy>-catalog-scope` holds the two
`PolicyException` policies to their own scope without an exception. `scripts/test-policy-catalog.sh` renders the two
example overlays and runs the platform's own test cases against them unchanged
(`tests/<policy>/consumer-parity-test.yaml`), and checks that the same cases fail without the overlay.

## Platform default policies

`add-default-limitrange`, `add-ns-quota`, `add-resource-defaults`, `disable-default-sa-automount`,
`insert-pod-antiaffinity` and `spread-pods` graduated from devantler-tech/platform's classic policies as
CEL kinds. Each port reproduces the platform's **rendered** policy (its patches applied), not the
upstream sample some of them started from, so for example `spread-pods` acts on every named workload:
the platform's patches removed the sample's `distributed: required` opt-in. When they were ported, each
was run with `kyverno apply` beside the platform's rendered classic policy on the fixtures under
`tests/`, and every resource ended in the same state, except that the classic CLI moved a patched
container ahead of its siblings where `add-resource-defaults` keeps the authored order.

What a consumer sets:

| Policy                                                                                                       | Values (the policy's first variable)                                      | Defaults                                                                                                          |
|--------------------------------------------------------------------------------------------------------------|---------------------------------------------------------------------------|-------------------------------------------------------------------------------------------------------------------|
| `add-default-limitrange`                                                                                     | `limits`: the LimitRange's `default` and `defaultRequest`                 | limit 500m CPU / 512Mi, request 15m CPU / 128Mi                                                                   |
| `add-ns-quota`                                                                                               | `hard`: the ResourceQuota's `spec.hard`                                   | `requests.cpu: "8"`, `requests.memory: 16Gi`; requests only, so an autoscaler that raises limits is never refused |
| `add-resource-defaults` (and its `add-resource-defaults-replicationcontrollers` companion; patch both alike) | `defaults`: the `requests` and `limits` added to a container without them | the LimitRange defaults above                                                                                     |

Replace `/spec/variables/0/expression` to change them, with a `test` operation on
`/spec/variables/0/name` so the patch fails to apply if the catalog ever moves the variable. Every one of
the six skips only the namespaces Kubernetes owns (`kube-system`, `kube-public`, `kube-node-lease`; the
generate policies also skip a terminating namespace). Add your own exclusions as one more
`matchCondition` (`op: add`, `path: /spec/matchConditions/-`), for example
`!(object.metadata.name in ['flux-system'])` on a generate policy, whose trigger is the Namespace, or
`!(object.metadata.?namespace.orValue('') in ['flux-system'])` on the others.

**Switching over from a classic copy, per policy:**

- **The generate policies** create objects with the platform's names (`default-limitrange`,
  `default-resourcequota`). As with auto-vpa, never run both forms at once: remove the classic policy
  first and let it reconcile (a synchronizing classic rule deletes what it generated unless it sets
  `orphanDownstreamOnPolicyDelete: true`), then reference the catalog policy, which generates for every
  existing namespace straight away. A namespace has no LimitRange or quota in between, so new pods there
  get no defaults for that window.
- **The mutate policies** can overlap safely: each adds a value only where it is missing, so a second
  policy finds nothing left to add, and `disable-default-sa-automount` sets the same `false` either way.
  Reference the catalog policy, check it reports, then remove the classic one.

`disable-default-sa-automount` also updates existing default ServiceAccounts in the background, so
Kyverno's background controller needs permission to update ServiceAccounts, as for the classic
`mutateExistingOnPolicyUpdate`.

## Validate changes

Follow the [contribution guide](CONTRIBUTING.md#validate-your-change) for prerequisites and the
complete local baseline, including the pinned Kyverno CLI and retired-link validator. The
repository's [validation contract](AGENTS.md#validation) is authoritative if checks change.

`kyverno test .` runs every policy's declarative behavior fixture, discovered recursively;
`test-policy-catalog.sh` asserts the structural invariants those fixtures cannot express. One of them
is that the root catalog registers only `policies.kyverno.io/v1` policies, so a classic `kyverno.io`
policy cannot return to the catalog under any name.

The generated-resource fixtures assert the exact VPA target, update mode, controlled resources, and
bounds for each workload kind. An unmatched Job assertion verifies the policy does not generate outside
its documented scope.

## Flux best-practices behavior

`enforce-flux-best-practices` applies an opinionated reliability baseline that requires every matching
resource to declare its reconciliation and remediation controls explicitly:

- Kustomizations set non-empty `interval`, `timeout`, and `retryInterval` values, enable `prune` and
  `wait`, and name their source reference.
- HelmReleases set non-empty `interval` and `timeout` values. Install and upgrade each either use at
  least one remediation retry (`-1` for unlimited retries) or explicitly select Flux's
  `RetryOnFailure` strategy; upgrade remediation also enables `remediateLastFailure`.

The catalog ships it as four `ValidatingPolicy` objects, one per check: `kustomization-recommended-settings`,
`helmrelease-reconciliation-settings`, `helmrelease-install-failure-handling` and
`helmrelease-upgrade-failure-handling`.

The shared policy deliberately has no environment-specific exclusions. Each check sets
`validationActions: [Audit]`, so consumers own both their exclusions and the separately validated
rollout to `Deny`, which they can choose per check. The fixtures prove both valid and invalid resources,
including that a `flux-system/flux-system` Kustomization is not silently exempted by the reusable policy.
They also prove that legacy HelmRelease beta objects and a nonmatching Flux source remain untouched.

## Migrating the validate policies to the ValidatingPolicy form

The catalog registers the `ValidatingPolicy` form of `disallow-latest-tag` and
`enforce-flux-best-practices`. CI runs the fixtures with Kyverno 1.20.

Each classic rule became one `ValidatingPolicy` with the rule's name, match scope, check and message.
The tests compare each policy's full report with the checked fixtures. The report expectations match
the classic rules' results and messages on the same inputs. One policy
per rule keeps two classic behaviours: a `ValidatingPolicy` reports only its first failing check, so one
policy with several checks would report one finding where the classic policy reports one per rule, and
`validationActions` applies to a whole policy, so it could not be `Deny` for one rule and `Audit` for
another.

What changes for a consumer:

- **Reports.** The CLI names the former rule in the `policy` field. For example, Kyverno 1.20
  reports `policy: require-image-tag, rule: validation` for the image-tag requirement.
  Update any alert, dashboard or query that filters on the old names.
- **Exclusions and enforcement.** Classic exclusions and `failureAction` patches do not apply to the new
  kind. Patch each `ValidatingPolicy` instead: `spec.validationActions` for `Deny`, and
  `spec.matchConstraints` (`namespaceSelector`, `excludeResourceRules`) or `spec.matchConditions` for
  exclusions. A Kustomize patch target name is a regular expression, so one patch can cover several
  policies, for example `name: "(require-image-tag|disallow-latest-tag)"`. A classic `kyverno.io`
  `PolicyException` does not cover the new kind; use a `policies.kyverno.io/v1` `PolicyException` whose
  `policyRefs` name the `ValidatingPolicy`.
- **Existing resources.** Each policy sets `evaluation.background.enabled: true`, the field Kyverno uses
  to apply a `ValidatingPolicy` to existing resources during a background scan, as the classic policies'
  `background: true` does.

**Rollout, per cluster:**

1. Confirm the cluster runs Kyverno 1.19.0 or later.
2. Reference the `ValidatingPolicy` files and move your exclusions and any `Deny` choice onto them as
   patches. While both forms are applied, every finding is reported twice, once under each form's names.
3. Check that the new policies report the findings the classic policies reported, then remove the classic
   policies.

**Rollback on Kyverno 1.19.** Restore your previously pinned policy with its patches, then remove the
`ValidatingPolicy` objects. The [classic catalog revision][classic-catalog] contains the policies,
fixtures, and the Kyverno 1.19 test workflow. A cluster on Kyverno 1.20 needs a supported engine
downgrade before it can enforce a classic policy again.

## Migrating the mutate policies to the MutatingPolicy form

The catalog registers the `MutatingPolicy` form of `add-recommended-labels`,
`helm-release-enable-tests`, `helm-release-install-crds` and `helm-release-remediation-retries`. Each
keeps its classic policy's name.

The tests check the expected final contents for each fixture, including the resources a policy must
leave unchanged. The policies act only on create and update admission requests.

What changes for a consumer:

- **Exclusions.** Classic `exclude` blocks and patches to classic rules do not apply to the new kind.
  Patch each `MutatingPolicy` instead, through `spec.matchConstraints` (`namespaceSelector`,
  `excludeResourceRules`) or an extra entry in `spec.matchConditions`. A classic `kyverno.io`
  `PolicyException` does not cover the new kind; use a `policies.kyverno.io/v1` `PolicyException` whose
  `policyRefs` name the `MutatingPolicy`.
- **Opt-in labels and defaults** are unchanged, so labelled HelmReleases and workloads need no edit.

**Rollout, per cluster:**

1. Confirm the cluster runs Kyverno 1.19.0 or later.
2. Reference the `MutatingPolicy` files and move your exclusions onto them as patches. While both forms
   are applied, a request passes through both. That is harmless: the two forms set the same values, and
   each only fills in what is missing or sets a value the other already set.
3. Remove the classic policies.

**Rollback on Kyverno 1.19.** Restore your previously pinned policy with its patches, then remove the
`MutatingPolicy` objects. The [classic catalog revision][classic-catalog] is available for rollback.

[classic-catalog]: https://github.com/devantler-tech/kyverno-policies/tree/ea9e7a86ce7570a03a1e0a0b16cba8a4fa669f84

## Helm test opt-in behavior

`helm-release-enable-tests` sets `spec.test.enable: true` on a Flux HelmRelease v2 only when the resource
has this label:

```yaml
metadata:
  labels:
    helm.toolkit.fluxcd.io/helm-test: enabled
```

Unlabelled resources, other label values, legacy HelmRelease beta objects, and non-HelmRelease resources
remain unchanged. The policy deliberately overrides an authored `enable: false` for an
opted-in resource while preserving sibling test settings such as `timeout`, `ignoreFailures`, and
`filters`.

This is an admission mutation, not a mutation of existing resources. A HelmRelease that already exists when a
consumer adopts the policy must pass through a subsequent create or update admission request before the
mutation applies. Kyverno's global admission filters still win, so a filtered HelmRelease remains
unreachable by this policy. Enabling Helm tests makes test failures participate in the Helm action's
remediation by default. `spec.test.ignoreFailures` supplies the shared default for whether failures affect
readiness, but install- and upgrade-specific `remediation.ignoreTestFailures` values override it for their
respective actions. The shared policy contains no environment-specific exclusions.

Consumers replacing a local policy with the same name should pin an immutable catalog revision, remove
the local definition without overlapping ownership, validate every affected overlay, and reapply opted-in
HelmReleases when immediate activation is required.

## Helm CRD lifecycle opt-in behavior

`helm-release-install-crds` sets both `spec.install.crds` and `spec.upgrade.crds` to `CreateReplace` on a
Flux HelmRelease v2 only when the resource has this label:

```yaml
metadata:
  labels:
    helm.toolkit.fluxcd.io/crds: enabled
```

Unlabelled resources, other label values, legacy HelmRelease beta objects, and non-HelmRelease resources
remain unchanged. The policy deliberately overrides existing CRD strategies for an
opted-in resource while preserving sibling install and upgrade settings such as remediation retries.

This is an admission mutation, not a mutation of existing resources. A HelmRelease that already exists when a
consumer adopts the policy must pass through a subsequent create or update admission request before the
mutation applies. Kyverno's global admission filters still win, so a filtered HelmRelease remains
unreachable by this policy. Consumers own chart compatibility with replacing existing CRDs and should opt
in only where chart-managed CRD upgrades are intended. The shared policy contains no environment-specific
exclusions.

Flux must also be authorized to carry out the requested CRD lifecycle. When helm-controller impersonation
is enabled through `spec.serviceAccountName` or a controller-wide default, grant that effective service
account least-privilege cluster-scoped access to read, create, and update
`customresourcedefinitions.apiextensions.k8s.io`. Admission can succeed while reconciliation fails if that
permission is missing; this policy does not require or justify granting blanket `cluster-admin` access.

## Helm remediation defaults opt-in behavior

`helm-release-remediation-retries` adds missing `retries: -1` and `remediateLastFailure: true` leaves to
both `spec.install.remediation` and `spec.upgrade.remediation` on a Flux HelmRelease v2 only when the
resource has this label:

```yaml
metadata:
  labels:
    helm.toolkit.fluxcd.io/remediation: enabled
```

The `-1` retries value makes Flux retry the failed install or upgrade action without a finite limit,
performing the configured remediation between attempts. Existing values, including `0`, `false`, finite
retry counts, and authored `-1` values, remain authoritative because the policy adds only absent scalar
leaves. Install and upgrade settings are handled independently, and their other action, strategy, and
remediation fields are preserved.

An action with an explicit `retries: 0` is also left entirely unchanged. This preserves Flux's default
`remediateLastFailure: false` when the author omits that boolean, avoiding an unexpected uninstall or
rollback after the first failed action.

An action whose `strategy.name` is explicitly `RetryOnFailure` is left entirely unchanged because that
strategy has its own retry behavior and does not use the remediation block in the same way.
`RemediateOnFailure`, a missing strategy, and future strategy values continue through the normal
add-if-absent defaults; the policy does not reject or overwrite them.

With unlimited retries, Flux never reaches a final retry, so `remediateLastFailure: true` remains inert
unless an author later supplies a finite retry count. If helm-controller enables its
`DefaultToRetryOnFailure` feature gate, an omitted strategy can behave as `RetryOnFailure` even though
the admission object does not say so; the added remediation fields remain inert in that case. Authors
who want the policy to skip an action entirely should select `RetryOnFailure` explicitly.

This is an admission mutation, not a mutation of existing resources. A HelmRelease that already exists when a
consumer adopts the policy must pass through a subsequent create or update admission request before the
defaults apply. Future updates continue to add any still-missing default leaves without changing values
the workload author has since supplied. Kyverno's global admission resource filters still win, so a
filtered HelmRelease remains unreachable by this policy. Unlabelled resources, other label values,
legacy HelmRelease beta objects, and non-HelmRelease resources remain unchanged. The shared policy
contains no environment-specific exclusions.
