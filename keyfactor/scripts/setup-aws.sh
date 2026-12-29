#!/usr/bin/env bash
# kind only. Run after setup-lab.sh, with AWS CLI admin credentials for your own lab account.
set -euo pipefail
REGION=us-east-1   # must cover each default_region in cust.yml
ACCOUNT=$(aws sts get-caller-identity --query Account --output text)
USER_ARN="arn:aws:iam::${ACCOUNT}:user/certlab-vault"
ROLE_ARN="arn:aws:iam::${ACCOUNT}:role/certlab-acm-import"

aws iam get-user --user-name certlab-vault >/dev/null 2>&1 || aws iam create-user --user-name certlab-vault >/dev/null
aws iam get-role --role-name certlab-acm-import >/dev/null 2>&1 ||
  { sleep 10; aws iam create-role --role-name certlab-acm-import --assume-role-policy-document \
  "{\"Version\":\"2012-10-17\",\"Statement\":[{\"Effect\":\"Allow\",\"Principal\":{\"AWS\":\"${USER_ARN}\"},\"Action\":\"sts:AssumeRole\"}]}" >/dev/null; }

aws iam put-user-policy --user-name certlab-vault --policy-name assume-acm-role --policy-document \
  "{\"Version\":\"2012-10-17\",\"Statement\":[{\"Effect\":\"Allow\",\"Action\":\"sts:AssumeRole\",\"Resource\":\"${ROLE_ARN}\"}]}"

aws iam put-role-policy --role-name certlab-acm-import --policy-name acm-import --policy-document "{
  \"Version\":\"2012-10-17\",\"Statement\":[
   {\"Effect\":\"Allow\",\"Action\":\"acm:ListCertificates\",\"Resource\":\"*\"},
   {\"Effect\":\"Allow\",\"Action\":[\"acm:ImportCertificate\",\"acm:GetCertificate\",\"acm:ListTagsForCertificate\",\"acm:AddTagsToCertificate\"],
    \"Resource\":\"arn:aws:acm:${REGION}:${ACCOUNT}:certificate/*\"}]}"

# Replace any old access key; the new one goes straight into Vault, never to disk
for k in $(aws iam list-access-keys --user-name certlab-vault --query 'AccessKeyMetadata[].AccessKeyId' --output text); do
  aws iam delete-access-key --user-name certlab-vault --access-key-id "$k"
done
read -r KEY_ID SECRET <<<"$(aws iam create-access-key --user-name certlab-vault \
  --query 'AccessKey.[AccessKeyId,SecretAccessKey]' --output text)"

V="kubectl --context kind-certlab -n vault exec -i vault-0 -- vault"
$V secrets list | grep -q '^aws/' || $V secrets enable aws
printf '%s' "$SECRET" | $V write aws/config/root access_key="$KEY_ID" secret_key=- region="$REGION"
$V write aws/roles/acm-import credential_type=assumed_role role_arns="$ROLE_ARN" default_sts_ttl=15m max_sts_ttl=1h
echo 'path "aws/sts/acm-import" { capabilities = ["read", "update"] }' | $V policy write cert-acm -
$V write auth/kubernetes/role/cert-issuer bound_service_account_names=vault-auth \
  bound_service_account_namespaces=certlab token_policies=cert-issuer,cert-acm ttl=10m
echo "AWS access ready. New IAM keys can take a few seconds to work."
