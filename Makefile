.PHONY: help up down logs test smoke tf-init tf-plan tf-apply push deploy destroy

help:            ## Show this help
	@grep -E '^[a-zA-Z_-]+:.*?## ' $(MAKEFILE_LIST) | awk 'BEGIN{FS=":.*?## "}{printf "  %-10s %s\n",$$1,$$2}'

up:              ## Run all three tiers locally with Docker Compose
	docker compose up -d --build

down:            ## Stop the local stack (keeps the DB volume)
	docker compose down

logs:            ## Follow local container logs
	docker compose logs -f

test:            ## Run backend unit tests
	cd backend && npm install && npm test

smoke:           ## Smoke test the local stack
	./scripts/smoke-test.sh http://localhost:8080

tf-init:         ## terraform init with the S3 backend
	cd terraform && terraform init -backend-config=backend.hcl

tf-plan:         ## terraform plan
	cd terraform && terraform plan -out=tfplan

tf-apply:        ## terraform apply the saved plan
	cd terraform && terraform apply tfplan

push:            ## Build and push images to ECR (TAG=latest)
	./scripts/push-images.sh $(or $(TAG),latest)

deploy: push     ## Push images and force ECS to roll out new tasks
	cd terraform && \
	aws ecs update-service --cluster $$(terraform output -raw ecs_cluster_name) --service $$(terraform output -raw backend_service_name) --force-new-deployment --query 'service.serviceName' --output text && \
	aws ecs update-service --cluster $$(terraform output -raw ecs_cluster_name) --service $$(terraform output -raw frontend_service_name) --force-new-deployment --query 'service.serviceName' --output text

destroy:         ## Tear down all AWS resources
	cd terraform && terraform destroy
