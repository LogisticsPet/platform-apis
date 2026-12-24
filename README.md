# platform-apis

Child Kubernetes platforms on AWS from one `Platform` resource. A control plane cluster runs
Crossplane and Flux; this repository holds the APIs, the Compositions and what the control plane
needs to install them. Child clusters get Flux, not Crossplane.

**Status: nothing here has been run against a real cloud or a real cluster.** The tests render the
Compositions locally and validate the output against the CRD schemas. They cannot tell whether AWS
accepts the values, whether permissions suffice, whether resources become ready, or whether
deletion completes in the right order. The admission policy and the Flux objects are not tested on a
cluster either.

## The Platform resource

```yaml
apiVersion: platform.logisticsonline.nl/v1alpha1
kind: Platform
metadata:
  name: dev            # 2-20 characters; "core" and "platform" are reserved
  namespace: platforms
spec:
  provider: aws        # only aws for now; immutable
  region: eu-central-1 # immutable
  cidr: 10.1.0.0/16    # a private /16; immutable
  size: small          # small, medium or large; default small
  externalDns:
    enabled: true      # default true
  certManager:
    enabled: true      # default true
  secrets:
    enabled: true      # default true
  gitops:
    path: ./children/base  # what the new cluster reconciles; this is the default
```

Commit it to `fleet/` in platform-gitops, or create it any other way (for example from Backstage).

Some names are reserved (`www`, `mail`, `api`, ...), because a platform gets the DNS zone
`<name>.logisticsonline.nl`.

A `Platform` composes these resources of the same name:

| Resource | Creates |
|---|---|
| `Network` | VPC, subnets in zones `a` and `b`, one NAT gateway per zone |
| `Cluster` | EKS Auto Mode `<name>-eks` and its IAM roles |
| `FluxBootstrap` | Flux, a git source and a root Kustomization on the new cluster |
| `DNSZone` | Route53 zone, delegated from Cloudflare |
| `ExternalDNS` | IAM role, Pod Identity, the chart |
| `CertManager` | The same plus a Let's Encrypt DNS-01 `ClusterIssuer` named `acme-cert-issuer` |
| `NodeScaling` | `NodeClass` and `NodePool` named `platform` |
| `SecretsAccess` | External Secrets, IAM role, Pod Identity |

`size` sets the limits of the `platform` node pool, The limits
cap that pool only: the built-in pools can still take overflow. These resources cost money for
as long as they exist.

Setting `externalDns.enabled`, `certManager.enabled` or `secrets.enabled` to `false` on a running
platform **removes** that add-on. The DNS zone stays until the `Platform` is deleted.

## Secrets

AWS Secrets Manager is the only source. External Secrets turns entries into Kubernetes Secrets, on the
control plane and on every platform. Nothing secret is applied by hand or committed.

On a platform, use the `ClusterSecretStore` `aws-secrets-manager`. It can read
`logistics/platforms/<name>/*` and nothing else. Keep in mind:

- **Anyone who can create an `ExternalSecret` in any namespace of a platform can read all of that
  platform's secrets** through the shared store.
- Encrypt with the default `aws/secretsmanager` key. The role cannot use a customer-managed KMS key.
- External Secrets may start before its Pod Identity association has taken effect. If the
  store stays not ready, restart the deployment.

## Layout

```
apis/<module>/          definition.yaml (XRD) and composition.yaml
install/                what the control plane applies
  providers/, functions.yaml   packages, runtime configs, activation policy
  config/                      platforms namespace, provider configs, secrets, delete protection
  flux/                        the Flux source and Kustomizations
examples/aws/           one of each resource
tests/<module>/         offline test inputs
hack/test.sh            the test script
crossplane.yaml         Configuration package metadata
docs/conventions.md     rules shared by the modules
```

## Tests

Needs the `crossplane` CLI (CI uses v2.5.1) and a running Docker daemon. No cloud credentials, no
cluster. The first run downloads images and provider packages from `xpkg.crossplane.io`, and the two
Cloudflare packages from `xpkg.upbound.io`.

```bash
hack/test.sh            # run everything
hack/test.sh --update   # also rewrite the tests/*/*/expected*.txt files; review the diff
```

With Rancher Desktop use the `dockerd (moby)` engine. The script sets `DOCKER_HOST` to its socket on
macOS when `DOCKER_HOST` is unset and `/var/run/docker.sock` does not exist.

The Flux route below is how this is installed. `crossplane.yaml` describes the same content as a
package, but installing it that way does not set the providers' identities.

## Control plane prerequisites

### Crossplane 2.5.0

The control plane is created by cloud-bootstrap, and platform-gitops installs Crossplane 2.5.0 on it
(never run).

The providers are split between the two repositories:

- `provider-family-aws` and `provider-aws-iam` belong **here**. The control plane needs IAM before this
  repository is installed, so platform-gitops seeds them with the same names and versions as
  `install/providers/providers.yaml`: it creates them if missing and never updates them. Upgrade them
  here, and change the seed to match.
- `provider-aws-ecr` belongs here; the repository and lifecycle policy that use it are in platform-gitops.
- S3 and RDS belong to platform-gitops. Keep them at the family provider's version, and do not add those
  packages here.

