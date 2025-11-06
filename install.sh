#!/usr/bin/env bash
set -euo pipefail

log() {
  printf '==> %s\n' "$*"
}

error() {
  printf 'ERROR: %s\n' "$*" >&2
}

REQUIRED_CMDS=(terraform aws kubectl helm jq)
for cmd in "${REQUIRED_CMDS[@]}"; do
  if ! command -v "$cmd" >/dev/null 2>&1; then
    error "Missing required command: $cmd"
    exit 1
  fi
done

CLUSTER_NAME_DEFAULT=${TF_VAR_cluster_name:-terraform-eks-demo}
AWS_REGION_DEFAULT=${TF_VAR_aws_region:-us-east-1}
CLUSTER_NAME=${CLUSTER_NAME:-$CLUSTER_NAME_DEFAULT}
AWS_REGION=${AWS_REGION:-$AWS_REGION_DEFAULT}
MAX_RETRIES=${MAX_RETRIES:-30}
RETRY_INTERVAL=${RETRY_INTERVAL:-30}

log "Initializing Terraform back-end and providers"
terraform init -input=false >/dev/null

log "Applying Terraform configuration (this may take several minutes)"
terraform apply -auto-approve

if CLUSTER_NAME_OUTPUT=$(terraform output -raw cluster_name 2>/dev/null); then
  CLUSTER_NAME=$CLUSTER_NAME_OUTPUT
fi

if AWS_REGION_OUTPUT=$(terraform output -raw aws_region 2>/dev/null); then
  AWS_REGION=$AWS_REGION_OUTPUT
fi

log "Waiting for EKS cluster '${CLUSTER_NAME}' in '${AWS_REGION}' to become ACTIVE (max ${MAX_RETRIES} attempts)"
STATUS=""
for ((i = 1; i <= MAX_RETRIES; i++)); do
  if STATUS=$(aws eks describe-cluster --name "$CLUSTER_NAME" --region "$AWS_REGION" --query 'cluster.status' --output text 2>/dev/null); then
    if [[ "$STATUS" == "ACTIVE" ]]; then
      log "Cluster is ACTIVE"
      break
    fi
    log "Cluster status is '${STATUS}'. Waiting (${i}/${MAX_RETRIES})..."
  else
    log "Cluster not returned by API yet (${i}/${MAX_RETRIES}). Waiting..."
  fi
  sleep "$RETRY_INTERVAL"
  STATUS=""
done

if [[ "$STATUS" != "ACTIVE" ]]; then
  error "EKS cluster did not become ACTIVE within the allotted time"
  exit 1
fi

log "Updating kubeconfig"
aws eks update-kubeconfig --name "$CLUSTER_NAME" --region "$AWS_REGION"

log "Retrieving Terraform outputs"
if ! ALB_CONTROLLER_ROLE_ARN=$(terraform output -raw alb_controller_role_arn 2>/dev/null); then
  error "Unable to read 'alb_controller_role_arn' from Terraform outputs"
  exit 1
fi

if ! VPC_ID=$(terraform output -raw vpc_id 2>/dev/null); then
  error "Unable to read 'vpc_id' from Terraform outputs"
  exit 1
fi

log "Creating/patching aws-load-balancer-controller service account"
kubectl apply -f - <<EOF_K8S
apiVersion: v1
kind: ServiceAccount
metadata:
  name: aws-load-balancer-controller
  namespace: kube-system
  annotations:
    eks.amazonaws.com/role-arn: ${ALB_CONTROLLER_ROLE_ARN}
EOF_K8S

log "Adding or updating EKS Helm repository"
helm repo add eks https://aws.github.io/eks-charts --force-update >/dev/null
helm repo update >/dev/null

log "Installing or upgrading AWS Load Balancer Controller"
helm upgrade -i aws-load-balancer-controller eks/aws-load-balancer-controller -n kube-system \
  --set clusterName="$CLUSTER_NAME" \
  --set serviceAccount.create=false \
  --set serviceAccount.name=aws-load-balancer-controller \
  --set region="$AWS_REGION" \
  --set vpcId="$VPC_ID"

log "Tagging public subnets for external load balancers"
if PUBLIC_SUBNET_IDS=$(terraform output -json public_subnet_ids 2>/dev/null | jq -r '.[]'); then
  while read -r SUBNET_ID; do
    [[ -z "$SUBNET_ID" ]] && continue
    aws ec2 create-tags --resources "$SUBNET_ID" --region "$AWS_REGION" --tags \
      Key=kubernetes.io/role/elb,Value=1 \
      Key=kubernetes.io/cluster/${CLUSTER_NAME},Value=shared >/dev/null
  done <<<"$PUBLIC_SUBNET_IDS"
else
  error "Unable to read public subnet IDs from Terraform outputs"
  exit 1
fi

log "Tagging private subnets for internal load balancers"
if PRIVATE_SUBNET_IDS=$(terraform output -json private_subnet_ids 2>/dev/null | jq -r '.[]'); then
  while read -r SUBNET_ID; do
    [[ -z "$SUBNET_ID" ]] && continue
    aws ec2 create-tags --resources "$SUBNET_ID" --region "$AWS_REGION" --tags \
      Key=kubernetes.io/role/internal-elb,Value=1 \
      Key=kubernetes.io/cluster/${CLUSTER_NAME},Value=shared >/dev/null
  done <<<"$PRIVATE_SUBNET_IDS"
else
  error "Unable to read private subnet IDs from Terraform outputs"
  exit 1
fi

log "Deployment completed successfully"
