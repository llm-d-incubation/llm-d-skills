# Path A: GPU DRA + Managed DRANET (RoCE) on GKE

This is the path consumed by the pd-disaggregation guide's GKE overlay
(`${LLMD_PATH}/guides/pd-disaggregation/modelserver/gpu/vllm/gke`), which attaches a
`ResourceClaimTemplate` requesting `gpu.nvidia.com` and `mrdma.google.com` devices
constrained to the same PCIe root.

Sources:

* `${LLMD_PATH}/docs/infrastructure/providers/gke/README.md`, section "GPU Dynamic Resource Allocation (DRA) and DRANET (RoCE) on GKE"
* GCP: [Set up GPU DRA](https://docs.cloud.google.com/kubernetes-engine/docs/how-to/set-up-dra)
* GCP: [GKE managed DRANET](https://docs.cloud.google.com/kubernetes-engine/docs/how-to/allocate-network-resources-dra)
* GCP: [AI Hypercomputer custom GKE cluster](https://docs.cloud.google.com/ai-hypercomputer/docs/create/gke-ai-hypercompute-custom)
* GCP: [Configure GPUDirect RDMA with the automated NCCL installer](https://docs.cloud.google.com/kubernetes-engine/docs/how-to/automated-rdma-nccl-installer) (optional step 3.3 only)

The llm-d guide notes: GPU DRA is not yet fully managed by GKE and requires manual node
label configuration and driver installation. Managed DRANET requires support for both
Hairpin (same-node loopback) and Cross-rail (inter-node multi-rail) routing for proper
KV cache exchange between prefill and decode nodes. The current recipe targets the
GKE A3/A4 platform.

## Version requirements

* Managed DRANET: GKE Standard 1.34.1-gke.1829001+ (Autopilot 1.35.2-gke.1842000+)
* GPU DRA setup doc targets GKE Standard 1.35+
* Dataplane V2 is mandatory and can only be set at cluster creation

## Step 1: Create the cluster (skip if reusing a DPv2 cluster)

From the llm-d GKE guide - managed DRANET needs no custom networking drivers, but
Dataplane V2 must be enabled at creation:

```bash
gcloud container clusters create "${CLUSTER_NAME}" \
    --enable-dataplane-v2 \
    --location="${LOCATION}" \
    --project="${PROJECT}"
```

Existing-cluster rules (from the same guide):

* Existing cluster WITH Dataplane V2: skip this step, go to Step 2 using
  `--accelerator-network-profile=auto`.
* Existing cluster WITHOUT Dataplane V2: GKE-managed automated DRANET is NOT supported.
  Either create a new cluster, or fall back to manual multi-networking
  (see [multinet-rdma-setup.md](multinet-rdma-setup.md)).

## Step 2: Create the node pool (DRANET enabled, default GPU stack disabled)

From the llm-d GKE guide. The example targets A3 Ultra (8x H200, Spot); adjust
machine type, accelerator type/count, node count, and the capacity flags
(reservation vs `--spot` vs flex-start) per the user's Step 1 answers:

```bash
gcloud beta container node-pools create a3u-dra-pool-1 \
  --project="${PROJECT}" \
  --location="${LOCATION}" \
  --cluster="${CLUSTER_NAME}" \
  --accelerator type=nvidia-h200-141gb,count=8,gpu-driver-version=disabled \
  --machine-type=a3-ultragpu-8g \
  --num-nodes=2 \
  --spot \
  --accelerator-network-profile=auto \
  --node-labels="cloud.google.com/gke-networking-dra-driver=true,goog-gke-accelerator-type=nvidia-h200-141gb,nvidia.com/gpu.present=true,cloud.google.com/gke-nvidia-gpu-dra-driver=true,gke-no-default-nvidia-gpu-device-plugin=true"
```

Why each non-obvious piece (per the GCP DRA and DRANET docs):

| Flag / label | Purpose |
|---|---|
| `gpu-driver-version=disabled` | GPU DRA requires disabling GKE's automated GPU driver install |
| `gke-no-default-nvidia-gpu-device-plugin=true` | Disables the default GPU device plugin (DRA replaces it) |
| `nvidia.com/gpu.present=true` | Lets the NVIDIA DRA driver DaemonSet schedule onto the nodes |
| `cloud.google.com/gke-nvidia-gpu-dra-driver=true` | Cluster autoscaler support for the GPU DRA driver |
| `--accelerator-network-profile=auto` | GKE auto-configures VPC networks/subnets for the accelerator VMs (managed DRANET) |
| `cloud.google.com/gke-networking-dra-driver=true` | Enables the GKE networking DRA (DRANET) driver on the nodes |

For A4 (B200), the AI Hypercomputer doc uses `--machine-type=a4-highgpu-8g` with
`--accelerator type=nvidia-b200,count=8,...`. For reservation-bound capacity, replace
`--spot` with:

```bash
  --reservation-affinity=specific \
  --reservation=projects/RESERVATION_PROJECT/reservations/RESERVATION_NAME/reservationBlocks/RESERVATION_BLOCK
```

## Step 3: Install the NVIDIA driver and the GPU DRA driver

Automated GPU driver management was disabled, so both must be installed manually
(from the llm-d GKE guide).

### 3.1 NVIDIA driver (preloaded COS DaemonSet)

```bash
kubectl apply -f https://raw.githubusercontent.com/GoogleCloudPlatform/container-engine-accelerators/master/nvidia-driver-installer/cos/daemonset-preloaded.yaml
```

### 3.2 NVIDIA GPU DRA driver (Helm)

If the `nvidia` Helm repo is not present yet (from the GCP DRA doc):

```bash
helm repo add nvidia https://helm.ngc.nvidia.com/nvidia && helm repo update
```

Then install (version 25.8.0 or later):

```bash
helm install nvidia-dra-driver-gpu nvidia/nvidia-dra-driver-gpu \
    --version="25.8.0" --create-namespace --namespace=nvidia-dra-driver-gpu \
    --set nvidiaDriverRoot="/home/kubernetes/bin/nvidia/" \
    --set gpuResourcesEnabledOverride=true \
    --set resources.computeDomains.enabled=false \
    --set kubeletPlugin.priorityClassName="" \
    --set 'kubeletPlugin.tolerations[0].key=nvidia.com/gpu' \
    --set 'kubeletPlugin.tolerations[0].operator=Exists' \
    --set 'kubeletPlugin.tolerations[0].effect=NoSchedule'
```

Note (GCP DRA doc): `nvidiaDriverRoot` is `/home/kubernetes/bin/nvidia/` on COS;
on Ubuntu nodes it is `/opt/nvidia`.

### 3.3 gIB / NCCL RDMA binaries (optional; only for workloads that mount host gIB)

Not required for the pd-disaggregation guide. Its GKE overlay does not mount
`/usr/local/gib`: KV cache transfer between prefill and decode pods uses the NIXL
connector, not NCCL, and llm-d states that gIB is generally not required for inference
workloads (`${LLMD_PATH}/guides/recipes/modelserver/components/disable-gke-nccl-tuner-patch/README.md`).
Do not install it by default; ask the user.

Install it only when a workload on this node pool mounts the host directory
`/home/kubernetes/bin/gib`, that is, a multi-node NCCL workload configured like the
wide-ep GKE overlay (`NCCL_NET=gIB` with that hostPath volume).

An NCCL test of the fabric is not a reason to install it. The diagnostic image used by
Google's two-node NCCL all-gather test (`nccl-plugin-gib-diagnostic`, checked for tag
`v1.1.1`) installs the `nccl-gib` package and contains its own `/usr/local/gib`: the
launcher scripts, the gIB plugins, and an NCCL core. Google's A3 Ultra / A4 test manifests
mount the host directory over it. Without that `gib` volume and mount the test uses the
in-image copy, which is how Google's A4X manifest (`nccl-test-imex-a4x.yaml`) runs. For a
fabric test on this path, remove the `gib` volume and mount from the manifest instead of
installing gIB on the nodes. This is derived from the image contents; it has not been run
on a live A3 Ultra / A4 cluster of this path, so report the result to the user either way.

The host directory exists only after one of the following has run:

* Manual: the installer DaemonSet, as in [multinet-rdma-setup.md](multinet-rdma-setup.md)
  Step 5 (same manifest; its node affinity selects `nvidia-h200-141gb` and `nvidia-b200`
  nodes). GCP: [Install the RDMA binary and configure NCCL](https://docs.cloud.google.com/ai-hypercomputer/docs/create/gke-ai-hypercompute-custom#install-rdma-configure-nccl).
* Automated: the node pool option described in GCP
  [Configure GPUDirect RDMA with the automated NCCL installer](https://docs.cloud.google.com/kubernetes-engine/docs/how-to/automated-rdma-nccl-installer),
  which combines the installer with managed DRANET. Check that doc's limitations (GKE
  version, release channel, machine types, node image) first. Its node pool example uses
  a GKE-managed GPU driver version, not `gpu-driver-version=disabled` as in Step 2; that
  doc does not cover the GPU DRA node pool of this path, so use the manual DaemonSet
  unless the user has confirmed the combination.

Consequences of installing it, to surface at hand-off:

* It changes the node, not only the pods that mount it: besides `/home/kubernetes/bin/gib`,
  the DaemonSet copies the gIB NCCL plugin libraries into the node's NVIDIA driver library
  directory (`/home/kubernetes/bin/nvidia/lib64`).
* Engines try to load the gIB NCCL tuner plugin and fail unless it is disabled
  (`NCCL_TUNER_PLUGIN=none`; the README above has the full fix). The pd-disaggregation
  GKE overlay already sets `NCCL_TUNER_PLUGIN=none`; manual deployments must add it.
* vLLM 0.11.0+ needs gIB 1.10+ (see "Known Issues" in SKILL.md).

## Step 4: Verify

See [validation.md](validation.md), Path A section. The short version:

```bash
kubectl get pods -n nvidia-dra-driver-gpu          # kubelet-plugin pods Running
kubectl get deviceclass mrdma.google.com           # DRANET DeviceClass exists
kubectl get resourceslices -o yaml                 # devices from gpu.nvidia.com AND mrdma.google.com
```

## What the workload consumes (context, not action)

The pd-disaggregation GKE overlay applies this template
(`guides/pd-disaggregation/modelserver/components/gke-rdma/gke-rdma-template.yaml`),
which is why both drivers must be publishing devices with matching `pcieRoot` attributes:

```yaml
apiVersion: resource.k8s.io/v1
kind: ResourceClaimTemplate
metadata:
  name: gke-rdma-template
spec:
  spec:
    devices:
      requests:
      - name: gpu
        exactly:
          deviceClassName: gpu.nvidia.com
          count: 1
      - name: nic
        exactly:
          deviceClassName: mrdma.google.com
          count: 1
      constraints:
      - matchAttribute: "resource.kubernetes.io/pcieRoot"
```

The overlay also sets `UCX_IB_ROCE_REACHABILITY_MODE=all`, adds `nvidia.com/gpu`
tolerations, removes the classic `nvidia.com/gpu` resource requests (DRA claims replace
them), and sets `NCCL_TUNER_PLUGIN=none` (the setting the `disable-gke-nccl-tuner-patch`
component applies to other workload kinds). Nothing to do here at infra time; this is what
deploy-time consumes.
