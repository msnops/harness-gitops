#!/usr/bin/env python3
"""Give every customer namespace in cust.yml a certificate in Vault (and ACM)."""
import os, sys
from datetime import datetime, timedelta, timezone

import boto3, hvac, yaml
from cryptography import x509
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import rsa
from cryptography.x509.oid import NameOID

# Plays the part of TEMPLATE_COLLECTION_MAPPING in keyfactor.py
ISSUERS = {"internal": ("pki_internal", "lab"), "external": ("pki_external", "lab")}


def login(addr, role, namespace=None):
    client = hvac.Client(url=addr, namespace=namespace, timeout=30)
    if os.getenv("VAULT_TOKEN"):  # local testing only
        client.token = os.environ["VAULT_TOKEN"]
    else:
        path = os.getenv("VAULT_K8S_JWT_PATH", "/var/run/secrets/kubernetes.io/serviceaccount/token")
        with open(path) as fh:
            client.auth.kubernetes.login(
                role=role, jwt=fh.read().strip(),
                mount_point=os.getenv("VAULT_K8S_MOUNT", "kubernetes"))
    return client


def certificate_type(c, cfg, env, code):
    """cust.yml wins over certs.yaml. One value, or a map by env (sit) or env+code (sit2)."""
    value = c.get("certificate_type")
    if isinstance(value, dict):
        value = value.get(f"{env}{code}", value.get(env))
    value = value or cfg["certificate_type"]
    if value not in ISSUERS:
        raise ValueError(f"certificate_type must be internal or external, not {value!r} ({env}{code})")
    return value


def load_requests(cust_file, settings_file):
    """One request per customer namespace (<customer><env><code>) in cust.yml."""
    with open(cust_file) as fh:
        customers = (yaml.safe_load(fh) or {}).get("cust_summary")
    with open(settings_file) as fh:
        cfg = yaml.safe_load(fh)
    if not customers:
        raise ValueError(f"no cust_summary in {cust_file}")
    found = {}
    for customer, c in customers.items():
        for env in cfg["envs"]:
            for code in c.get("env_codes", {}).get(env, []):
                number = c.get("eks_cluster") or 1  # one number, or a number per env
                if isinstance(number, dict):
                    number = number.get(env) or 1
                words = {"customer": customer, "env": env, "code": code,
                         "namespace": f"{customer}{env}{code}",
                         "platform": c.get("platform", ""), "region": c.get("default_short_region", ""),
                         "cluster_env": cfg.get("cluster_env", {}).get(env, env), "cluster_number": number}
                words["cluster"] = cfg["cluster_name"].format(**words)
                req = {
                    "env": env,
                    "store": cfg["stores"][env],
                    "certificate_type": certificate_type(c, cfg, env, code),
                    "common_name": cfg["common_name"].format(**words),
                    "sans": [n.format(**words) for n in cfg.get("sans", [])],
                    "vault_mount": cfg["vault_mount"],
                    "vault_secret_path": cfg["vault_secret_path"].format(**words),
                    "cert_body_key": "tls.crt", "cert_chain_key": "ca.crt",
                    "private_key_key": "tls.key", "csr_key": "tls.csr",
                }
                if cfg.get("upload_to_acm"):
                    req["acm_region"] = c["default_region"]
                found[words["namespace"]] = req
    if not found:
        raise ValueError("cust.yml produced no certificates")
    return found


def read_secret(client, req):
    try:
        return client.secrets.kv.v2.read_secret_version(
            path=req["vault_secret_path"], mount_point=req["vault_mount"],
            raise_on_deleted_version=True)["data"]["data"]
    except hvac.exceptions.InvalidPath:
        return {}


def reason_to_issue(req, secret, renewal_days):
    keys = [req["cert_body_key"], req["private_key_key"], req["cert_chain_key"]]
    if not all(secret.get(k) for k in keys):
        return "missing"
    cert = x509.load_pem_x509_certificate(secret[req["cert_body_key"]].encode())
    sans = cert.extensions.get_extension_for_class(x509.SubjectAlternativeName).value
    if set(sans.get_values_for_type(x509.DNSName)) != {req["common_name"], *req["sans"]}:
        return "names changed"
    if secret.get("certificate_type") != req["certificate_type"]:
        return "issuer changed"
    if cert.not_valid_after_utc - datetime.now(timezone.utc) <= timedelta(days=renewal_days):
        return "expiring"
    return None