platform-gitops also turns off the chart's default activation of every managed resource kind, so only
listed kinds are registered:

```yaml
# Crossplane Helm values
provider:
  defaultActivations: []
```

This repository lists its kinds, and the ECR ones, in `install/providers/activation-policy.yaml`.
platform-gitops lists the control plane's own IAM, S3 and RDS kinds in
`base/platform/crossplane/activation-policy.yaml`. On an installation that already has the policy the
chart created (`default`), it stays until deleted.

The admission policy needs Kubernetes 1.30 or newer. The Flux health expressions need Flux 2.5 or
newer.

### AWS identity

All AWS providers run as ServiceAccount `crossplane-system/provider-aws` and use EKS Pod Identity.
cloud-bootstrap's `core.yaml` associates that account with a role. The role needs to manage **EKS**,
**EC2** (VPC networking), **IAM** (roles, policy attachments, inline role policies) and **ECR**, and
needs **`iam:PassRole`** for the cluster, node and add-on roles. `AdministratorAccess` covers this. The
role that creates an EKS cluster becomes its administrator, which is how Flux gets installed.

`provider-kubernetes` runs as `crossplane-system/provider-kubernetes`, so platform-gitops can bind
RBAC to it.

### DNS and certificates

- The Cloudflare provider is a **community build** (`wildbitca`). It holds your DNS token on the control
  plane. Create a token with *Zone > DNS > Edit* on `logisticsonline.nl` only and put it in Secrets
  Manager (`logistics/cloudflare/api-token`). Any `Record` in `platforms` can use it.
- The Cloudflare zone ID and the ACME email reach the `platform-defaults` `EnvironmentConfig` from
  `platforms/core/flux/platform-settings.yaml` in platform-gitops.
- Certificates come from Let's Encrypt **staging** (browsers do not trust them) until you change the
  server there.
- **Never name a platform after an existing host** (`backstage`, `grafana`): the delegation would
  take that name over. Only the most common names are rejected.
- Let only platform administrators create objects in `platforms`, and give Backstage rights on
  `Platform` alone. The module kinds accept any zone ID, including one that is not their platform's.
- Delete old `NS` records for a name before creating a platform with that name, for example those the
  CDKTF setup made. Two delegations would mix.

### Secrets Manager entries

platform-gitops installs External Secrets and the `aws-secrets-manager` store on the control plane. The
entries are created by the `secrets` stack in cloud-bootstrap; you fill in the values in the AWS
console, as plaintext.

| Entry | Becomes |
|---|---|
| `logistics/flux/github-app-client-id`, `github-app-private-key` | `flux-system/flux-git-auth`, to read this repository and platform-gitops, and `platforms/gitops-github-app`, copied to every child cluster |
| `logistics/cloudflare/api-token` | `platforms/cloudflare-api-token` |

The region is `data.secrets.region` of `platform-defaults` and must be the control plane's.

### Git access

- The control plane authenticates as a GitHub App with read-only access, installed on this repository
  and platform-gitops (ADR-0005). cloud-bootstrap creates `flux-system/flux-git-auth`, and an
  `ExternalSecret` in platform-gitops keeps it up to date.
- Child clusters use the same app (ADR-0005). Every child administrator can read its private key, and with
  it every repository the app is installed on.
- The child repository URL and branch are in `platform-defaults`, in platform-gitops.
- platform-gitops needs a `fleet/` directory and the path the child clusters reconcile
  (`./children/base` by default).

## Known limits

- AWS subnets use zones `<region>a` and `<region>b`. A region or account without them will not converge.
- Cloud names derive from the Platform name (`<name>-eks`). An existing resource with that
  name is adopted, and deleted with the Platform.
- There is no field for the Kubernetes version yet; upgrades happen on the cloud side.
- `installed: true` means the resources are ready, not that a DNS record or certificate was issued.
- On a new platform external-dns or cert-manager may start before its Pod Identity association
  has taken effect. If it logs credential errors, restart the deployment.

## Install

platform-gitops wires `install/flux` into `platforms/core/flux`, so the control plane installs this
repository by itself. It needs the `flux-git-auth` Secret, and the `platform-defaults`
`EnvironmentConfig` before the first `Platform` can render.

Flux applies four tiers: packages, then provider configs and policy, then XRDs and Compositions,
then `fleet/`. All have `prune: false`: **removing a file from Git deletes nothing.**

## Deleting a Platform

This destroys the cluster and its network. Remove the file from `fleet/` first and let that merge,
or Flux creates the Platform again. Then:

```bash
kubectl annotate platform <name> -n platforms platform.logisticsonline.nl/allow-delete=true
kubectl delete platform <name> -n platforms --cascade=foreground
```

An admission policy refuses the delete unless both are true. Foreground deletion matters: the
resources are removed in order (Flux, add-ons, cluster, zone, network) only that way.

The module resources (`Network`, `Cluster`, `DNSZone` and the others) need the same annotation to be
deleted by hand, and these resources may only be created in `platforms`. Managed resources are not
protected. The `platforms` namespace itself cannot be deleted without the annotation; annotate it only
after every `Platform` is gone.

**Delete all Platforms before destroying the control plane.** The cloud-bootstrap destroy script refuses
to run while one exists.
