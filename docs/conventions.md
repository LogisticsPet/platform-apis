# Conventions shared by all modules

## APIs
- Group `platform.logisticsonline.nl/v1alpha1`, namespaced XRs (Crossplane 2.5). XRDs: `apis/<module>/definition.yaml`.
- Every Composition: `apis/<module>/composition.yaml`, `mode: Pipeline`.
- Function names: `crossplane-contrib-function-{go-templating,auto-ready,environment-configs,sequencer}`
  (see `install/functions.yaml`).
- Cloud switch: one go-templating step per cloud, `render-aws` today, wrapped in
  `{{ if eq .observed.composite.resource.spec.provider "aws" }}`. `auto-ready` runs last.
- Every composed resource sets the `gotemplating.fn.crossplane.io/composition-resource-name` annotation.

## Managed resources
- Namespaced kinds only (`*.m.upbound.io`, `*.m.crossplane.io`), created in the XR's namespace.
- AWS: `providerConfigRef: {kind: ClusterProviderConfig, name: default}`.
- Kubernetes and Helm on a child cluster: a namespaced `ProviderConfig` named `<xr name>`, composed by
  `FluxBootstrap` from the kubeconfig Secret.
- Add-on modules (`ExternalDNS`, `CertManager`, `NodeScaling`) bring their own namespaced `ProviderConfig`,
  named `<xr name>-<module>`, so each works on its own from a kubeconfig Secret.

## Names
- `<name>` is the XR's `metadata.name`. `Platform` gives its module XRs the same name.
- Cluster name: `<name>-eks`.
- Kubeconfig Secret: `<name>-kubeconfig`, written by `Cluster`, referenced as `status.kubeconfigSecretRef`.
- Tag cloud resources `managed-by=crossplane`, `platform=<name>`.

## Secrets
- AWS Secrets Manager is the only source. Nothing secret is applied by hand or committed.
- Secrets reach Kubernetes through `external-secrets.io/v1` `ExternalSecret`s and a `ClusterSecretStore` named
  `aws-secrets-manager`, on the control plane (from platform-gitops) and on every child (from `SecretsAccess`).
- Control plane: `logistics/{flux,cloudflare,idp}/...`.
- Git: the control plane authenticates as a GitHub App (`logistics/flux/github-app-*`); child platforms get the
  same app, copied from `logistics/flux/github-app-*` (ADR-0005). No SSH.
- A child may read `logistics/platforms/<name>/*` and nothing else. The prefix comes from the XR name and is
  never an input.
- External Secrets chart 3.0.0, namespace and ServiceAccount `external-secrets`.

## Network layout (CIDR x.y.0.0/16, two zones)
| AWS subnet | CIDR | Tags |
|---|---|---|
| private | x.y.0.0/20, x.y.16.0/20 | `type=private`, `kubernetes.io/role/internal-elb=1`, `karpenter.sh/discovery=<name>-eks` |
| public | x.y.48.0/24, x.y.49.0/24 | `type=public`, `kubernetes.io/role/elb=1` |
| intra | x.y.52.0/24, x.y.53.0/24 | `type=intra` |

## Data flow
`Network.status.aws` -> `Platform` -> `Cluster.spec.network` ;
`Cluster.status` -> `Platform` -> `FluxBootstrap.spec` and the add-on specs; `DNSZone.status.zoneId` ->
`ExternalDNS` and `CertManager`. Modules never read each other directly.

## Account settings
`EnvironmentConfig` named `platform-defaults` (kept in platform-gitops, read by `Platform`, and by the
modules that create IAM roles for `data.iam.permissionsBoundary`):
`data.gitops: {url, branch, secretName}`, `data.rootDomain`, `data.cloudflare.zoneId` and
`data.acme: {server, email}`. `data.secrets.region` is the Secrets Manager region.
Every IAM `Role` sets `permissionsBoundary` from it; `hack/test.sh` fails otherwise.

## Tests (offline only)
- `tests/<module>/<cloud>/xr.yaml`, optional `observed.yaml` (mocked composed resources, so later stages
  render) and `required.yaml` (for example the EnvironmentConfig).
- `tests/<module>/invalid/*.yaml`: each file must be rejected by `crossplane resource validate`.
- Nothing may contact a real cluster or cloud account.
