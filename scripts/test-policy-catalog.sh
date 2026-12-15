#!/usr/bin/env bash

set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

assert_equal() {
  local actual="$1"
  local expected="$2"
  local message="$3"

  if [[ "${actual}" != "${expected}" ]]; then
    echo "FAIL: ${message} (expected ${expected}, got ${actual})" >&2
    exit 1
  fi
}

# Each former rule has its own ValidatingPolicy so consumers can set Audit or Deny per check.
# Compare the full reports, including the absence of results for resources outside each check.
cel_image_tag_policy="${repo_root}/policies/best-practices/disallow-latest-tag-validating-policy.yaml"
cel_flux_policy="${repo_root}/policies/flux/enforce-flux-best-practices-validating-policy.yaml"

report_results() {
  local policy_file="$1"
  local resource_file="$2"
  local report
  local status=0

  # Exit 1 means a fixture failed a rule, which the fixtures do on purpose. Any other
  # non-zero status is a CLI failure.
  report="$(kyverno apply "${policy_file}" --resource "${resource_file}" \
    --policy-report --remove-color)" || status=$?
  if [[ "${status}" -gt 1 ]]; then
    echo "FAIL: kyverno apply ${policy_file} exited ${status}" >&2
    exit 1
  fi

  printf '%s\n' "${report}" | yq -r '.results[] |
    .policy + " " + (.resources[0].namespace // "") + "/" + .resources[0].name +
      " " + .result + ((select(.result == "fail") | " " + .message) // "")' |
    LC_ALL=C sort
}

assert_validating_policy() {
  local label="$1"
  local cel_file="$2"
  local resource_file="$3"
  local expected_report="$4"
  local catalog_path="${cel_file#"${repo_root}/"}"
  local cel_results

  if [[ ! -f "${cel_file}" ]]; then
    echo "FAIL: shared catalog is missing ${catalog_path}" >&2
    exit 1
  fi

  assert_equal "$(yq --no-doc '.apiVersion + " " + .kind' "${cel_file}" | sort -u)" \
    "policies.kyverno.io/v1 ValidatingPolicy" \
    "every ${label} policy must be a policies.kyverno.io/v1 ValidatingPolicy"
  assert_equal "$(yq --no-doc '.metadata.name' "${cel_file}" | sort | paste -sd, -)" \
    "$(awk '{print $1}' "${expected_report}" | sort -u | paste -sd, -)" \
    "the ${label} ValidatingPolicies must keep every expected policy name exactly once"
  assert_equal "$(yq --no-doc '.metadata.annotations."policies.kyverno.io/minversion"' \
    "${cel_file}" | sort -u)" "1.19.0" \
    "every ${label} ValidatingPolicy must declare the Kyverno 1.19.0 floor"
  assert_equal "$(yq --no-doc '.spec.validationActions | join(",")' "${cel_file}" | sort -u)" \
    "Audit" \
    "every ${label} ValidatingPolicy must default to Audit only"
  assert_equal "$(yq --no-doc '.spec.evaluation.background.enabled' "${cel_file}" | sort -u)" \
    "true" \
    "every ${label} ValidatingPolicy must evaluate existing resources"
  assert_equal "$(yq --no-doc '.spec.validations | length' "${cel_file}" | sort -u)" "1" \
    "every ${label} ValidatingPolicy must carry exactly one validation"
  assert_equal "$(yq --no-doc '.spec.matchConstraints.resourceRules[].operations | join(",")' \
    "${cel_file}" | sort -u)" "CREATE,UPDATE" \
    "every ${label} ValidatingPolicy must match create and update requests"
  assert_equal "$(yq --no-doc '[.. | select(tag == "!!map") | select(
    has("matchConditions") or has("excludeResourceRules") or
    has("namespaceSelector") or has("objectSelector")
  )] | length' "${cel_file}" | sort -u)" "0" \
    "the ${label} ValidatingPolicies must leave environment exclusions to consumers"
  assert_equal "$(CATALOG_PATH="${catalog_path}" yq '[.resources[] |
    select(. == env(CATALOG_PATH))] | length' "${repo_root}/kustomization.yaml")" "1" \
    "the ${label} ValidatingPolicies must be registered exactly once"

  if ! grep -Fq "${catalog_path}" "${repo_root}/README.md"; then
    echo "FAIL: README catalog is missing ${catalog_path}" >&2
    exit 1
  fi

  cel_results="$(report_results "${cel_file}" "${resource_file}")"
  if [[ -z "${cel_results}" ]]; then
    echo "FAIL: the ${label} policy produced no report results" >&2
    exit 1
  fi

  if ! diff -u "${expected_report}" <(printf '%s\n' "${cel_results}"); then
    echo "FAIL: the ${label} policy report differs from the expected results" >&2
    exit 1
  fi
}