def issue(ca, store, req):
    mount, role = ISSUERS[req["certificate_type"]]
    cn = req["common_name"]
    key = rsa.generate_private_key(public_exponent=65537, key_size=2048)
    names = [cn, *req["sans"]]
    csr = (x509.CertificateSigningRequestBuilder()
           .subject_name(x509.Name([x509.NameAttribute(NameOID.COMMON_NAME, cn)]))
           .add_extension(x509.SubjectAlternativeName([x509.DNSName(n) for n in names]), critical=False)
           .sign(key, hashes.SHA256()))
    csr_pem = csr.public_bytes(serialization.Encoding.PEM).decode()
    data = ca.secrets.pki.sign_certificate(
        name=role, csr=csr_pem, common_name=cn, mount_point=mount,
        extra_params={"alt_names": ",".join(names), "ttl": "2160h"})["data"]
    # Written only after signing succeeds, so a failure never leaves key and cert mismatched
    store.secrets.kv.v2.create_or_update_secret(
        path=req["vault_secret_path"], mount_point=req["vault_mount"],
        secret={
            req["cert_body_key"]: data["certificate"] + "\n",
            req["private_key_key"]: key.private_bytes(
                serialization.Encoding.PEM, serialization.PrivateFormat.PKCS8,
                serialization.NoEncryption()).decode(),
            req["cert_chain_key"]: "\n".join(data.get("ca_chain") or [data["issuing_ca"]]) + "\n",
            req["csr_key"]: csr_pem,
            "serial_number": data["serial_number"],
            "certificate_type": req["certificate_type"],
        })
    return data["serial_number"]


def acm_client(client, region):
    """Pod Identity (or credentials in the environment), otherwise short-lived ones from Vault."""
    if os.getenv("AWS_CONTAINER_CREDENTIALS_FULL_URI") or os.getenv("AWS_ACCESS_KEY_ID"):
        return boto3.client("acm", region_name=region)
    creds = client.secrets.aws.generate_credentials(name="acm-import", endpoint="sts")["data"]
    return boto3.client(
        "acm", region_name=region, aws_access_key_id=creds["access_key"],
        aws_secret_access_key=creds["secret_key"], aws_session_token=creds["security_token"])


def serial_of(pem):
    return x509.load_pem_x509_certificate(pem.encode()).serial_number


def find_arn(acm, tag):
    for page in acm.get_paginator("list_certificates").paginate():
        for item in page["CertificateSummaryList"]:
            arn = item["CertificateArn"]
            if tag in acm.list_tags_for_certificate(CertificateArn=arn)["Tags"]:
                return arn
    return None


def sync_acm(acm, tag_value, req, secret):
    """Import, or re-import on the same ARN, only when ACM differs from Vault."""
    tag = {"Key": "certlab-name", "Value": tag_value}
    body = secret[req["cert_body_key"]]
    args = {"Certificate": body.encode(), "PrivateKey": secret[req["private_key_key"]].encode(),
            "CertificateChain": secret[req["cert_chain_key"]].encode()}
    arn = find_arn(acm, tag)
    if not arn:
        return f"imported {acm.import_certificate(Tags=[tag], **args)['CertificateArn']}"
    if serial_of(acm.get_certificate(CertificateArn=arn)["Certificate"]) == serial_of(body):
        return f"up to date {arn}"
    acm.import_certificate(CertificateArn=arn, **args)
    return f"re-imported {arn}"


def main():
    cust_file, settings_file = sys.argv[1:3]
    renewal_days = int(os.getenv("RENEWAL_DAYS", "30"))
    ca, stores, failed = login(os.environ["VAULT_ADDR"], os.getenv("VAULT_ROLE")), {}, []
    for name, req in load_requests(cust_file, settings_file).items():
        try:
            target = req["store"]
            key = (target["addr"], target["namespace"])
            if key not in stores:
                stores[key] = login(target["addr"], target["role"], target["namespace"])
            store = stores[key]
            reason = reason_to_issue(req, read_secret(store, req), renewal_days)
            if reason:
                print(f"{name}: issued ({reason}), serial {issue(ca, store, req)}")
            else:
                print(f"{name}: up to date")
            if req.get("acm_region"):  # also retries an upload that failed earlier
                acm = acm_client(ca, req["acm_region"])
                print(f"{name}: ACM {sync_acm(acm, req['env'] + '/' + name, req, read_secret(store, req))}")
        except Exception as exc:  # keep going, fail the run at the end
            print(f"{name}: FAILED: {exc}")
            failed.append(name)
    if failed:
        sys.exit(f"failed: {', '.join(failed)}")


if __name__ == "__main__":
    main()
