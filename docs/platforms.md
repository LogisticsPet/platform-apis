# Request and delete a platform

A platform is one `Platform` resource, kept as a file in `platform-gitops`. Creating one builds a
real cluster, which costs money while it runs.

## Request

1. Create `fleet/<name>.yaml` in `platform-gitops`:

   ```yaml
   apiVersion: platform.logisticsonline.nl/v1alpha1
   kind: Platform
   metadata:
     name: dev
     namespace: platforms
   spec:
     provider: aws
     region: eu-central-1
     cidr: 10.1.0.0/16
     size: small
   ```

2. Add the file to `resources` in `fleet/kustomization.yaml`.
3. Open a pull request. Merging it creates the platform.

| Field | Rule |
|---|---|
| `metadata.name` | 2 to 20 lower case letters, digits or hyphens, starting with a letter |
| `spec.provider` | `aws`; cannot be changed |
| `spec.region` | AWS region; cannot be changed |
| `spec.cidr` | a private `/16` that no other platform uses; cannot be changed |
| `spec.size` | `small` (default), `medium` or `large` |
| `spec.externalDns.enabled`, `spec.certManager.enabled`, `spec.secrets.enabled` | `true` by default |

Reserved names: `core`, `platform`, `www`, `mail`, `api`, `smtp`, `ftp`, `autodiscover`, `docs`,
`idp`.

## Delete

Deleting destroys the cluster, its network and everything on it. There is no undo.

1. Add the annotation to the file, merge, and wait for Flux to apply it:

   ```yaml
   metadata:
     annotations:
       platform.logisticsonline.nl/allow-delete: "true"
   ```

2. Remove the file and its entry in `fleet/kustomization.yaml`, and merge. The platform keeps
   running. Wait for Flux to pick the commit up, or it may create the platform again.
3. Delete it in the foreground, which takes the parts down in order:

   ```bash
   kubectl delete platforms.platform.logisticsonline.nl dev -n platforms --cascade=foreground
   ```

If the child cluster is unreachable, the deletion waits. Check for leftover cloud resources before
forcing it.
