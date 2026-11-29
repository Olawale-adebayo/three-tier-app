# Three-Tier Web Application on AWS

A task-board app built as a classic three-tier architecture, packaged in containers and deployed to AWS with Terraform.

| Tier | Local (Docker Compose) | AWS |
|---|---|---|
| 1 · Presentation | Nginx container | ECS Fargate behind a public ALB |
| 2 · Application | Node.js/Express container | ECS Fargate (private subnets, auto scaling) |
| 3 · Data | MySQL 8 container | RDS MySQL (private DB subnets, TLS, Secrets Manager) |

Also included: IAM least-privilege roles, ECR with image scanning, CloudWatch Logs / Container Insights / alarms / dashboard, SNS email alerts, VPC Flow Logs, and a GitHub Actions pipeline that deploys through OIDC.

## Quick start

```bash
# Local
make up && make smoke          # http://localhost:8080

# AWS (full walkthrough with expected terminal output: GUIDE.md)
cd terraform/bootstrap && terraform init && terraform apply
cd .. && cp backend.hcl.example backend.hcl && cp terraform.tfvars.example terraform.tfvars
terraform init -backend-config=backend.hcl
terraform apply -target=module.ecr
../scripts/push-images.sh latest
terraform apply
../scripts/smoke-test.sh "$(terraform output -raw app_url)"
```

**Read [GUIDE.md](GUIDE.md)** for the step-by-step analysis.
