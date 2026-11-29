#!/usr/bin/env bash
# End-to-end check through all three tiers.
# Usage: ./scripts/smoke-test.sh http://localhost:8080
#        ./scripts/smoke-test.sh "$(cd terraform && terraform output -raw app_url)"
set -euo pipefail

URL="${1:?usage: smoke-test.sh <base-url>}"
pass() { echo "  PASS  $1"; }
fail() { echo "  FAIL  $1"; exit 1; }

echo "Smoke testing ${URL}"

code=$(curl -s -o /dev/null -w '%{http_code}' "${URL}/")
[ "$code" = "200" ] && pass "web tier serves index.html (200)" || fail "web tier returned $code"

health=$(curl -s "${URL}/api/health")
echo "$health" | grep -q '"db":"up"' && pass "app tier healthy and DB reachable: $health" || fail "health: $health"

created=$(curl -s -X POST "${URL}/api/tasks" -H 'Content-Type: application/json' -d '{"title":"smoke test"}')
id=$(echo "$created" | sed -E 's/.*"id":([0-9]+).*/\1/')
[ -n "$id" ] && pass "data tier write: created task id=$id" || fail "create: $created"

curl -s "${URL}/api/tasks" | grep -q '"smoke test"' && pass "data tier read: task listed" || fail "task not listed"

code=$(curl -s -o /dev/null -w '%{http_code}' -X DELETE "${URL}/api/tasks/${id}")
[ "$code" = "204" ] && pass "cleanup: task deleted (204)" || fail "delete returned $code"

echo "All checks passed."
