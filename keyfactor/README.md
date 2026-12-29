# Certificates from cust.yml

Commit to `global_config` `main` (cust.yml) -> Harness trigger -> Kubernetes Job -> Vault PKI -> OpenBao KV + ACM.

Copy this folder to `harness-gitops/certlab/`. `global_config` needs no new files.

1. Run `./scripts/setup-lab.sh` (needs Docker, kind, kubectl, helm).
2. ACM: run `./scripts/setup-aws.sh` on your own lab account, or set `upload_to_acm: false`
   in `certs.yaml`. On EKS use `./scripts/setup-pod-identity.sh <cluster>` instead.
3. Push `certlab/` to `harness-gitops` `main`.
4. In Harness: a delegate in the cluster, a GitHub connector `github_lab` that can create
   webhooks on global_config, the pipeline and the two triggers from `harness/`.
   Change `orgIdentifier` / `projectIdentifier` if your project differs.
5. Run the pipeline by hand, then add an env code in cust.yml and commit.
6. Check: `kubectl -n bao-dev exec bao-dev-0 -- env BAO_NAMESPACE=sysdev1 bao kv get kv/tls/eks-ptp-nv-dev-1/dwldev1`

## On Floci EKS (replaces steps 1 and 2)
1. Copy `terraform/certlab_pod_identity.tf` into your Terraform-Azure folder and `terraform apply`.
2. `$env:KUBECONFIG="kubeconfigs/eks-ptp-nv-dev-1"`, then in bash (WSL or Git Bash) run
   `USE_CURRENT_CONTEXT=1 ./scripts/setup-lab.sh`. Skip `setup-aws.sh`.
3. Install the Harness delegate in that same cluster.

Floci injects the credentials and endpoint into the Job when its Pod Identity webhook and TLS
are on. If the log shows an AWS credentials error instead, add these to the Job's `env` in
`harness/pipeline.yaml`, using an IP address that pods can reach Floci on:

    - {name: AWS_ENDPOINT_URL, value: "http://<floci-ip>:4566"}
    - {name: AWS_ACCESS_KEY_ID, value: test}
    - {name: AWS_SECRET_ACCESS_KEY, value: test}

## Internal or external
The default is `certificate_type` in `certs.yaml`. Override it per customer in `cust.yml`:

    cust_summary:
      dwl:
        certificate_type: external          # all of this customer's certificates

or by env, or a single namespace (most specific wins):

        certificate_type: {prod: external, sit2: external}

Anything not listed uses the default. A change re-issues the certificate and re-imports it to the same ACM ARN.

## Who does what
- `vault` (HashiCorp Vault): signs certificates and issues AWS credentials, like Keyfactor.
- `bao-dev` (namespace sysdev1) and `bao` (syssit1, sysprod1): store the certificates.
  For uat, add `uat` to `envs`, a `stores` entry and `sysuat1` in setup-lab.sh.

- Both repos are cloned without credentials because they are public.
- Removing a customer does not delete or revoke its certificate.
- Edits to `certs.yaml` apply at the next cust.yml commit or the daily run.
- Vault dev mode loses data on restart: run the setup scripts again.