assert_validating_policy "image-tag" "${cel_image_tag_policy}" \
  "${repo_root}/tests/disallow-latest-tag/resources.yaml" \
  "${repo_root}/tests/disallow-latest-tag-validating-policy/expected-report.txt"
assert_validating_policy "Flux best-practices" "${cel_flux_policy}" \
  "${repo_root}/tests/enforce-flux-best-practices/resources.yaml" \
  "${repo_root}/tests/enforce-flux-best-practices-validating-policy/expected-report.txt"

# The classic image-tag policy turns autogen off, so Kyverno evaluates Pods only and not the
# Deployments and other controllers that create them. A ValidatingPolicy autogenerates for
# Pod controllers unless its controller list is set and empty.
assert_equal "$(yq --no-doc '.spec.autogen.podControllers.controllers | (tag) + " " + (length | tostring)' \
  "${cel_image_tag_policy}" | sort -u)" "!!seq 0" \
  "every image-tag ValidatingPolicy must disable Pod-controller autogen"

# The declarative tests check each expected patch. Compare the remaining fixture resources
# before and after admission to catch policies that start mutating more objects than intended.

# Prints every resource in a fixture file as it leaves admission through a policy file: one
# key-sorted YAML stream, ordered by kind, namespace and name. `kyverno apply --output-dir` writes
# each resource a policy in the file evaluated and leaves out one it did not match at all, so a
# resource missing from that directory is read from the fixture file unchanged.
admitted_resources() {
  local policy_file="$1"
  local resource_file="$2"
  local output_dir
  local cli_errors
  local admitted=()
  local file
  local status=0

  output_dir="$(mktemp -d)"
  cli_errors="$(kyverno apply "${policy_file}" --resource "${resource_file}" \
    --output-dir "${output_dir}" --remove-color 2>&1 >/dev/null)" || status=$?
  if [[ "${status}" -ne 0 ]]; then
    rm -rf "${output_dir}"
    echo "FAIL: kyverno apply ${policy_file} exited ${status}:" >&2
    printf '%s\n' "${cli_errors}" >&2
    exit 1
  fi

  # A policy file that matches no fixture resource leaves the directory empty, and then every
  # resource is read from the fixture file.
  for file in "${output_dir}"/*; do
    if [[ -f "${file}" ]]; then
      admitted+=("${file}")
    fi
  done

  yq ea -P '[.] | map(select(. != null)) |
    group_by(.kind + "/" + (.metadata.namespace // "") + "/" +
      (.metadata.name // .metadata.generateName // "")) |
    map(.[-1]) | .[] | sort_keys(..) | split_doc' \
    "${resource_file}" ${admitted[@]+"${admitted[@]}"} || status=$?
  rm -rf "${output_dir}"
  if [[ "${status}" -ne 0 ]]; then
    echo "FAIL: could not read the resources ${policy_file} admitted" >&2
    exit 1
  fi
}

unasserted_resources() {
  local tested_resources="$1"
  TESTED_RESOURCES="${tested_resources}" yq -o=json "select(. != null) |
    ((.metadata.namespace // \"\") + \"/\" + (.metadata.name // .metadata.generateName // \"\")) as \$identity |
    select(env(TESTED_RESOURCES) | any_c(. == \$identity) | not)"
}

assert_mutating_policy() {
  local policy_name="$1"
  local category="$2"
  local mp_file="${repo_root}/policies/${category}/${policy_name}-mutating-policy.yaml"
  local resource_file="${repo_root}/tests/${policy_name}/resources.yaml"
  local test_file="${repo_root}/tests/${policy_name}-mutating-policy/kyverno-test.yaml"
  local catalog_path="${mp_file#"${repo_root}/"}"
  local tested_resources
  local unchanged
  local admitted

  if [[ ! -f "${mp_file}" ]]; then
    echo "FAIL: shared catalog is missing ${catalog_path}" >&2
    exit 1
  fi

  assert_equal "$(yq --no-doc '.apiVersion + " " + .kind' "${mp_file}" | sort -u)" \
    "policies.kyverno.io/v1 MutatingPolicy" \
    "the ${policy_name} policy must be a policies.kyverno.io/v1 MutatingPolicy"
  assert_equal "$(yq --no-doc '.metadata.name' "${mp_file}")" \
    "${policy_name}" \
    "the MutatingPolicy must keep the expected name"
  assert_equal "$(yq --no-doc '.metadata.annotations."policies.kyverno.io/minversion"' \
    "${mp_file}")" "1.19.0" \
    "the ${policy_name} MutatingPolicy must declare the Kyverno 1.19.0 floor"
  assert_equal "$(yq --no-doc '.spec.evaluation.background.enabled' "${mp_file}")" "false" \
    "the ${policy_name} MutatingPolicy must be admission-only"
  assert_equal "$(yq --no-doc '.spec.evaluation.mutateExisting.enabled // false' "${mp_file}")" \
    "false" \
    "the ${policy_name} MutatingPolicy must not mutate existing resources"
  assert_equal "$(yq --no-doc '[.spec.matchConstraints.resourceRules[].operations | join(",")] |
    unique | join(" ")' "${mp_file}")" "CREATE,UPDATE" \
    "the ${policy_name} MutatingPolicy must match create and update requests"
  assert_equal "$(CATALOG_PATH="${catalog_path}" yq '[.resources[] |
    select(. == env(CATALOG_PATH))] | length' "${repo_root}/kustomization.yaml")" "1" \
    "the ${policy_name} MutatingPolicy must be registered exactly once"

  if ! grep -Fq "${catalog_path}" "${repo_root}/README.md"; then
    echo "FAIL: README catalog is missing ${catalog_path}" >&2
    exit 1
  fi

  tested_resources="$(yq -o=json -I0 '[.results[] | select(.result == "pass" and
    (.patchedResources | tag == "!!str")) | .resources[]]' "${test_file}")"
  if [[ "${tested_resources}" == "[]" ]]; then
    echo "FAIL: the ${policy_name} policy has no fixtures with expected patches" >&2
    exit 1
  fi

  unchanged="$(yq ea -P '[.] |
    group_by(.kind + "/" + (.metadata.namespace // "") + "/" +
      (.metadata.name // .metadata.generateName // "")) |
    map(.[-1]) | .[] | sort_keys(..) | split_doc' "${resource_file}" |
    unasserted_resources "${tested_resources}")"
  admitted="$(admitted_resources "${mp_file}" "${resource_file}" |
    unasserted_resources "${tested_resources}")"

  if [[ -z "${unchanged}" ]]; then
    echo "FAIL: the ${policy_name} policy has no outside-scope fixtures" >&2
    exit 1
  fi

  if ! diff -u <(printf '%s\n' "${unchanged}") <(printf '%s\n' "${admitted}"); then
    echo "FAIL: the ${policy_name} MutatingPolicy changed a fixture without an expected patch" >&2
    exit 1
  fi
}

assert_mutating_policy add-recommended-labels best-practices
assert_mutating_policy helm-release-enable-tests flux
assert_mutating_policy helm-release-install-crds flux
assert_mutating_policy helm-release-remediation-retries flux

# Every object the root catalog registers must be a policies.kyverno.io/v1 kind (issue #52).
# Kyverno 1.20 no longer executes the classic kyverno.io kinds.
#
# Prints each object in a YAML stream whose apiVersion is not policies.kyverno.io/v1.
not_cel_policy_objects() {
  yq --no-doc 'select(.apiVersion != "policies.kyverno.io/v1") |
    .apiVersion + " " + .kind + "/" + .metadata.name'
}

catalog_render="$(kubectl kustomize "${repo_root}")"
catalog_object_count="$(printf '%s\n' "${catalog_render}" | yq --no-doc '.kind' | awk 'NF {n++} END {print n + 0}')"
if [[ "${catalog_object_count}" -eq 0 ]]; then
  echo "FAIL: the rendered root catalog holds no objects to check" >&2
  exit 1
fi

catalog_not_cel="$(printf '%s\n' "${catalog_render}" | not_cel_policy_objects)"
if [[ -n "${catalog_not_cel}" ]]; then
  echo "FAIL: the root catalog registers objects that are not policies.kyverno.io/v1 kinds:" >&2
  printf '%s\n' "${catalog_not_cel}" >&2
  exit 1
fi

# A synthetic policy verifies that the check rejects classic objects.
legacy_policy='{"apiVersion":"kyverno.io/v1","kind":"ClusterPolicy","metadata":{"name":"classic-fixture"}}'
assert_equal "$(printf '%s\n' "${legacy_policy}" | not_cel_policy_objects)" \
  "kyverno.io/v1 ClusterPolicy/classic-fixture" \
  "the catalog kind check must report a classic ClusterPolicy"

# The Helm opt-in label must be read from the INCOMING object, as the classic selector reads it.
# A matchConstraints objectSelector also matches when only the stored object carries the label,
# so an update that removes the label would still be mutated. The CLI sets the old object to the
# new one, so no fixture can show that update; this pins the shape instead.
for policy_label in helm-release-enable-tests:helm-test helm-release-install-crds:crds \
  helm-release-remediation-retries:remediation; do
  helm_mp="${repo_root}/policies/flux/${policy_label%:*}-mutating-policy.yaml"
  opt_in_key="helm.toolkit.fluxcd.io/${policy_label#*:}"
  assert_equal "$(yq '[.. | select(tag == "!!map") | select(has("objectSelector"))] | length' \
    "${helm_mp}")" "0" \
    "$(basename "${helm_mp}") must not select its opt-in label with an objectSelector"
  assert_equal "$(yq '.spec.matchConditions | length' "${helm_mp}")" "1" \
    "$(basename "${helm_mp}") must have exactly one match condition, the opt-in label"
  assert_equal "$(yq '.spec.matchConditions[0].expression' "${helm_mp}")" \
    "object.metadata.?labels[?'${opt_in_key}'].orValue('') == 'enabled'" \
    "$(basename "${helm_mp}") must read the opt-in label from the incoming object"
done

# The GeneratingPolicy auto-vpa and a classic auto-vpa ClusterPolicy generate a
# VerticalPodAutoscaler under the SAME name for the SAME workload, so two registered forms
# would contend for one object on every consumer cluster, and no registered form would
# silently drop auto-vpa entirely. The catalog ships exactly one form: the GeneratingPolicy.
# Consumers that still need the deprecated classic form keep their own copy or pin catalog
# revision 44ed118 (README, "Migrating to the GeneratingPolicy form").
ported_vpa_policy="${repo_root}/policies/best-practices/auto-vpa-generating-policy.yaml"

if [[ ! -f "${ported_vpa_policy}" ]]; then
  echo "FAIL: shared catalog is missing policies/best-practices/auto-vpa-generating-policy.yaml" >&2
  exit 1
fi

if [[ -e "${repo_root}/policies/best-practices/auto-vpa.yaml" ]]; then
  echo "FAIL: the classic auto-vpa ClusterPolicy must not be shipped beside the GeneratingPolicy form" >&2
  exit 1
fi

classic_vpa_registered="$(
  yq '[.resources[] | select(. == "policies/best-practices/auto-vpa.yaml")] | length' \
    "${repo_root}/kustomization.yaml"
)"
ported_vpa_registered="$(
  yq '[.resources[] | select(. == "policies/best-practices/auto-vpa-generating-policy.yaml")] | length' \
    "${repo_root}/kustomization.yaml"
)"

if [[ "${classic_vpa_registered}" -gt 0 && "${ported_vpa_registered}" -gt 0 ]]; then
  echo "FAIL: classic and GeneratingPolicy auto-vpa must not both be registered" >&2
  exit 1
fi

if [[ "${classic_vpa_registered}" -eq 0 && "${ported_vpa_registered}" -eq 0 ]]; then
  echo "FAIL: the catalog must register exactly one auto-vpa form" >&2
  exit 1
fi

# Issue #1 made the GeneratingPolicy form the catalog's auto-vpa. Pin that decision so an
# accidental re-registration of the deprecated ClusterPolicy form fails here instead of
# reaching consumers.
if [[ "${ported_vpa_registered}" -ne 1 ]]; then
  echo "FAIL: the GeneratingPolicy auto-vpa must be the registered form, exactly once" >&2
  exit 1
fi

# generateExisting only covers pre-existing workloads from Kyverno 1.19.0 (kyverno/kyverno#15722),
# so every ported policy must declare that floor; CI then holds the pinned CLI at or above it.
ported_vpa_floor_count="$(
  yq --no-doc '[select(.metadata.annotations."policies.kyverno.io/minversion" == "1.19.0")] | length' \
    "${ported_vpa_policy}" | awk '{s+=$1} END {print s}'
)"

if [[ "${ported_vpa_floor_count}" -ne 3 ]]; then
  echo "FAIL: every ported auto-vpa policy must declare policies.kyverno.io/minversion 1.19.0" >&2
  exit 1
fi

ported_vpa_policy_count="$(yq --no-doc '.metadata.name' "${ported_vpa_policy}" | wc -l | tr -d ' ')"

if [[ "${ported_vpa_policy_count}" -ne 3 ]]; then
  echo "FAIL: ported auto-vpa must define one GeneratingPolicy per workload kind" >&2
  exit 1
fi

# The ported policies must use the graduated API: v1alpha1 is marked deprecated on the
# GeneratingPolicy CRD at the catalog's 1.18 floor (still served there, but scheduled to
# disappear), so only policies.kyverno.io/v1 keeps the catalog forward-compatible.
ported_vpa_v1_count="$(
  yq --no-doc '[select(.apiVersion == "policies.kyverno.io/v1")] | length' \
    "${ported_vpa_policy}" | awk '{s+=$1} END {print s}'
)"

if [[ "${ported_vpa_v1_count}" -ne 3 ]]; then
  echo "FAIL: ported auto-vpa must use the graduated policies.kyverno.io/v1 API" >&2
  exit 1
fi

# Parity with the classic rules' synchronize/generateExisting: on GeneratingPolicy both
# live under spec.evaluation and DEFAULT TO FALSE, so a port that omits them silently
# drops behavior the classic policy guarantees.
ported_vpa_synchronized_count="$(
  yq --no-doc '[select(.spec.evaluation.synchronize.enabled == true and .spec.evaluation.generateExisting.enabled == true)] | length' \
    "${ported_vpa_policy}" | awk '{s+=$1} END {print s}'
)"

if [[ "${ported_vpa_synchronized_count}" -ne 3 ]]; then
  echo "FAIL: every ported auto-vpa policy must enable evaluation.synchronize and evaluation.generateExisting" >&2
  exit 1
fi

# Declarative behavior specs (tests/*/kyverno-test.yaml) are NOT run here: CI runs
# `kyverno test .` from the repo root, which discovers every fixture recursively.
# Listing fixture paths here instead meant a new policy's fixture was silently never
# executed until someone remembered to add it below. This script now asserts only the
# structural invariants that `kyverno test` cannot express.

