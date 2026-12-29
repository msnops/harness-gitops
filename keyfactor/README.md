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
