#!/usr/bin/env bash
# EKS only. Usage: ./scripts/setup-pod-identity.sh <eks-cluster-name>
set -euo pipefail
CLUSTER="$1"; ROLE=certlab-acm-podidentity
REGION=eu-west-2       # where the cluster is
ACM_REGION=us-east-1   # where certificates are imported
ACCOUNT=$(aws sts get-caller-identity --query Account --output text)

aws iam get-role --role-name "$ROLE" >/dev/null 2>&1 ||
  aws iam create-role --role-name "$ROLE" --assume-role-policy-document '{"Version":"2012-10-17","Statement":[
    {"Effect":"Allow","Principal":{"Service":"pods.eks.amazonaws.com"},"Action":["sts:AssumeRole","sts:TagSession"]}]}' >/dev/null

aws iam put-role-policy --role-name "$ROLE" --policy-name acm-import --policy-document "{
  \"Version\":\"2012-10-17\",\"Statement\":[
   {\"Effect\":\"Allow\",\"Action\":\"acm:ListCertificates\",\"Resource\":\"*\"},
   {\"Effect\":\"Allow\",\"Action\":[\"acm:ImportCertificate\",\"acm:GetCertificate\",\"acm:ListTagsForCertificate\",\"acm:AddTagsToCertificate\"],
    \"Resource\":\"arn:aws:acm:${ACM_REGION}:${ACCOUNT}:certificate/*\"}]}"

aws eks describe-addon --region "$REGION" --cluster-name "$CLUSTER" --addon-name eks-pod-identity-agent >/dev/null 2>&1 ||
  aws eks create-addon --region "$REGION" --cluster-name "$CLUSTER" --addon-name eks-pod-identity-agent >/dev/null

aws eks list-pod-identity-associations --region "$REGION" --cluster-name "$CLUSTER" \
  --namespace certlab --service-account vault-auth --query 'associations[0].associationId' --output text | grep -q '^a-' ||
  aws eks create-pod-identity-association --region "$REGION" --cluster-name "$CLUSTER" \
    --namespace certlab --service-account vault-auth --role-arn "arn:aws:iam::${ACCOUNT}:role/${ROLE}" >/dev/null
echo "Pod Identity ready for certlab/vault-auth."