ported_positive_dir="$(mktemp -d)"
ported_negative_dir="$(mktemp -d)"
ported_collision_dir="$(mktemp -d)"
trap 'rm -rf "${ported_positive_dir}" "${ported_negative_dir}" "${ported_collision_dir}"' EXIT

# A matched/unmatched control pair for the auto-vpa policies.
# The positive control comes FIRST because it is what gives the negative control teeth:
# `kyverno apply` silently drops a policy it cannot parse ("Applying 0 policy rule(s)",
# exit 0), which would make "no files generated for a Job" pass vacuously.
kyverno apply "${ported_vpa_policy}" \
  --resource "${repo_root}/tests/auto-vpa/resources.yaml" \
  --output-dir "${ported_positive_dir}" \
  --remove-color >/dev/null

ported_generated_count="$(find "${ported_positive_dir}" -type f | wc -l | tr -d ' ')"

if [[ "${ported_generated_count}" -ne 3 ]]; then
  echo "FAIL: ported auto-vpa must generate one VPA per matched workload kind (got ${ported_generated_count})" >&2
  exit 1
fi

# The ownership reference is a runtime identity, not a name or an invented UID (#56).
# A positive generation above prevents missing-policy failures from satisfying these negatives.
for invalid_uid in missing empty nonstring; do
  invalid_input="${ported_negative_dir}/invalid-${invalid_uid}.yaml"
  case "${invalid_uid}" in
    missing) yq 'del(.metadata.uid)' "${repo_root}/tests/auto-vpa/resources.yaml" >"${invalid_input}" ;;
    empty) yq '.metadata.uid = ""' "${repo_root}/tests/auto-vpa/resources.yaml" >"${invalid_input}" ;;
    nonstring) yq '.metadata.uid = 42' "${repo_root}/tests/auto-vpa/resources.yaml" >"${invalid_input}" ;;
  esac
  invalid_output="${ported_negative_dir}/${invalid_uid}"
  mkdir "${invalid_output}"
  invalid_rc=0
  kyverno apply "${ported_vpa_policy}" --resource "${invalid_input}" \
    --output-dir "${invalid_output}" --remove-color >/dev/null 2>&1 || invalid_rc=$?
  invalid_generated_file="$(find "${invalid_output}" -type f -print -quit)"
  if [[ "${invalid_rc}" -eq 0 || -n "${invalid_generated_file}" ]]; then
    echo "FAIL: auto-vpa must refuse ${invalid_uid} workload UIDs without generating an owner" >&2
    exit 1
  fi
