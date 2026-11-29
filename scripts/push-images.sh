#!/usr/bin/env bash
# Build both images and push them to ECR.
# Usage: ./scripts/push-images.sh [tag]     (default tag: latest)
set -euo pipefail

TAG="${1:-latest}"
cd "$(dirname "$0")/../terraform"

REGION="$(terraform output -raw ecr_backend_url | cut -d. -f4)"
BACKEND_REPO="$(terraform output -raw ecr_backend_url)"
FRONTEND_REPO="$(terraform output -raw ecr_frontend_url)"
REGISTRY="${BACKEND_REPO%%/*}"

echo ">> Logging in to ECR registry ${REGISTRY}"
aws ecr get-login-password --region "$REGION" | docker login --username AWS --password-stdin "$REGISTRY"

cd ..
# --platform matches the X86_64 runtime in the ECS task definitions (needed on Apple Silicon)
echo ">> Building backend"
docker build --platform linux/amd64 --provenance=false -t "${BACKEND_REPO}:${TAG}" ./backend
echo ">> Building frontend"
docker build --platform linux/amd64 --provenance=false -t "${FRONTEND_REPO}:${TAG}" ./frontend

echo ">> Pushing images"
docker push "${BACKEND_REPO}:${TAG}"
docker push "${FRONTEND_REPO}:${TAG}"

echo ">> Done: ${BACKEND_REPO}:${TAG} and ${FRONTEND_REPO}:${TAG}"
