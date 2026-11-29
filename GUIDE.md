# Three-Tier Web Application on AWS: Step-by-Step Guide

Docker · Docker Compose · Terraform · IAM · ECR · ECS Fargate · ALB · RDS MySQL · Secrets Manager · CloudWatch · SNS · GitHub Actions

> **About the terminal output in this guide.** Each command has a block showing what you should see.
> These are sample outputs. Account IDs (`123456789012`), resource IDs, hashes, timestamps and
> DNS names will differ for you. If your output matches the overall shape (same success lines,
> same resource counts), that step worked.

---

## Table of contents

0. [Architecture analysis](#step-0--architecture-analysis)
1. [Install and verify the tools](#step-1--install-and-verify-the-tools)
2. [Create an IAM user and configure the AWS CLI](#step-2--create-an-iam-user-and-configure-the-aws-cli)
3. [Explore the project](#step-3--explore-the-project)
4. [Run the backend unit tests](#step-4--run-the-backend-unit-tests)
5. [Build the Docker images](#step-5--build-the-docker-images)
6. [Run all three tiers locally with Docker Compose](#step-6--run-all-three-tiers-locally-with-docker-compose)
7. [Bootstrap Terraform remote state](#step-7--bootstrap-terraform-remote-state)
8. [Initialise and validate the main Terraform stack](#step-8--initialise-and-validate-the-main-terraform-stack)
9. [Create the ECR repositories](#step-9--create-the-ecr-repositories)
10. [Push the images to ECR](#step-10--push-the-images-to-ecr)
11. [Plan and apply the full infrastructure](#step-11--plan-and-apply-the-full-infrastructure)
12. [Verify every tier on AWS](#step-12--verify-every-tier-on-aws)
13. [CloudWatch: logs, Logs Insights, alarms, dashboard](#step-13--cloudwatch-logs-logs-insights-alarms-dashboard)
14. [Check the IAM roles](#step-14--check-the-iam-roles)
15. [Debug inside a running container (ECS Exec)](#step-15--debug-inside-a-running-container-ecs-exec)
16. [CI/CD with GitHub Actions (OIDC)](#step-16--cicd-with-github-actions-oidc)
17. [Auto scaling and rolling deployments](#step-17--auto-scaling-and-rolling-deployments)
18. [Troubleshooting](#step-18--troubleshooting)
19. [Cost and teardown](#step-19--cost-and-teardown)

---

## Step 0: Architecture analysis

```
                        Internet
                           │
                  ┌────────▼────────┐   Public subnets (10.0.0.0/24, 10.0.1.0/24)
                  │   ALB  :80/:443 │   SG: 80/443 from 0.0.0.0/0
                  └───┬─────────┬───┘
            /*        │         │   /api/*
     ┌────────────────▼──┐   ┌──▼─────────────────┐   Private app subnets (10.0.10.0/24, 10.0.11.0/24)
     │ TIER 1: WEB       │   │ TIER 2: APP        │   Outbound only, via NAT gateway
     │ ECS Fargate       │   │ ECS Fargate        │
     │ Nginx :80         │   │ Node.js API :3000  │──── Secrets Manager (DB credentials)
     │ SG: 80 from ALB   │   │ SG: 3000 from ALB  │
     └───────────────────┘   └─────────┬──────────┘
                                       │ 3306 (TLS enforced)
                             ┌─────────▼──────────┐   Private DB subnets (10.0.20.0/24, 10.0.21.0/24)
                             │ TIER 3: DATA       │   No internet route at all
                             │ RDS MySQL 8.0      │
                             │ SG: 3306 from APP  │
                             └────────────────────┘

  Across all tiers: CloudWatch Logs · Container Insights · Alarms → SNS email · Dashboard · VPC Flow Logs
  Images: ECR (scan on push)   Infra: Terraform (S3 remote state)   Deploys: GitHub Actions via OIDC
```

### Why each tier is separated

| Tier | Runs | Subnet | Accepts traffic from | Why |
|---|---|---|---|---|
| Edge | Application Load Balancer | Public | Internet (80/443) | The only internet-facing component. Terminates TLS and routes by path. |
| 1: Web | Nginx container serving the static UI | Private app | ALB security group only | Users can't reach a container directly. |
| 2: App | Node.js/Express REST API | Private app | ALB security group only | Business logic. Scales on its own, separately from the UI. |
| 3: Data | RDS MySQL | Private DB | Backend security group only | No route to the internet. Only the API can connect. |

Security groups refer to each other instead of to IP ranges. The rule is "the DB accepts 3306 from
anything in the backend SG", so it keeps working as tasks scale up and down and change IPs.

### Tool map: what each tool does here

| Tool | Role in this project | Where |
|---|---|---|
| **Docker** | Packages the web and app tiers as images (multi-stage, non-root, healthchecks) | `frontend/Dockerfile`, `backend/Dockerfile` |
| **Docker Compose** | Runs all 3 tiers on your laptop, on separate networks | `docker-compose.yml` |
| **Terraform** | Builds all of the AWS infrastructure as code, in modules | `terraform/` |
| **IAM** | Least-privilege roles: task execution, task runtime, flow logs, CI deploy (OIDC) | `terraform/modules/iam` |
| **ECR** | Private image registry with vulnerability scanning | `terraform/modules/ecr` |
| **ECS Fargate** | Runs containers without servers. Rolling deploys with automatic rollback | `terraform/modules/ecs` |
| **ALB** | Load balancing, health checks, `/api/*` path routing | `terraform/modules/alb` |
| **RDS** | Managed MySQL: encrypted, backed up, TLS enforced | `terraform/modules/database` |
| **Secrets Manager** | Stores the DB password (generated by RDS, never written in code) | `manage_master_user_password` |
| **CloudWatch** | Logs, Container Insights, metric filters, alarms, dashboard | `terraform/modules/monitoring` |
| **SNS** | Sends alarm notifications by email | `terraform/modules/monitoring` |
| **GitHub Actions** | Test → validate → build → push → deploy, with no stored AWS keys | `.github/workflows/ci-cd.yml` |

### Request flow

1. The browser requests `http://<alb>/`. The ALB's default rule sends it to the **frontend** target group, and Nginx returns `index.html`.
2. The page's JavaScript calls `/api/tasks`. The ALB rule `/api/*` sends it to the **backend** target group.
3. The backend runs SQL over TLS against **RDS** and returns JSON.
4. Each container writes logs to stdout. The `awslogs` driver ships them to **CloudWatch Logs**. Metric filters and alarms watch them.

---

## Step 1: Install and verify the tools

Install: Git, Docker Desktop (or Docker Engine + Compose plugin), AWS CLI v2, Terraform ≥ 1.10, Node.js ≥ 20.
On macOS: `brew install git awscli terraform node` + Docker Desktop. On Ubuntu, use the official apt repositories for Docker and HashiCorp.

```bash
git --version
```
```
git version 2.47.1
```

```bash
docker --version && docker compose version
```
```
Docker version 27.4.0, build bde2b89
Docker Compose version v2.31.0
```

```bash
aws --version
```
```
aws-cli/2.22.10 Python/3.12.6 Linux/6.8.0-49-generic exe/x86_64.ubuntu.24
```

```bash
terraform -version
```
```
Terraform v1.10.3
on linux_amd64
```

```bash
node --version && npm --version
```
```
v22.12.0
10.9.0
```

**Analysis:** Terraform 1.10+ is required because the S3 backend uses `use_lockfile = true` (native S3 state locking, no DynamoDB table). The AWS provider is pinned to `~> 6.0`.

---

## Step 2: Create an IAM user and configure the AWS CLI

Don't use the root account. In the AWS console go to **IAM → Users → Create user**. Call it `terraform-admin` and attach `AdministratorAccess` (for learning; in a company you'd use IAM Identity Center/SSO). Then create an **access key** for "Command Line Interface".

```bash
aws configure
```
```
AWS Access Key ID [None]: AKIAXXXXXXXXXXXXXXXX
AWS Secret Access Key [None]: ****************************************
Default region name [None]: us-east-1
Default output format [None]: json
```

```bash
aws sts get-caller-identity
```
```json
{
    "UserId": "AIDAXXXXXXXXXXXXXXXXX",
    "Account": "123456789012",
    "Arn": "arn:aws:iam::123456789012:user/terraform-admin"
}
```

**Analysis:** `get-caller-identity` shows which identity Terraform will use. Check that the `Account` is the one you expect before you create anything. If you use SSO instead: `aws configure sso` then `aws sso login`.

---

## Step 3: Explore the project

```bash
unzip three-tier-app.zip && cd three-tier-app
tree -a -I node_modules
```
```
.
├── .github/workflows/ci-cd.yml      # CI/CD pipeline
├── .gitignore
├── GUIDE.md                         # this guide
├── Makefile                         # shortcuts (make help)
├── README.md
├── backend/                         # TIER 2: application (Node.js API)
│   ├── .dockerignore
│   ├── Dockerfile
│   ├── package.json
│   ├── src/{app.js,db.js,logger.js,server.js}
│   └── test/app.test.js
├── database/init.sql                # TIER 3 seed data for local runs
├── docker-compose.yml               # local 3-tier stack
├── frontend/                        # TIER 1: presentation (Nginx + static UI)
│   ├── Dockerfile
│   ├── nginx.conf.template
│   └── src/{index.html,app.js,styles.css}
├── scripts/
│   ├── push-images.sh
│   └── smoke-test.sh
└── terraform/
    ├── bootstrap/main.tf            # S3 bucket for remote state
    ├── main.tf  variables.tf  outputs.tf  versions.tf
    ├── terraform.tfvars.example  backend.hcl.example
    └── modules/
        ├── network/     # VPC, subnets per tier, NAT, flow logs
        ├── security/    # security groups chained tier to tier
        ├── iam/         # ECS roles, flow-logs role, GitHub OIDC role
        ├── ecr/         # image repositories
        ├── database/    # RDS MySQL + Secrets Manager
        ├── alb/         # load balancer + path routing
        ├── ecs/         # Fargate cluster, services, autoscaling, log groups
        └── monitoring/  # CloudWatch alarms, dashboard, SNS

20 directories, 37 files
```

```bash
chmod +x scripts/*.sh && make help
```
```
  help       Show this help
  up         Run all three tiers locally with Docker Compose
  down       Stop the local stack (keeps the DB volume)
  logs       Follow local container logs
  test       Run backend unit tests
  smoke      Smoke test the local stack
  tf-init    terraform init with the S3 backend
  tf-plan    terraform plan
  tf-apply   terraform apply the saved plan
  push       Build and push images to ECR (TAG=latest)
  deploy     Push images and force ECS to roll out new tasks
  destroy    Tear down all AWS resources
```

---

## Step 4: Run the backend unit tests

```bash
cd backend
npm install
```
```
added 77 packages, and audited 78 packages in 3s

15 packages are looking for funding
  run `npm fund` for details

found 0 vulnerabilities
```

```bash
npm test
```
```
> three-tier-backend@1.0.0 test
> node --test

{"timestamp":"2026-11-28T22:10:01.412Z","level":"info","service":"backend","message":"request","method":"GET","path":"/api/health","status":200,"duration_ms":3}
...
✔ health endpoint reports ok (21.4ms)
✔ create, list, toggle and delete a task (14.9ms)
✔ rejects empty title (2.7ms)
ℹ tests 3
ℹ suites 0
ℹ pass 3
ℹ fail 0
ℹ cancelled 0
ℹ skipped 0
ℹ todo 0
ℹ duration_ms 312.8
```

```bash
cd ..
```

**Analysis:** The API takes its data layer as a parameter (`createApp(repo)`). Tests pass in an in-memory repo, so CI needs no database. Production passes `mysqlRepo(pool)`. The JSON lines you see are the same structured logs CloudWatch will index later.

---

## Step 5: Build the Docker images

```bash
docker build -t tta-backend:local ./backend
```
```
[+] Building 18.6s (12/12) FINISHED                                   docker:default
 => [internal] load build definition from Dockerfile                            0.0s
 => [internal] load metadata for docker.io/library/node:22-alpine               1.2s
 => [deps 1/4] FROM docker.io/library/node:22-alpine@sha256:...                 4.1s
 => [deps 2/4] WORKDIR /app                                                     0.1s
 => [deps 3/4] COPY package*.json ./                                            0.0s
 => [deps 4/4] RUN npm install --omit=dev && npm cache clean --force            9.8s
 => [stage-1 3/5] COPY --from=deps /app/node_modules ./node_modules             0.3s
 => [stage-1 4/5] COPY package.json ./                                          0.0s
 => [stage-1 5/5] COPY src ./src                                                0.0s
 => exporting to image                                                          0.4s
 => => naming to docker.io/library/tta-backend:local                            0.0s
```

```bash
docker build -t tta-frontend:local ./frontend
```
```
[+] Building 3.9s (9/9) FINISHED                                      docker:default
 => [internal] load metadata for docker.io/library/nginx:1.27-alpine            1.0s
 => [1/4] FROM docker.io/library/nginx:1.27-alpine@sha256:...                   2.1s
 => [2/4] RUN rm /etc/nginx/conf.d/default.conf                                 0.3s
 => [3/4] COPY nginx.conf.template /etc/nginx/templates/default.conf.template   0.0s
 => [4/4] COPY src/ /usr/share/nginx/html/                                      0.0s
 => => naming to docker.io/library/tta-frontend:local                           0.0s
```

```bash
docker images | grep tta
```
```
tta-frontend   local   3f1c2a9d7b11   10 seconds ago   48.2MB
tta-backend    local   9a8e77c0d4f2   30 seconds ago   162MB
```

**Analysis:**
- **Multi-stage build (backend):** `npm install` runs in a throwaway stage. Only `node_modules` and `src` go into the final image, which keeps it smaller and removes build tooling.
- **Non-root:** the backend runs as the built-in `node` user. If someone breaks into the process, they don't get root in the container.
- **HEALTHCHECK:** Docker and Compose can tell when a container is unhealthy. On AWS, ALB health checks do the same job.
- **nginx templates:** the official image runs `envsubst` on `/etc/nginx/templates/*.template` at startup. The same image works locally (DNS `127.0.0.11`) and on ECS (VPC DNS `10.0.0.2`).

---

## Step 6: Run all three tiers locally with Docker Compose

```bash
docker compose up -d --build
```
```
[+] Running 7/7
 ✔ Network three-tier-app_app       Created                               0.1s
 ✔ Network three-tier-app_data      Created                               0.1s
 ✔ Volume "three-tier-app_db-data"  Created                               0.0s
 ✔ Container tta-db                 Healthy                              21.3s
 ✔ Container tta-backend            Started                              21.5s
 ✔ Container tta-frontend           Started                              21.7s
```

```bash
docker compose ps
```
```
NAME           IMAGE                COMMAND                  SERVICE    STATUS                    PORTS
tta-backend    tta-backend:local    "docker-entrypoint.s…"   backend    Up 40 seconds (healthy)   3000/tcp
tta-db         mysql:8.0            "docker-entrypoint.s…"   db         Up 61 seconds (healthy)   3306/tcp, 33060/tcp
tta-frontend   tta-frontend:local   "/docker-entrypoint.…"   frontend   Up 40 seconds (healthy)   0.0.0.0:8080->80/tcp
```

```bash
docker compose logs backend
```
```
tta-backend  | {"timestamp":"2026-11-28T22:14:05.118Z","level":"info","service":"backend","message":"database ready","attempt":1}
tta-backend  | {"timestamp":"2026-11-28T22:14:05.121Z","level":"info","service":"backend","message":"backend listening","port":3000}
```

```bash
curl -s http://localhost:8080/api/health
```
```json
{"status":"ok","db":"up"}
```

```bash
curl -s http://localhost:8080/api/tasks
```
```json
[{"id":3,"title":"Check the CloudWatch dashboard","done":false,"created_at":"2026-11-28T22:13:44.000Z"},{"id":2,"title":"Run terraform plan","done":false,"created_at":"2026-11-28T22:13:44.000Z"},{"id":1,"title":"Build the Docker images","done":true,"created_at":"2026-11-28T22:13:44.000Z"}]
```

```bash
./scripts/smoke-test.sh http://localhost:8080
```
```
Smoke testing http://localhost:8080
  PASS  web tier serves index.html (200)
  PASS  app tier healthy and DB reachable: {"status":"ok","db":"up"}
  PASS  data tier write: created task id=4
  PASS  data tier read: task listed
  PASS  cleanup: task deleted (204)
All checks passed.
```

Open **http://localhost:8080** in a browser. The badge should say *API ok · DB up*.

**Prove the tiers are isolated:** the frontend is not on the `data` network, so it can't reach MySQL:

```bash
docker exec tta-frontend sh -c "nc -zv -w 2 db 3306"
```
```
nc: bad address 'db'
```

```bash
docker compose down
```
```
[+] Running 5/5
 ✔ Container tta-frontend        Removed   0.4s
 ✔ Container tta-backend         Removed   0.6s
 ✔ Container tta-db              Removed   1.9s
 ✔ Network three-tier-app_app    Removed   0.2s
 ✔ Network three-tier-app_data   Removed   0.3s
```

**Analysis:** `depends_on: condition: service_healthy` makes the backend wait for MySQL to answer `mysqladmin ping`. The backend also retries its own connection (`migrate()` makes 10 attempts), which is what matters on AWS, because ECS has no `depends_on` across services. Use `docker compose down -v` to also delete the database volume.

---

## Step 7: Bootstrap Terraform remote state

Terraform state records every resource it manages. Keep it in S3, not on your laptop.

```bash
cd terraform/bootstrap
terraform init
```
```
Initializing the backend...
Initializing provider plugins...
- Finding hashicorp/aws versions matching "~> 6.0"...
- Installing hashicorp/aws v6.21.0...
- Installed hashicorp/aws v6.21.0 (signed by HashiCorp)
Terraform has created a lock file .terraform.lock.hcl to record the provider
selections it made above.

Terraform has been successfully initialized!
```

```bash
terraform apply
```
```
Terraform used the selected providers to generate the following execution plan.
Resource actions are indicated with the following symbols:
  + create

Terraform will perform the following actions:

  # aws_s3_bucket.state will be created
  + resource "aws_s3_bucket" "state" {
      + bucket = "tta-tfstate-123456789012"
      ...
    }

  # aws_s3_bucket_public_access_block.state will be created
  # aws_s3_bucket_server_side_encryption_configuration.state will be created
  # aws_s3_bucket_versioning.state will be created

Plan: 4 to add, 0 to change, 0 to destroy.

Changes to Outputs:
  + state_bucket = "tta-tfstate-123456789012"

Do you want to perform these actions?
  Terraform will perform the actions described above.
  Only 'yes' will be accepted to approve.

  Enter a value: yes

aws_s3_bucket.state: Creating...
aws_s3_bucket.state: Creation complete after 2s [id=tta-tfstate-123456789012]
aws_s3_bucket_versioning.state: Creating...
aws_s3_bucket_public_access_block.state: Creating...
aws_s3_bucket_server_side_encryption_configuration.state: Creating...
aws_s3_bucket_public_access_block.state: Creation complete after 1s
aws_s3_bucket_server_side_encryption_configuration.state: Creation complete after 1s
aws_s3_bucket_versioning.state: Creation complete after 2s

Apply complete! Resources: 4 added, 0 changed, 0 destroyed.

Outputs:

state_bucket = "tta-tfstate-123456789012"
```

**Analysis:** The bucket is versioned (so you can recover an old state), encrypted, blocks all public access, and has `prevent_destroy` so it can't be deleted by mistake. Copy the bucket name for the next step.

---

## Step 8: Initialise and validate the main Terraform stack

```bash
cd ..        # now in terraform/
cp backend.hcl.example backend.hcl
cp terraform.tfvars.example terraform.tfvars
```

Edit `backend.hcl` so `bucket` is your `state_bucket` value. Edit `terraform.tfvars` so `alarm_email` is your email address.

```bash
terraform init -backend-config=backend.hcl
```
```
Initializing the backend...

Successfully configured the backend "s3"! Terraform will automatically
use this backend unless the backend configuration changes.
Initializing modules...
- alb in modules/alb
- database in modules/database
- ecr in modules/ecr
- ecs in modules/ecs
- iam in modules/iam
- monitoring in modules/monitoring
- network in modules/network
- security in modules/security
Initializing provider plugins...
- Finding hashicorp/aws versions matching "~> 6.0"...
- Installing hashicorp/aws v6.21.0...
- Installed hashicorp/aws v6.21.0 (signed by HashiCorp)

Terraform has been successfully initialized!
```

```bash
terraform fmt -check -recursive && echo "formatting OK"
```
```
formatting OK
```

```bash
terraform validate
```
```
Success! The configuration is valid.
```

**Analysis:** `init` downloads the AWS provider, links the 8 local modules, and connects to the S3 backend. `fmt -check` and `validate` are the same checks the CI `terraform` job runs on every pull request.

---

## Step 9: Create the ECR repositories

ECS can't start tasks until the images exist, so create the registries on their own first:

```bash
terraform apply -target=module.ecr
```
```
Terraform will perform the following actions:

  # module.ecr.aws_ecr_lifecycle_policy.this["backend"] will be created
  # module.ecr.aws_ecr_lifecycle_policy.this["frontend"] will be created
  # module.ecr.aws_ecr_repository.this["backend"] will be created
  # module.ecr.aws_ecr_repository.this["frontend"] will be created

Plan: 4 to add, 0 to change, 0 to destroy.
╷
│ Warning: Resource targeting is in effect
│ ...
╵
  Enter a value: yes

module.ecr.aws_ecr_repository.this["frontend"]: Creating...
module.ecr.aws_ecr_repository.this["backend"]: Creating...
module.ecr.aws_ecr_repository.this["backend"]: Creation complete after 1s [id=tta-dev-backend]
module.ecr.aws_ecr_repository.this["frontend"]: Creation complete after 1s [id=tta-dev-frontend]
module.ecr.aws_ecr_lifecycle_policy.this["backend"]: Creation complete after 0s [id=tta-dev-backend]
module.ecr.aws_ecr_lifecycle_policy.this["frontend"]: Creation complete after 0s [id=tta-dev-frontend]

Apply complete! Resources: 4 added, 0 changed, 0 destroyed.
```

```bash
terraform output ecr_backend_url
```
```
"123456789012.dkr.ecr.us-east-1.amazonaws.com/tta-dev-backend"
```

**Analysis:** `-target` is meant for exactly this kind of one-off ordering problem. Don't use it for everyday changes. The repositories scan every pushed image for CVEs and keep only the last 10 images to limit storage cost.

---

## Step 10: Push the images to ECR

```bash
cd ..
./scripts/push-images.sh latest
```
```
>> Logging in to ECR registry 123456789012.dkr.ecr.us-east-1.amazonaws.com
Login Succeeded
>> Building backend
[+] Building 21.4s (12/12) FINISHED
 => => naming to 123456789012.dkr.ecr.us-east-1.amazonaws.com/tta-dev-backend:latest
>> Building frontend
[+] Building 4.2s (9/9) FINISHED
 => => naming to 123456789012.dkr.ecr.us-east-1.amazonaws.com/tta-dev-frontend:latest
>> Pushing images
The push refers to repository [123456789012.dkr.ecr.us-east-1.amazonaws.com/tta-dev-backend]
5f70bf18a086: Pushed
a3b1c4d2e5f6: Pushed
latest: digest: sha256:4c1f...e9a2 size: 1784
The push refers to repository [123456789012.dkr.ecr.us-east-1.amazonaws.com/tta-dev-frontend]
8d3ac3489996: Pushed
latest: digest: sha256:b77a...0c13 size: 1989
>> Done: ...tta-dev-backend:latest and ...tta-dev-frontend:latest
```

```bash
aws ecr describe-image-scan-findings --repository-name tta-dev-backend --image-id imageTag=latest \
  --query 'imageScanFindings.findingSeverityCounts'
```
```json
{
    "LOW": 2,
    "MEDIUM": 1
}
```

**Analysis:** `--platform linux/amd64` matters on Apple Silicon Macs. Without it the image is built for ARM and Fargate (X86_64) fails with `exec format error`. Review the scan findings. CRITICAL/HIGH findings usually go away when you rebuild on a newer base image.

---

## Step 11: Plan and apply the full infrastructure

```bash
cd terraform
terraform plan -out=tfplan
```
```
data.aws_caller_identity.current: Reading...
data.aws_availability_zones.available: Reading...
module.ecr.aws_ecr_repository.this["backend"]: Refreshing state... [id=tta-dev-backend]
...
Terraform will perform the following actions:

  # module.alb.aws_lb.this will be created
  # module.alb.aws_lb_listener.http will be created
  # module.alb.aws_lb_listener_rule.api will be created
  # module.alb.aws_lb_target_group.backend will be created
  # module.alb.aws_lb_target_group.frontend will be created
  # module.database.aws_db_instance.this will be created
  + resource "aws_db_instance" "this" {
      + engine                      = "mysql"
      + instance_class              = "db.t4g.micro"
      + manage_master_user_password = true
      + publicly_accessible         = false
      + storage_encrypted           = true
      ...
    }
  # module.ecs.aws_ecs_cluster.this will be created
  # module.ecs.aws_ecs_service.backend will be created
  # module.ecs.aws_ecs_service.frontend will be created
  # module.iam.aws_iam_role.ecs_execution will be created
  # module.iam.aws_iam_role.ecs_task will be created
  # module.monitoring.aws_cloudwatch_dashboard.this will be created
  # module.monitoring.aws_cloudwatch_metric_alarm.alb_5xx will be created
  # module.network.aws_nat_gateway.this[0] will be created
  # module.network.aws_vpc.this will be created
  ...

Plan: 75 to add, 0 to change, 0 to destroy.

Changes to Outputs:
  + app_url                  = (known after apply)
  + backend_log_group        = "/ecs/tta-dev/backend"
  + cloudwatch_dashboard_url = "https://us-east-1.console.aws.amazon.com/cloudwatch/home?region=us-east-1#dashboards/dashboard/tta-dev-overview"
  + db_secret_arn            = (known after apply)
  + ecs_cluster_name         = "tta-dev-cluster"
  + rds_endpoint             = (known after apply)
  ...

Saved the plan to: tfplan
```

**Read the plan before applying.** 75 new + 4 existing (ECR) = 79 resources:

| Module | Resources | Key items |
|---|---|---|
| network | 22 | VPC, 6 subnets (2 per tier), IGW, NAT + EIP, 4 route tables, flow logs |
| security | 12 | 4 security groups + 8 ingress/egress rules |
| iam | 7 | execution role (+managed policy +secret policy), task role, flow-logs role |
| database | 3 | subnet group, parameter group (TLS + slow log), RDS instance |
| alb | 5 | ALB, 2 target groups, listener, `/api/*` rule |
| ecs | 10 | cluster, capacity providers, 2 log groups, 2 task defs, 2 services, autoscaling |
| monitoring | 16 | SNS + email, 12 alarms, log metric filter, dashboard |

```bash
terraform apply tfplan
```
```
module.network.aws_vpc.this: Creating...
module.iam.aws_iam_role.flow_logs: Creating...
module.iam.aws_iam_role.ecs_task: Creating...
module.iam.aws_iam_role.ecs_execution: Creating...
module.network.aws_vpc.this: Creation complete after 2s [id=vpc-0a1b2c3d4e5f67890]
module.network.aws_subnet.db[0]: Creating...
module.network.aws_subnet.app[0]: Creating...
module.network.aws_internet_gateway.this: Creating...
...
module.network.aws_nat_gateway.this[0]: Still creating... [1m30s elapsed]
module.network.aws_nat_gateway.this[0]: Creation complete after 1m45s [id=nat-0123456789abcdef0]
module.database.aws_db_instance.this: Creating...
module.alb.aws_lb.this: Still creating... [2m0s elapsed]
module.alb.aws_lb.this: Creation complete after 2m42s [id=arn:aws:elasticloadbalancing:...]
module.database.aws_db_instance.this: Still creating... [5m0s elapsed]
module.database.aws_db_instance.this: Creation complete after 6m12s [id=db-ABCDEFGHIJKLMNOP]
module.iam.aws_iam_role_policy.ecs_execution_secrets: Creation complete after 1s
module.ecs.aws_ecs_service.backend: Creating...
module.ecs.aws_ecs_service.frontend: Creating...
module.ecs.aws_ecs_service.frontend: Creation complete after 1s
module.ecs.aws_ecs_service.backend: Creation complete after 1s
module.ecs.aws_appautoscaling_target.backend: Creation complete after 1s
module.monitoring.aws_cloudwatch_dashboard.this: Creation complete after 1s
...

Apply complete! Resources: 75 added, 0 changed, 0 destroyed.

Outputs:

app_url = "http://tta-dev-alb-1234567890.us-east-1.elb.amazonaws.com"
backend_log_group = "/ecs/tta-dev/backend"
backend_service_name = "tta-dev-backend"
cloudwatch_dashboard_url = "https://us-east-1.console.aws.amazon.com/cloudwatch/home?region=us-east-1#dashboards/dashboard/tta-dev-overview"
db_secret_arn = "arn:aws:secretsmanager:us-east-1:123456789012:secret:rds!db-1a2b3c4d-...-AbCdEf"
ecr_backend_url = "123456789012.dkr.ecr.us-east-1.amazonaws.com/tta-dev-backend"
ecr_frontend_url = "123456789012.dkr.ecr.us-east-1.amazonaws.com/tta-dev-frontend"
ecs_cluster_name = "tta-dev-cluster"
frontend_log_group = "/ecs/tta-dev/frontend"
frontend_service_name = "tta-dev-frontend"
github_deploy_role_arn = "not configured"
rds_endpoint = "tta-dev-mysql.abcdefghijkl.us-east-1.rds.amazonaws.com"
```

Expect **10–15 minutes** in total. RDS (~6 min) and the NAT gateway/ALB (~2–3 min) take the longest.

**Confirm the SNS subscription:** check your inbox for *"AWS Notification - Subscription Confirmation"* and click **Confirm subscription**. Until you do, no alarm emails are sent.

**Analysis:** Terraform builds a dependency graph from references (for example, the ECS task definition references `module.database.master_secret_arn`), so it creates resources in the right order and runs independent ones in parallel. The DB password exists only in Secrets Manager. ECS injects it into the container at start, so it never appears in your code or tfvars.

---

## Step 12: Verify every tier on AWS

```bash
aws ecs describe-services --cluster tta-dev-cluster \
  --services tta-dev-frontend tta-dev-backend \
  --query 'services[].{name:serviceName,desired:desiredCount,running:runningCount,status:status,rollout:deployments[0].rolloutState}' \
  --output table
```
```
-----------------------------------------------------------------------
|                          DescribeServices                           |
+---------+-------------------+-------------+----------+--------------+
| desired |       name        |   rollout   | running  |   status     |
+---------+-------------------+-------------+----------+--------------+
|  2      |  tta-dev-frontend |  COMPLETED  |  2       |  ACTIVE      |
|  2      |  tta-dev-backend  |  COMPLETED  |  2       |  ACTIVE      |
+---------+-------------------+-------------+----------+--------------+
```

```bash
TG=$(aws elbv2 describe-target-groups --names tta-dev-be-tg --query 'TargetGroups[0].TargetGroupArn' --output text)
aws elbv2 describe-target-health --target-group-arn "$TG" \
  --query 'TargetHealthDescriptions[].{ip:Target.Id,port:Target.Port,state:TargetHealth.State}' --output table
```
```
-----------------------------------------
|         DescribeTargetHealth          |
+--------------+--------+---------------+
|      ip      | port   |    state      |
+--------------+--------+---------------+
|  10.0.10.87  |  3000  |  healthy      |
|  10.0.11.142 |  3000  |  healthy      |
+--------------+--------+---------------+
```

The target IPs are in the **private app subnets** (10.0.10.x / 10.0.11.x), one per AZ.

```bash
aws rds describe-db-instances --db-instance-identifier tta-dev-mysql \
  --query 'DBInstances[0].{status:DBInstanceStatus,public:PubliclyAccessible,encrypted:StorageEncrypted,multiAZ:MultiAZ}'
```
```json
{
    "status": "available",
    "public": false,
    "encrypted": true,
    "multiAZ": false
}
```

```bash
APP_URL=$(terraform output -raw app_url)
curl -s "$APP_URL/api/health"
```
```json
{"status":"ok","db":"up"}
```

```bash
../scripts/smoke-test.sh "$APP_URL"
```
```
Smoke testing http://tta-dev-alb-1234567890.us-east-1.elb.amazonaws.com
  PASS  web tier serves index.html (200)
  PASS  app tier healthy and DB reachable: {"status":"ok","db":"up"}
  PASS  data tier write: created task id=1
  PASS  data tier read: task listed
  PASS  cleanup: task deleted (204)
All checks passed.
```

Open `$APP_URL` in a browser. The app is live.

**Analysis:** `"db":"up"` from `/api/health` shows the whole chain works: the ALB reached the backend, the backend got its credentials from Secrets Manager, and it opened a TLS connection to RDS through the security group chain.

---

## Step 13: CloudWatch: logs, Logs Insights, alarms, dashboard

### 13a. Tail container logs live

```bash
aws logs tail /ecs/tta-dev/backend --follow --since 10m
```
```
2026-11-28T22:41:03.511000+00:00 backend/backend/4f2c9e... {"timestamp":"2026-11-28T22:41:03.510Z","level":"info","service":"backend","message":"database ready","attempt":1}
2026-11-28T22:41:03.514000+00:00 backend/backend/4f2c9e... {"timestamp":"2026-11-28T22:41:03.514Z","level":"info","service":"backend","message":"backend listening","port":3000}
2026-11-28T22:41:20.008000+00:00 backend/backend/4f2c9e... {"timestamp":"2026-11-28T22:41:20.007Z","level":"info","service":"backend","message":"request","method":"GET","path":"/api/health","status":200,"duration_ms":2}
```
(Press `Ctrl+C` to stop.)

### 13b. Query structured logs with Logs Insights

```bash
QID=$(aws logs start-query --log-group-name /ecs/tta-dev/backend \
  --start-time $(date -d '-1 hour' +%s) --end-time $(date +%s) \
  --query-string 'fields path, status, duration_ms | filter message = "request" | stats count() as hits, avg(duration_ms) as avg_ms by path, status | sort hits desc' \
  --query queryId --output text)
sleep 5 && aws logs get-query-results --query-id "$QID" --query 'results' --output text
```
```
path    /api/health     status  200     hits    482     avg_ms  1.9
path    /api/tasks      status  200     hits    6       avg_ms  7.4
path    /api/tasks      status  201     hits    2       avg_ms  9.1
```
(On macOS use `date -v-1H +%s` instead of `date -d '-1 hour' +%s`.)

**Analysis:** The backend logs JSON, so CloudWatch finds the fields (`path`, `status`, `duration_ms`) automatically. You get per-endpoint latency without installing an APM agent.

### 13c. List the alarms

```bash
aws cloudwatch describe-alarms --alarm-name-prefix tta-dev \
  --query 'MetricAlarms[].{name:AlarmName,state:StateValue}' --output table
```
```
----------------------------------------------------
|                  DescribeAlarms                  |
+-------------------------------------+------------+
|                name                 |   state    |
+-------------------------------------+------------+
|  tta-dev-alb-5xx                    |  OK        |
|  tta-dev-api-latency-p95            |  OK        |
|  tta-dev-backend-cpu-high           |  OK        |
|  tta-dev-backend-error-logs         |  OK        |
|  tta-dev-backend-memory-high        |  OK        |
|  tta-dev-backend-unhealthy-targets  |  OK        |
|  tta-dev-frontend-cpu-high          |  OK        |
|  tta-dev-frontend-memory-high       |  OK        |
|  tta-dev-frontend-unhealthy-targets |  OK        |
|  tta-dev-rds-connections-high       |  OK        |
|  tta-dev-rds-cpu-high               |  OK        |
|  tta-dev-rds-free-storage-low       |  OK        |
+-------------------------------------+------------+
```
Some alarms show `INSUFFICIENT_DATA` for the first few minutes. That's normal.

### 13d. Test the alarm → email path

```bash
aws cloudwatch set-alarm-state --alarm-name tta-dev-alb-5xx \
  --state-value ALARM --state-reason "Manual test of SNS notification"
```
```
(no output — success)
```
Within about a minute you should get an email: *"ALARM: "tta-dev-alb-5xx" in US East (N. Virginia)"*. The alarm returns to `OK` at its next evaluation.

### 13e. Open the dashboard

```bash
terraform output -raw cloudwatch_dashboard_url
```
```
https://us-east-1.console.aws.amazon.com/cloudwatch/home?region=us-east-1#dashboards/dashboard/tta-dev-overview
```
The dashboard shows ALB requests/errors, API p50/p95 latency, healthy targets, ECS CPU and memory per service, backend error count, RDS CPU and connections, and a live table of recent backend errors.

### 13f. Container Insights and RDS logs

```bash
aws ecs describe-clusters --clusters tta-dev-cluster --query 'clusters[0].settings'
```
```json
[
    {
        "name": "containerInsights",
        "value": "enabled"
    }
]
```

```bash
aws logs describe-log-groups --log-group-name-prefix /aws/rds/instance/tta-dev-mysql \
  --query 'logGroups[].logGroupName'
```
```json
[
    "/aws/rds/instance/tta-dev-mysql/error",
    "/aws/rds/instance/tta-dev-mysql/slowquery"
]
```

---

## Step 14: Check the IAM roles

```bash
aws iam list-roles --query "Roles[?starts_with(RoleName,'tta-dev')].RoleName" --output table
```
```
------------------------------------
|            ListRoles             |
+----------------------------------+
|  tta-dev-ecs-execution-role      |
|  tta-dev-ecs-task-role           |
|  tta-dev-vpc-flow-logs-role      |
+----------------------------------+
```

**Prove least privilege with the policy simulator.** The execution role may read *only* the DB secret:

```bash
ROLE_ARN=$(aws iam get-role --role-name tta-dev-ecs-execution-role --query Role.Arn --output text)
SECRET_ARN=$(terraform output -raw db_secret_arn)

aws iam simulate-principal-policy --policy-source-arn "$ROLE_ARN" \
  --action-names secretsmanager:GetSecretValue \
  --resource-arns "$SECRET_ARN" "arn:aws:secretsmanager:us-east-1:123456789012:secret:some-other-secret" \
  --query 'EvaluationResults[].{resource:EvalResourceName,decision:EvalDecision}' --output table
```
```
-------------------------------------------------------------------------------------
|                              SimulatePrincipalPolicy                              |
+----------------+------------------------------------------------------------------+
|    decision    |                           resource                               |
+----------------+------------------------------------------------------------------+
|  allowed       |  arn:aws:secretsmanager:us-east-1:123456789012:secret:rds!db-... |
|  implicitDeny  |  arn:aws:secretsmanager:us-east-1:123456789012:secret:some-other-secret |
+----------------+------------------------------------------------------------------+
```

| Role | Assumed by | Can do | Cannot do |
|---|---|---|---|
| `ecs-execution-role` | ECS agent | Pull from ECR, write logs, read **one** secret | Anything else |
| `ecs-task-role` | Your app code | ECS Exec channels, PutMetricData in `tta-dev/app` namespace only | Read secrets, touch S3/EC2/etc. |
| `vpc-flow-logs-role` | VPC Flow Logs | Write to `/vpc/tta-dev/*` log groups | Other log groups |
| `github-deploy-role` | GitHub Actions (main branch of your repo only) | Push to 2 ECR repos, deploy the 2 services, pass the 2 task roles | Create/delete infrastructure |

**Analysis:** Execution role vs. task role is a common point of confusion. The **execution** role is used *before* your code starts (pulling the image, fetching secrets). The **task** role is what your code *runs as*. Keeping them separate means a compromised app can't read the DB secret through the AWS API.

---

## Step 15: Debug inside a running container (ECS Exec)

Install the [Session Manager plugin](https://docs.aws.amazon.com/systems-manager/latest/userguide/session-manager-working-with-install-plugin.html) first.

```bash
TASK=$(aws ecs list-tasks --cluster tta-dev-cluster --service-name tta-dev-backend --query 'taskArns[0]' --output text)
aws ecs execute-command --cluster tta-dev-cluster --task "$TASK" --container backend --interactive --command "/bin/sh"
```
```
The Session Manager plugin was installed successfully. Use the AWS CLI to start a session.

Starting session with SessionId: ecs-execute-command-0a1b2c3d4e5f
/app $ whoami
node
/app $ wget -qO- http://127.0.0.1:3000/api/health
{"status":"ok","db":"up"}
/app $ exit

Exiting session with sessionId: ecs-execute-command-0a1b2c3d4e5f.
```

**Analysis:** You get a shell with no SSH, no bastion host and no open ports. The session goes through SSM, using the `ssmmessages:*` permissions on the task role. `whoami` → `node` confirms the container is not running as root.

---

## Step 16: CI/CD with GitHub Actions (OIDC)

### 16a. Create the deploy role

Add to `terraform.tfvars`:
```hcl
github_repository           = "your-user/three-tier-app"
create_github_oidc_provider = true   # false if this AWS account already has the GitHub provider
```

```bash
terraform apply
```
```
  # module.iam.aws_iam_openid_connect_provider.github[0] will be created
  # module.iam.aws_iam_role.github_deploy[0] will be created
  # module.iam.aws_iam_role_policy.github_deploy[0] will be created

Plan: 3 to add, 0 to change, 0 to destroy.
...
Apply complete! Resources: 3 added, 0 changed, 0 destroyed.

Outputs:
github_deploy_role_arn = "arn:aws:iam::123456789012:role/tta-dev-github-deploy-role"
...
```

### 16b. Push the repository and add the secret

```bash
cd ..
git init -b main && git add . && git commit -m "Three-tier app: Docker, Terraform, ECS, CloudWatch"
```
```
[main (root-commit) 7c1e2f4] Three-tier app: Docker, Terraform, ECS, CloudWatch
 37 files changed, 1874 insertions(+)
 ...
```

```bash
gh repo create three-tier-app --private --source=. --push
```
```
✓ Created repository your-user/three-tier-app on GitHub
✓ Added remote https://github.com/your-user/three-tier-app.git
✓ Pushed commits to https://github.com/your-user/three-tier-app.git
```

```bash
gh secret set AWS_DEPLOY_ROLE_ARN --body "$(cd terraform && terraform output -raw github_deploy_role_arn)"
```
```
✓ Set Actions secret AWS_DEPLOY_ROLE_ARN for your-user/three-tier-app
```

### 16c. Trigger a deployment

Make a visible change, for example the `<h1>` in `frontend/src/index.html`, then:

```bash
git commit -am "Change page title" && git push
gh run watch
```
```
✓ main ci-cd · 12345678901
Triggered via push about 4 minutes ago

JOBS
✓ test in 18s (ID 3401)
✓ terraform in 22s (ID 3402)
✓ docker-build in 41s (ID 3403)
✓ deploy (backend) in 3m12s (ID 3404)
✓ deploy (frontend) in 2m48s (ID 3405)
```

**Analysis: pipeline stages**
1. `test`: unit tests (no DB needed).
2. `terraform`: `fmt -check` + `validate` (no AWS credentials needed).
3. `docker-build`: both Dockerfiles must build.
4. `deploy` (main only): get short-lived AWS credentials via **OIDC** → push `:<git-sha>` images → register a new task definition revision → rolling update → wait until the service is stable.

There are no AWS access keys stored in GitHub. The trust policy accepts tokens only from `repo:your-user/three-tier-app:ref:refs/heads/main`.

**Terraform and CI working together:** the ECS services have `lifecycle { ignore_changes = [task_definition, desired_count] }`. CI owns *which image is running*, auto scaling owns *how many tasks run*, and Terraform owns *everything else*. That way `terraform apply` never rolls back a CI deployment.

---

## Step 17: Auto scaling and rolling deployments

```bash
aws application-autoscaling describe-scaling-policies --service-namespace ecs \
  --query 'ScalingPolicies[].{name:PolicyName,target:TargetTrackingScalingPolicyConfiguration.TargetValue}' --output table
```
```
------------------------------------------------
|           DescribeScalingPolicies            |
+----------------------------------+-----------+
|               name               |  target   |
+----------------------------------+-----------+
|  tta-dev-backend-cpu-target      |  60.0     |
+----------------------------------+-----------+
```

Generate load (optional; install `hey` with `brew install hey` or `go install github.com/rakyll/hey@latest`):

```bash
hey -z 5m -c 50 "$(cd terraform && terraform output -raw app_url)/api/tasks"
```
```
Summary:
  Total:        300.0213 secs
  Slowest:      0.4120 secs
  Fastest:      0.0081 secs
  Average:      0.0233 secs
  Requests/sec: 2141.7
Status code distribution:
  [200] 642530 responses
```

While it runs, in another terminal:
```bash
watch -n 15 "aws ecs describe-services --cluster tta-dev-cluster --services tta-dev-backend --query 'services[0].[desiredCount,runningCount]' --output text"
```
```
2   2
3   2
4   4
```
The desired count rises when average CPU stays above 60%, and falls back to 2 a few minutes after the load stops.

**Manual rolling deploy** (without CI):
```bash
make deploy
```
```
...
>> Done: ...tta-dev-backend:latest and ...tta-dev-frontend:latest
tta-dev-backend
tta-dev-frontend
```

**Analysis:** ECS starts new tasks, waits until the ALB marks them healthy, then drains the old ones (15 s deregistration delay). The **deployment circuit breaker** rolls back automatically if the new tasks keep failing health checks.

---

## Step 18: Troubleshooting

| Symptom | Where to look | Likely cause / fix |
|---|---|---|
| `terraform init`: `S3 bucket does not exist` | `backend.hcl` | The bucket name doesn't match the bootstrap output |
| Tasks stop with `CannotPullContainerError` | `aws ecs describe-tasks ... --query 'tasks[0].stoppedReason'` | No image pushed yet (repeat Step 10), or the NAT gateway is missing |
| Tasks stop with `exec format error` | `aws logs tail /ecs/tta-dev/backend` | Image built on ARM. Rebuild with `--platform linux/amd64` |
| `ResourceInitializationError: unable to pull secrets` | Stopped reason | The execution role can't read the secret. Check Step 14 |
| Backend logs `database not ready, retrying` forever | Backend log group | DB SG doesn't allow the backend SG, or RDS isn't `available` yet |
| Backend: `Connections using insecure transport are prohibited` | Backend log group | `DB_SSL` isn't `true`. RDS enforces TLS via `require_secure_transport` |
| ALB returns **502** | Target health (Step 12) | Container not listening on the expected port, or health check failing |
| ALB returns **503** | Target health | No healthy targets registered. Check that the service is running |
| No alarm emails | SNS console | Subscription not confirmed (check spam) |
| `Error acquiring the state lock` | — | Another apply is running, or one crashed. If you're sure, `terraform force-unlock <ID>` |

Useful one-liner for why a task stopped:
```bash
aws ecs describe-tasks --cluster tta-dev-cluster \
  --tasks $(aws ecs list-tasks --cluster tta-dev-cluster --desired-status STOPPED --query 'taskArns[0]' --output text) \
  --query 'tasks[0].{reason:stoppedReason,container:containers[0].reason}'
```
```json
{
    "reason": "Essential container in task exited",
    "container": null
}
```

---

## Step 19: Cost and teardown

Rough monthly cost for the **dev** defaults in us-east-1, running 24/7 (check current AWS pricing):

| Item | Approx. / month |
|---|---|
| NAT gateway (1) + data | ~$33+ |
| ALB | ~$17+ |
| Fargate: 2× (0.25 vCPU/0.5 GB) + 2× (0.5 vCPU/1 GB) | ~$45 |
| RDS db.t4g.micro + 20 GB gp3 | ~$15 |
| CloudWatch logs, alarms, dashboard, Secrets Manager | ~$8 |
| **Total** | **~$120** |

To save money: destroy the stack when you're not using it, set the desired counts to 1, or use `FARGATE_SPOT`.
For **production**: `single_nat_gateway = false`, `db_multi_az = true`, `db_deletion_protection = true`, set `certificate_arn` for HTTPS, and add AWS WAF on the ALB.

### Tear everything down

```bash
cd terraform
terraform destroy
```
```
...
Plan: 0 to add, 0 to change, 82 to destroy.

Do you really want to destroy all resources?
  Terraform will destroy all your managed infrastructure, as shown above.
  There is no undo. Only 'yes' will be accepted to confirm.

  Enter a value: yes

module.monitoring.aws_cloudwatch_dashboard.this: Destroying... [id=tta-dev-overview]
module.ecs.aws_ecs_service.backend: Destroying...
...
module.database.aws_db_instance.this: Still destroying... [4m10s elapsed]
module.database.aws_db_instance.this: Destruction complete after 4m31s
module.network.aws_vpc.this: Destruction complete after 1s

Destroy complete! Resources: 82 destroyed.
```
(82 includes the 3 GitHub OIDC resources from Step 16. Without them it's 79.)

The state bucket from Step 7 is protected by `prevent_destroy`. To remove it too, delete that `lifecycle` block, empty the bucket (including all object versions) in the S3 console, then run `terraform destroy` in `terraform/bootstrap`.

> ⚠️ With the dev defaults (`db_deletion_protection = false`), `destroy` deletes the database **without a final snapshot**. In prod, set `db_deletion_protection = true`.