done
# Keep the unmatched output directory empty; the inputs above are private scratch fixtures.
rm -f "${ported_negative_dir}"/invalid-*.yaml

replacement_uid='00000000-0000-4000-8000-000000000099'
export replacement_uid
yq '.metadata.uid = strenv(replacement_uid)' "${repo_root}/tests/auto-vpa/resources.yaml" \
  >"${ported_negative_dir}/replacement.yaml"
mkdir "${ported_negative_dir}/replacement"
kyverno apply "${ported_vpa_policy}" --resource "${ported_negative_dir}/replacement.yaml" \
  --output-dir "${ported_negative_dir}/replacement" --remove-color >/dev/null
replacement_count=0
while IFS= read -r replacement_vpa; do
  assert_equal "$(yq -r --no-doc 'select(.kind == "VerticalPodAutoscaler") | .metadata.ownerReferences | length' "${replacement_vpa}")" 1 \
    'a generated VPA must have exactly one workload owner'
  assert_equal "$(yq -r --no-doc 'select(.kind == "VerticalPodAutoscaler") | .metadata.ownerReferences[0].uid' "${replacement_vpa}")" "${replacement_uid}" \
    'a replacement workload must own its generated VPA by its new UID'
  replacement_count=$((replacement_count + 1))
done < <(find "${ported_negative_dir}/replacement" -type f)
assert_equal "${replacement_count}" 3 'the replacement identity control must generate all three VPA kinds'
rm -rf "${ported_negative_dir}/replacement" "${ported_negative_dir}/replacement.yaml"

