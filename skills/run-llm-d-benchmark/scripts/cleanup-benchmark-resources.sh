#!/bin/bash
# Lists, and on request deletes, the objects that llmdbenchmark leaves in a namespace between runs.
# Usage: cleanup-benchmark-resources.sh <namespace> [--delete] [--keep-pvc]
#   (no flag)   list the leftovers only (read-only)
#   --delete    delete them, in the order the upstream docs prescribe (llm-d-prism first, it mounts the PVC)
#   --keep-pvc  with --delete: keep workload-pvc and its data-access pod (results of earlier runs stay on the PVC)
# Never touches the llm-d stack itself (router release, model servers); that is the teardown-llm-d skill.
# Reference: docs/operations/validation/benchmark.md, "Cleaning up benchmark resources", in the llm-d repository.
set -uo pipefail

NS="${1:?usage: cleanup-benchmark-resources.sh <namespace> [--delete] [--keep-pvc]}"
shift
DELETE=0
KEEP_PVC=0
for arg in "$@"; do
  case "$arg" in
    --delete) DELETE=1 ;;
    --keep-pvc) KEEP_PVC=1 ;;
    *) echo "unknown flag: $arg" >&2; exit 2 ;;
  esac
done

if ! kubectl get namespace "$NS" >/dev/null 2>&1; then
  echo "ERROR: namespace '$NS' not found or cluster unreachable" >&2
  exit 1
fi

# OpenShift exposes llm-d-prism through a Route; include the kind only when the API exists.
PRISM_KINDS="deployment,service"
if kubectl api-resources --api-group=route.openshift.io -o name 2>/dev/null | grep -q '^routes'; then
  PRISM_KINDS="deployment,service,route"
fi

# Harness ConfigMaps are named <harness>-profiles; collect every harness name that has one.
PROFILE_CMS=$(kubectl get configmap -n "$NS" -o name 2>/dev/null | grep -E '/[a-z0-9-]+-profiles$' | sed 's#configmap/##' | tr '\n' ' ')

echo "== llm-d-prism dashboard (label app.kubernetes.io/name=llm-d-prism)"
kubectl get "$PRISM_KINDS" -n "$NS" -l app.kubernetes.io/name=llm-d-prism 2>/dev/null || true
echo
echo "== harness launcher pods kept by --no-cleanup (label app=llmdbench-harness-launcher)"
kubectl get pods -n "$NS" -l app=llmdbench-harness-launcher 2>/dev/null || true
echo
echo "== workload PVC and its data-access pod (absent after --no-pvc runs)"
kubectl get pvc/workload-pvc pod/access-to-harness-data-workload-pvc service/llm-d-benchmark-harness -n "$NS" 2>/dev/null || true
echo
echo "== ConfigMaps written by the CLI"
kubectl get configmap -n "$NS" llm-d-benchmark-preprocesses llm-d-benchmark-run-parameters llmdbench-harness-scripts ${PROFILE_CMS} 2>/dev/null || true
echo

if [ "$DELETE" -ne 1 ]; then
  echo "(list only; re-run with --delete to remove, add --keep-pvc to keep workload-pvc)"
  exit 0
fi

echo "== deleting"
kubectl delete "$PRISM_KINDS" -n "$NS" --ignore-not-found -l app.kubernetes.io/name=llm-d-prism
kubectl delete pod -n "$NS" --ignore-not-found -l app=llmdbench-harness-launcher
if [ "$KEEP_PVC" -ne 1 ]; then
  kubectl delete -n "$NS" --ignore-not-found pod/access-to-harness-data-workload-pvc service/llm-d-benchmark-harness pvc/workload-pvc
fi
kubectl delete configmap -n "$NS" --ignore-not-found llm-d-benchmark-preprocesses llm-d-benchmark-run-parameters llmdbench-harness-scripts ${PROFILE_CMS}
echo
echo "== remaining"
kubectl get pods,pvc,service,configmap -n "$NS" 2>/dev/null | grep -E 'NAME|llm-d-prism|llmdbench|llm-d-benchmark|workload-pvc|access-to-harness|-profiles' || echo "(none of the benchmark objects remain)"
