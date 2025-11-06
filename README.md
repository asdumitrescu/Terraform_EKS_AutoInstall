# Terraform EKS Auto Install

This repository provisions an Amazon EKS cluster, a managed node group, and the AWS Load Balancer Controller by combining Terraform and Helm. The project is organised into reusable Terraform modules and ships with helper scripts for bootstrapping and cleaning up the environment.

---

## Prerequisites

Ensure the following tools are installed locally before running the automation:

| Tool | Minimum Version | Notes |
| ---- | --------------- | ----- |
| [Terraform](https://developer.hashicorp.com/terraform/downloads) | 1.0+ | Used to provision AWS infrastructure |
| [AWS CLI v2](https://docs.aws.amazon.com/cli/latest/userguide/install-cliv2.html) | latest | Configure credentials with `aws configure` |
| [kubectl](https://kubernetes.io/docs/tasks/tools/) | 1.25+ | Interacts with the EKS control plane |
| [Helm](https://helm.sh/docs/intro/install/) | 3.11+ | Installs the AWS Load Balancer Controller chart |
| [jq](https://stedolan.github.io/jq/download/) | 1.6+ | Parses Terraform output when tagging subnets |

Optional:

- [Argo CD CLI](https://argo-cd.readthedocs.io/en/stable/cli_installation/) – required only if you intend to run `install_ArgoCD.sh`.

> **Tip:** Export `AWS_PROFILE` if you use named profiles and confirm access with `aws sts get-caller-identity` before continuing.

---

## Getting Started

1. **Clone the repository**
   ```bash
   git clone https://github.com/asdumitrescu/Terraform_EKS_AutoInstall.git
   cd Terraform_EKS_AutoInstall
   ```

2. **(Optional) Customise variables**

   Either edit `variables.tf` or create a `terraform.tfvars` file to override defaults. Example:

   ```hcl
   aws_region           = "us-west-2"
   cluster_name         = "platform-eks"
   desired_capacity     = 2
   max_capacity         = 4
   min_capacity         = 1
   public_subnet_cidrs  = ["10.0.10.0/24", "10.0.20.0/24"]
   private_subnet_cidrs = ["10.0.110.0/24", "10.0.120.0/24"]
   ```

   You can also override the cluster name and AWS region at runtime via environment variables:

   ```bash
   export CLUSTER_NAME=my-eks
   export AWS_REGION=us-west-2
   ```

3. **Deploy the cluster and controllers**

   ```bash
   chmod +x install.sh
   ./install.sh
   ```

   The script performs the following steps:

   1. Runs `terraform init` and `terraform apply` to create the VPC, EKS control plane, node group, and IAM roles.
   2. Waits until the cluster status becomes `ACTIVE` and updates your local kubeconfig.
   3. Creates the Kubernetes service account annotated with the IAM role provisioned by Terraform.
   4. Installs or upgrades the AWS Load Balancer Controller Helm chart.
   5. Tags public and private subnets so that Kubernetes can provision both internet-facing and internal load balancers.

   When the script finishes you should be able to verify the cluster with:

   ```bash
   kubectl get nodes
   helm list -n kube-system
   ```

---

## Optional: Install Argo CD

If you plan to deploy applications with Argo CD, run:

```bash
chmod +x install_ArgoCD.sh
./install_ArgoCD.sh
```

The script creates the `argocd` namespace, installs Argo CD via the official manifests, exposes the service as a `LoadBalancer`, and logs you in using the initial admin credentials.

---

## Cleanup

1. **Remove Kubernetes add-ons** – the provided cleanup script deletes common add-ons, load balancers, IAM roles, and namespaces that may block Terraform from destroying resources.

   ```bash
   chmod +x clean-cluster.sh
   ./clean-cluster.sh
   ```

   The script honours the `CLUSTER_NAME` and `AWS_REGION` environment variables (defaulting to `terraform-eks-demo` in `us-east-1`). Ensure they match the cluster you deployed.

2. **Destroy the infrastructure** – once the add-ons are removed, destroy all Terraform-managed resources.

   ```bash
   terraform destroy -auto-approve
   ```

---

## Repository Structure

```
.
├── main.tf                 # Root Terraform module orchestrating child modules
├── providers.tf            # Provider and data source configuration
├── variables.tf            # Default input variables
├── outputs.tf              # Useful outputs, including cluster and subnet details
├── modules/
│   ├── vpc/                # VPC, subnets, NAT, and route tables
│   ├── eks_cluster/        # EKS control plane, security groups, IAM roles, OIDC provider
│   ├── eks_node_group/     # Managed node group and worker node IAM role
│   └── iam/                # AWS Load Balancer Controller IAM role and policy
├── install.sh              # End-to-end provisioning and ALB controller installation script
├── install_ArgoCD.sh       # Optional Argo CD bootstrap script
└── clean-cluster.sh        # Helper to remove add-ons and IAM resources before destroy
```

---

## Module Overview

| Module | Description | Key Outputs |
| ------ | ----------- | ----------- |
| `modules/vpc` | Builds a dedicated VPC with public/private subnets, route tables, and optional NAT gateways. | `vpc_id`, `public_subnet_ids`, `private_subnet_ids` |
| `modules/eks_cluster` | Creates the EKS control plane, security groups, IAM role, and OIDC provider. | `cluster_name`, `cluster_endpoint`, `cluster_certificate_authority_data`, `oidc_provider_arn` |
| `modules/eks_node_group` | Provisions a managed node group with configurable capacity. | `node_group_name`, `node_iam_role_arn` |
| `modules/iam` | Creates the IAM role and policy for the AWS Load Balancer Controller service account. | `alb_controller_role_arn` |

---

## Troubleshooting

- **`terraform` command not found** – install Terraform and ensure it is available on your `PATH`.
- **`kubectl` fails with authentication errors** – rerun `aws eks update-kubeconfig --name <cluster> --region <region>` using the same credentials used for deployment.
- **Helm chart install fails with webhook errors** – confirm the Kubernetes API server is reachable from your workstation (the security group allows your public IP by default).
- **NAT gateway cost concerns** – set `create_nat_gateway = false` in `modules/vpc` inputs if you do not need outbound internet access from private subnets.

For further customization, explore the variable files inside each module and adjust tags, CIDR blocks, or scaling parameters as required.