kyverno apply "${ported_vpa_policy}" \
  --resource "${repo_root}/tests/auto-vpa/unmatched-job.yaml" \
  --output-dir "${ported_negative_dir}" \
  --remove-color >/dev/null

unmatched_generated_file="$(find "${ported_negative_dir}" -type f -print -quit)"
if [[ -n "${unmatched_generated_file}" ]]; then
  echo "FAIL: ported auto-vpa generated a resource for an unmatched Job" >&2
  exit 1
fi

# A shortened VPA name must never equal the unshortened name another workload of the same kind
# can legally get, or the two contend for one VPA and one stays unsized (issue #49). For each
# kind the fixture holds a 253-character workload and a workload named like a shortened VPA
# name without its kind suffix: six workloads that must get six valid, different VPA names.
kyverno apply "${ported_vpa_policy}" \
  --resource "${repo_root}/tests/auto-vpa/long-name-collision.yaml" \
  --output-dir "${ported_collision_dir}" \
  --remove-color >/dev/null

collision_vpa_names="$(
  find "${ported_collision_dir}" -type f -exec \
    yq --no-doc 'select(.kind == "VerticalPodAutoscaler") | .metadata.name' {} +
)"
collision_vpa_count="$(printf '%s\n' "${collision_vpa_names}" | awk 'NF {n++} END {print n + 0}')"
collision_unique_count="$(printf '%s\n' "${collision_vpa_names}" | awk 'NF' | sort -u | awk 'END {print NR}')"
collision_overlong_count="$(printf '%s\n' "${collision_vpa_names}" | awk 'length > 253 {n++} END {print n + 0}')"

