#!/usr/bin/env bash
# Run the WordPress e2e test suite: both images of this project with a MariaDB
# database on fresh volumes. The first round installs WordPress and logs in,
# then every container is recreated on the same volumes, and the second round
# finds the site and the login of before. The stack belongs to this checkout:
# its project and the tags of its images carry the hash of the path of the checkout
# (tests/stack.sh), and only a stack whose containers, volumes and networks carry
# that owner is removed.
# Usage: bash tests/run-e2e.sh
set -euo pipefail

COMPOSE_FILE="tests/e2e/docker-compose.yml"
cd "$(dirname "$0")/.."

source tests/stack.sh
stack_use wordpress-e2e
COMPOSE=(docker compose -f "${COMPOSE_FILE}")
# the images under test, built by this run from this checkout under its own tags
export E2E_IMAGE_NGINX="wordpress-nginx-test:${E2E_OWNER}"
export E2E_IMAGE_PHP="wordpress-php-fpm-test:${E2E_OWNER}"
# the images the services of the stack were built as
STACK_DOWN_ARGS=(--rmi local)
SERVICES=(wordpress-db wp-access-fix wordpress-php-fpm wordpress-nginx)

# the stack with its derived images, then the images under test of this
# checkout; a stack of another owner stays
cleanup() {
    stack_down && stack_image_rm "${E2E_IMAGE_NGINX}" "${E2E_IMAGE_PHP}"
}
stack_down || exit 1
STACK_CLEANUP=cleanup
trap stack_finish EXIT

echo "==> Building test stack..."
"${COMPOSE[@]}" build --quiet

echo "==> Starting services..."
"${COMPOSE[@]}" up -d --remove-orphans "${SERVICES[@]}"

EXIT=0
echo "==> Running tests on fresh volumes..."
"${COMPOSE[@]}" run --rm test-runner pytest -v --tb=short test_wordpress.py || EXIT=$?

if [[ $EXIT -eq 0 ]]; then
    echo "==> Recreating every container on the same volumes..."
    "${COMPOSE[@]}" up -d --force-recreate --remove-orphans "${SERVICES[@]}"
    echo "==> Running tests after the recreate..."
    "${COMPOSE[@]}" run --rm test-runner pytest -v --tb=short test_after_recreate.py || EXIT=$?
fi

if [[ $EXIT -ne 0 ]]; then
    echo "==> Collecting logs on failure..."
    "${COMPOSE[@]}" logs --tail 120
fi

exit $EXIT
