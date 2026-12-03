#!/usr/bin/env bash
# Runs the image contract against the two images that this run builds for this
# checkout, under tags of its own, so another checkout that builds the product
# tags in between cannot change what is checked. The lock of the stack is held
# from the build to the removal of the tags, and the tags are shared with the e2e
# runner; the tags are removed on every way out, a signal included.
#
# Usage: tests/image-check.sh image

set -uo pipefail
cd "$(dirname "$0")/.."

case "${1:-}" in
    image) ;;
    *) echo "usage: tests/image-check.sh image" >&2; exit 2 ;;
esac

source tests/stack.sh
stack_use wordpress-e2e
export E2E_IMAGE_NGINX="wordpress-nginx-test:${E2E_OWNER}"
export E2E_IMAGE_PHP="wordpress-php-fpm-test:${E2E_OWNER}"
COMPOSE=(docker compose -f tests/e2e/docker-compose.yml)


# the private tags go away on every way out of this script, a signal included: bash runs
# the trap when the build or the contract in the foreground has ended, so nothing uses a
# tag any more when it goes; the status of the failure or of the signal stays, a lookup or
# a removal that fails turns a green run red, and a second INT or TERM must not end the
# cleanup that holds the lock, so both are ignored until it is done
IMAGES=("${E2E_IMAGE_NGINX}" "${E2E_IMAGE_PHP}")
finish() {
    local status=$?
    trap '' INT TERM
    trap - EXIT
    if ! stack_image_rm "${IMAGES[@]}"; then
        echo "the images of this check could not be removed" >&2
        [[ ${status} -eq 0 ]] && status=1
    fi
    exit "${status}"
}
trap finish EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

STATUS=0
"${COMPOSE[@]}" build --quiet wordpress-nginx wordpress-php-fpm || STATUS=1
if [[ ${STATUS} -eq 0 ]]; then
    bash tests/image-contract.sh "${E2E_IMAGE_NGINX}" "${E2E_IMAGE_PHP}"
    STATUS=$?
fi
exit "${STATUS}"
