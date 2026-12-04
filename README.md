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

## 🔐 DevSecOps security lab

On the `security-lab` branch I hardened this app layer by layer: first breaking it on purpose to see each attack work, then fixing it and proving the fix.

| Layer | Threat | What I did | How I proved it |
|---|---|---|---|
| **Application** | SQL injection | Added a search endpoint, exploited it (`OR 1=1`, `UNION` to leak DB user, IP and version), then fixed it with a **parameterized query** + input validation | Both attacks return `[]` after the fix; unit tests cover the endpoint |
| **Database** | Over-privileged app user | Replaced `ALL PRIVILEGES` with `SELECT, INSERT, UPDATE, DELETE, CREATE` (**least privilege**) | `DROP TABLE` as the app user fails with `ERROR 1142` |
| **Browser** | Stored XSS | Reproduced it with `innerHTML` + an `<img onerror>` payload, blocked it with a **Content Security Policy**, fixed it with **output encoding** (`textContent`) | No script runs; the browser console shows the CSP block |
| **API** | Abuse / brute force | Added **Helmet** security headers and **per-IP rate limiting** (100 req/min) | 110 requests → ~100 `200`s, then `429 Too Many Requests` |
| **Network** | Lateral movement to the DB | Audited private subnets (no internet route) and the security-group chain, then added a **stateless NACL** on the DB subnets (3306 in, ephemeral ports out, from app subnets only) | RDS unreachable from outside; smoke tests pass through the NACL |
| **Edge** | Known attack patterns, floods | Terraform module for **AWS WAF**: Common, SQLi and Known Bad Inputs managed rules + a per-IP rate-based rule, logging to CloudWatch | Attack payloads return `403` from the WAF |
| **Secrets** | Credential exposure, MITM | Verified the RDS password is generated and **rotated by RDS** in Secrets Manager and injected into ECS; turned on **TLS certificate verification** for the DB connection using the Amazon RDS CA bundle | No plaintext password in Terraform state; backend logs `database ready` with verification on |
| **Pipeline** | Vulnerabilities reaching production | Added **npm audit**, **Semgrep** (SAST), **Gitleaks** (secrets), **Trivy** (Terraform + images) and **OWASP ZAP** (DAST) to GitHub Actions; deploy `needs` all of them. **Dependabot** opens weekly update PRs | A failed scan blocks the deploy |

### Run the security tests locally

```bash
make up                                   # start all three tiers
cd backend && npm install && npm test     # unit tests (no database needed)

# The SQL injection attempt now returns an empty list
curl -s -G http://localhost:8080/api/tasks/search --data-urlencode "q=zzz' OR 1=1 -- "

# Security headers and rate-limit headers
curl -sI http://localhost:8080/api/tasks | grep -i -E "ratelimit|x-content-type|strict-transport"
curl -sI http://localhost:8080 | grep -i content-security
```

### Key lessons

- **Defence in depth:** every layer above stops something the others might miss.
- **A successful injection can look like a normal request.** It returned HTTP 200 and left no trace in the app logs, so prevention matters more than detection.
- **Tests and CI gates keep fixes fixed.** If anyone reintroduces a vulnerability, the pipeline blocks the deploy.

> ⚠️ All attacks were run only against my own app, locally and in my own AWS account.