if [[ "${collision_vpa_count}" -ne 6 || "${collision_unique_count}" -ne 6 || "${collision_overlong_count}" -ne 0 ]]; then
  echo "FAIL: ported auto-vpa must give six long-name workloads six valid, different VPA names (got ${collision_unique_count} different of ${collision_vpa_count}, ${collision_overlong_count} too long)" >&2
  exit 1
fi

# ---------------------------------------------------------------------------------------------
# Platform validation policies graduated from devantler-tech/platform (#46).
#
# Two of them take consumer exclusions as a patch to their FIRST variable rather than as a
# PolicyException, so that a background scan records a current pass for an exempt object. That
# patch path is part of the catalog's interface: pin the variable at index 0 and its default list.
assert_equal "$(yq -r '.spec.variables[0].name' "${repo_root}/policies/security/validate-host-restrictions.yaml")" \
  "excludedNamespaces" "validate-host-restrictions must keep excludedNamespaces as its first variable (the consumer patch path)"
assert_equal "$(yq -r '.spec.variables[0].name' "${repo_root}/policies/security/audit-privileged-rbac.yaml")" \
  "reviewedExclusions" "audit-privileged-rbac must keep reviewedExclusions as its first variable (the consumer patch path)"
assert_equal "$(yq -r '.spec.variables[0].expression' "${repo_root}/policies/security/validate-host-restrictions.yaml")" \
  "['kube-system', 'kube-public', 'kube-node-lease']" \
  "validate-host-restrictions must exclude only the Kubernetes-owned namespaces by default"
# The failure actions the platform chose travel with each policy.
for denied_policy in security/validate-pod-security security/validate-host-restrictions security/audit-privileged-rbac; do
  assert_equal "$(yq -r '.spec.validationActions | join(",")' "${repo_root}/policies/${denied_policy}.yaml")" "Deny" \
    "${denied_policy} must keep its Deny action"
done
assert_equal "$(yq -r '.spec.validationActions | join(",")' "${repo_root}/policies/best-practices/validate-pdb-drain-safe.yaml")" "Audit" \
  "validate-pdb-drain-safe must keep its Audit action"
assert_equal "$(yq -r '.spec.failurePolicy' "${repo_root}/policies/security/audit-privileged-rbac.yaml")" "Fail" \
  "audit-privileged-rbac must keep failurePolicy Fail"
# Ephemeral containers reach a running Pod only through the pods/ephemeralcontainers subresource.
# The CLI evaluates objects, not subresource admission requests, so no fixture can exercise that
# path: pin the match rule instead.
assert_equal "$(yq -r '[.spec.matchConstraints.resourceRules[] | select((.resources | join(",")) == "pods/ephemeralcontainers" and (.operations | join(",")) == "UPDATE" and (.apiGroups | join(",")) == "")] | length' \
  "${repo_root}/policies/security/validate-pod-security.yaml")" "1" \
  "validate-pod-security must match UPDATE on the pods/ephemeralcontainers subresource"

