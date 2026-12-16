# GKE Gateway API Prerequisites

Only needed when llm-d will run in Gateway mode with a GKE-managed GatewayClass
(`gke-l7-rilb` for VPC-internal traffic, `gke-l7-regional-external-managed` for
internet-facing). Standalone mode (the llm-d guides' default) needs none of this.

The commands for these steps are maintained in the documents below and are not
copied here. Read the linked section, then run its commands with the values from
"Placeholder mapping".

Sources of truth:

* GCP: [Deploying Gateways](https://docs.cloud.google.com/kubernetes-engine/docs/how-to/deploying-gateways)
* GCP: [Deploy GKE Inference Gateway](https://docs.cloud.google.com/kubernetes-engine/docs/how-to/deploy-gke-inference-gateway)
* llm-d GKE gateway guide: `${LLMD_PATH}/docs/infrastructure/gateway/gke.md`

IAM: enabling the Gateway API needs `roles/container.admin`; creating the proxy-only
subnet needs `roles/compute.networkAdmin`. See "Required IAM Roles" in SKILL.md.
Enabling the Gateway API is one of the two permitted mutations of an existing cluster
(see "Guardrails" in SKILL.md) - confirm with the user before running it.

## Procedure

| Step | Follow | Notes specific to this skill |
|---|---|---|
| 1. Check the controller requirements | [GKE Gateway controller requirements](https://docs.cloud.google.com/kubernetes-engine/docs/how-to/deploying-gateways#requirements); for the Inference Gateway also its [requirements](https://docs.cloud.google.com/kubernetes-engine/docs/how-to/deploy-gke-inference-gateway#gateway-controller-requirements) | Stop and report if the cluster does not meet them (VPC-native, `HttpLoadBalancing` add-on, minimum GKE version). |
| 2. Enable the Gateway API on the cluster | [Enable Gateway API in your cluster](https://docs.cloud.google.com/kubernetes-engine/docs/how-to/deploying-gateways#enable-gateway) | Skip if `networkConfig.gatewayApiConfig.channel` is already `CHANNEL_STANDARD`. Otherwise confirm with the user first (cluster mutation), and tell the user the doc's reconciliation time before starting. |
| 3. Create a proxy-only subnet | [Configure a proxy-only subnet](https://docs.cloud.google.com/kubernetes-engine/docs/how-to/deploying-gateways#configure_a_proxy-only_subnet) | Required by both regional GatewayClasses. First check for an existing one (command below) and reuse it. Take the CIDR range from the user, sized per the doc. Announce the subnet name, region, network, and range before creating. |
| 4. Verify the Gateway API and GatewayClasses | [Verify your cluster](https://docs.cloud.google.com/kubernetes-engine/docs/how-to/deploying-gateways#verify-internal) | Pass criteria: channel is `CHANNEL_STANDARD`, and the GatewayClass the user will deploy (`gke-l7-rilb` or `gke-l7-regional-external-managed`) is listed with controller `networking.gke.io/gateway` and `ACCEPTED: True`. |
| 5. Gateway API Inference Extension CRDs | "Step 1: Install Gateway API and Gateway API Inference Extension CRDs" in `${LLMD_PATH}/docs/infrastructure/gateway/gke.md`; verification in `${LLMD_PATH}/docs/infrastructure/gateway/install-crds.md` | The guide states from which GKE version the CRDs are installed automatically. On earlier versions use the guide's command, with the release pinned by `${LLMD_PATH}/guides/env.sh`; do not hardcode a version. |

Check for an existing proxy-only subnet before step 3 (not part of the GCP procedure):

```bash
gcloud compute networks subnets list \
    --filter="purpose=REGIONAL_MANAGED_PROXY" \
    --format="value(name,region,network)"
```

## Placeholder mapping

| Placeholder in the GCP doc | Value in this skill |
|---|---|
| `CLUSTER_NAME` | `${CLUSTER_NAME}` |
| `CLUSTER_LOCATION` | `${LOCATION}` |
| `COMPUTE_REGION` | Region of the cluster (`${LOCATION}` for a regional cluster, its region for a zonal one) |
| `VPC_NETWORK_NAME` | The cluster's VPC: `gcloud container clusters describe ${CLUSTER_NAME} --location=${LOCATION} --format='value(network)'` |
| `SUBNET_NAME`, `CIDR_RANGE` | Ask the user |

## Out of scope

The Gateway itself (`llm-d-inference-gateway`) is NOT created by this skill - it is
deployed at llm-d install time via
`${LLMD_PATH}/guides/recipes/gateway/gke-l7-rilb` or
`.../gke-l7-regional-external-managed` (see the deploy-llm-d skill and
`${LLMD_PATH}/docs/infrastructure/gateway/gke.md`).