# Consumer parity: render each example consumer overlay (tests/<policy>/consumer), then run the
# platform's own test cases (tests/<policy>/consumer-parity-test.yaml, unchanged in every expected
# result) against the rendered policy. The unpatched catalog policy must FAIL the same cases, which
# is what shows the overlay, not a vacuous test, produces the pass.
parity_root="$(mktemp -d)"
trap 'rm -rf "${ported_positive_dir}" "${ported_negative_dir}" "${ported_collision_dir}" "${parity_root}"' EXIT
for parity_policy in validate-host-restrictions audit-privileged-rbac; do
  parity_dir="${parity_root}/${parity_policy}"
  mkdir -p "${parity_dir}"
  kubectl kustomize --load-restrictor LoadRestrictionsNone "${repo_root}/tests/${parity_policy}/consumer" \
    >"${parity_dir}/policy.yaml"
  assert_equal "$(yq -r --no-doc 'select(.kind == "ValidatingPolicy") | .metadata.name' "${parity_dir}/policy.yaml")" \
    "${parity_policy}" "the ${parity_policy} consumer overlay must render exactly that ValidatingPolicy"
  cp "${repo_root}/tests/${parity_policy}/resources.yaml" "${parity_dir}/resources.yaml"
  if [[ -f "${repo_root}/tests/${parity_policy}/values.yaml" ]]; then
    cp "${repo_root}/tests/${parity_policy}/values.yaml" "${parity_dir}/values.yaml"
  fi
  cp "${repo_root}/tests/${parity_policy}/consumer-parity-test.yaml" "${parity_dir}/kyverno-test.yaml"

  parity_output="$(kyverno test "${parity_dir}" --require-tests --remove-color 2>&1)" || {
    printf '%s\n' "${parity_output}" >&2
    echo "FAIL: the platform's ${parity_policy} cases must pass against the catalog policy plus its consumer overlay" >&2
    exit 1
  }
  if ! grep -Eq 'Test Summary: [1-9][0-9]* tests passed and 0 tests failed' <<<"${parity_output}"; then
    printf '%s\n' "${parity_output}" >&2
    echo "FAIL: the ${parity_policy} consumer parity run must execute at least one case and fail none" >&2
    exit 1
  fi

  cp "${repo_root}/policies/security/${parity_policy}.yaml" "${parity_dir}/policy.yaml"
  unpatched_rc=0
  kyverno test "${parity_dir}" --require-tests --remove-color >/dev/null 2>&1 || unpatched_rc=$?
  if [[ "${unpatched_rc}" -eq 0 ]]; then
    echo "FAIL: the platform's ${parity_policy} cases must fail against the catalog policy without the consumer overlay" >&2
    exit 1
  fi
done

# ---------------------------------------------------------------------------------------------
# Platform default policies graduated from devantler-tech/platform (#47).
#
# Consumers size these by replacing the FIRST variable, so pin that patch path.
for sized in "add-default-limitrange:limits" "add-ns-quota:hard" "add-resource-defaults:defaults"; do
  sized_policy="${sized%%:*}"
  assert_equal "$(yq -r --no-doc 'select(.kind != null) | .spec.variables[0].name' "${repo_root}/policies/best-practices/${sized_policy}.yaml" | sort -u)" \
    "${sized#*:}" "every policy in ${sized_policy}.yaml must keep its values as its first variable (the consumer patch path)"
done
# The ReplicationController companion must apply the same defaults as the Pod policy.
resource_defaults_expressions="$(yq -o=json -I=0 --no-doc 'select(.kind != null) | .spec.variables[0].expression' \
  "${repo_root}/policies/best-practices/add-resource-defaults.yaml")"
assert_equal "$(printf '%s\n' "${resource_defaults_expressions}" | wc -l | tr -d ' ')" "2" \
  "add-resource-defaults.yaml must hold the Pod policy and its ReplicationController companion"
assert_equal "$(printf '%s\n' "${resource_defaults_expressions}" | sort -u | wc -l | tr -d ' ')" "1" \
  "add-resource-defaults and its ReplicationController companion must declare identical defaults"
# The classic add-resource-defaults matched Pods and Kyverno generated its pod-controller rules; a
# MutatingPolicy generates them only for the controllers it names.
assert_equal "$(yq -r --no-doc 'select(.metadata.name == "add-resource-defaults") | .spec.autogen.podControllers.controllers | sort | join(",")' \
  "${repo_root}/policies/best-practices/add-resource-defaults.yaml")" \
  "cronjobs,daemonsets,deployments,jobs,replicasets,statefulsets" \
  "add-resource-defaults must keep the classic policy's pod-controller coverage"
assert_equal "$(yq -r '.spec.evaluation.mutateExisting.enabled' \
  "${repo_root}/policies/best-practices/disable-default-sa-automount.yaml")" "true" \
  "disable-default-sa-automount must mutate existing ServiceAccounts, as the classic policy did"

# Generate policies: one LimitRange or ResourceQuota for the ordinary namespace (the positive
# control, which keeps an unparsed policy from passing the negative half vacuously) and none for a
# Kubernetes-owned or terminating namespace.
defaults_root="$(mktemp -d)"
trap 'rm -rf "${ported_positive_dir}" "${ported_negative_dir}" "${ported_collision_dir}" "${parity_root}" "${defaults_root}"' EXIT
for generate_policy in add-default-limitrange add-ns-quota; do
  generate_out="${defaults_root}/${generate_policy}"
  mkdir -p "${generate_out}"
  kyverno apply "${repo_root}/policies/best-practices/${generate_policy}.yaml" \
    --resource "${repo_root}/tests/platform-defaults-scope/namespaces.yaml" \
    --output-dir "${generate_out}" --remove-color >/dev/null
  generated_namespaces="$(find "${generate_out}" -type f -exec yq -r --no-doc 'select(.kind != null) | .metadata.namespace' {} + | sort | tr '\n' ' ')"
  assert_equal "${generated_namespaces}" "apps " \
    "${generate_policy} must generate only for the ordinary namespace, not for kube-system, kube-node-lease or a terminating one"
done

# Mutate policies: the resources each policy must leave alone stay byte-for-byte unchanged, beside
# at least one resource it does change.
unchanged_after() {
  local policy="$1" fixture="$2"
  shift 2
  local out key kind namespace name before after
  out="${defaults_root}/$(basename "${policy}" .yaml).yaml"
  kyverno apply "${policy}" --resource "${fixture}" -o "${out}" --remove-color >/dev/null
  if ! grep -q . "${out}"; then
    echo "FAIL: $(basename "${policy}") produced no output for ${fixture}" >&2
    exit 1
  fi
  for key in "$@"; do
    IFS=/ read -r kind namespace name <<<"${key}"
    export kind namespace name
    before="$(yq -o=json -I=0 --no-doc 'select(.kind == strenv(kind) and .metadata.namespace == strenv(namespace) and .metadata.name == strenv(name)) | sort_keys(..)' "${fixture}")"
    after="$(yq -o=json -I=0 --no-doc 'select(.kind == strenv(kind) and .metadata.namespace == strenv(namespace) and .metadata.name == strenv(name)) | sort_keys(..)' "${out}" | tail -n 1)"
    if [[ -z "${before}" ]]; then
      echo "FAIL: fixture ${fixture} has no ${key}" >&2
      exit 1
    fi
    if [[ -n "${after}" && "${after}" != "${before}" ]]; then
      echo "FAIL: $(basename "${policy}") must leave ${key} unchanged" >&2
      exit 1
    fi
  done
}
# A ServiceAccount created with generateName has no metadata.name at admission. The policy must
# leave it alone without a CEL evaluation error, which would fail its admission.
sa_apply_rc=0
sa_apply_output="$(kyverno apply "${repo_root}/policies/best-practices/disable-default-sa-automount.yaml" \
  --resource "${repo_root}/tests/disable-default-sa-automount/resources.yaml" --remove-color 2>&1)" || sa_apply_rc=$?
if [[ "${sa_apply_rc}" -ne 0 ]] || ! grep -q 'error: 0,' <<<"${sa_apply_output}"; then
  printf '%s\n' "${sa_apply_output}" >&2
  echo "FAIL: disable-default-sa-automount must evaluate a generateName ServiceAccount without an error" >&2
  exit 1
fi
unchanged_after "${repo_root}/policies/best-practices/disable-default-sa-automount.yaml" \
  "${repo_root}/tests/disable-default-sa-automount/resources.yaml" \
  ServiceAccount/apps/worker ServiceAccount/kube-system/default
unchanged_after "${repo_root}/policies/best-practices/add-resource-defaults.yaml" \
  "${repo_root}/tests/add-resource-defaults/resources.yaml" \
  Pod/kube-system/bare Pod/apps/complete
unchanged_after "${repo_root}/policies/best-practices/insert-pod-antiaffinity.yaml" \
  "${repo_root}/tests/insert-pod-antiaffinity/resources.yaml" \
  Deployment/apps/unnamed Deployment/kube-system/system
unchanged_after "${repo_root}/policies/best-practices/spread-pods.yaml" \
  "${repo_root}/tests/spread-pods/resources.yaml" \
  Deployment/apps/opted-in-unnamed Deployment/kube-system/system
