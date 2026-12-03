#!/usr/bin/env bash
# Run the OpenID Connect e2e test suite: both images of this project with a MariaDB
# database and a real Authentik with its PostgreSQL database, on fresh volumes. Every
# secret is generated here and lives only in this run. The first phase runs Chromium
# against the correct client secret: login through Authentik, the user created with
# the default role, the second login, the normal login, the logout and the client
# secret that no page prints; the options table is then searched for the secret. Each
# further phase recreates PHP-FPM with the setting of its tests: a client secret that
# Authentik does not know, linking users by email, no creation of users, and no
# permission for a private identity provider. The stack belongs to this checkout: its
# project and the tags of its images carry the hash of the path of the checkout
# (tests/stack.sh), and only a stack whose containers, volumes and networks carry that
# owner is removed.
# Usage: bash tests/run-e2e-oidc.sh
# Writes the pictures of Chromium on a failure to build/screenshots-oidc/.
set -uo pipefail

cd "$(dirname "$0")/.."
source tests/stack.sh
stack_use wordpress-e2e-oidc
COMPOSE=(docker compose -f tests/e2e-oidc/docker-compose.yml)
# the images under test, built by this run from this checkout under its own tags
export E2E_IMAGE_NGINX="wordpress-nginx-test:oidc-${E2E_OWNER}"
export E2E_IMAGE_PHP="wordpress-php-fpm-test:oidc-${E2E_OWNER}"
export E2E_IMAGE_AUTHENTIK="wordpress-authentik-test:oidc-${E2E_OWNER}"
# the images the services of the stack were built as
STACK_DOWN_ARGS=(--rmi local)
ARTIFACTS=build
BROWSER="${COMPOSE_PROJECT_NAME}-browser"
SERVICES=(wordpress-db wp-access-fix wordpress-php-fpm wordpress-nginx authentik authentik-worker)
FAIL=0

generate() { python3 -c 'import secrets; print(secrets.token_hex(24))'; }
export E2E_AUTHENTIK_SECRET_KEY E2E_IDENTITY_DATABASE_PASSWORD E2E_BOOTSTRAP_PASSWORD E2E_CLIENT_SECRET E2E_WRONG_CLIENT_SECRET E2E_USER_PASSWORD
E2E_AUTHENTIK_SECRET_KEY=$(generate)
E2E_IDENTITY_DATABASE_PASSWORD=$(generate)
E2E_BOOTSTRAP_PASSWORD=$(generate)
# the client secret holds characters that an HTML attribute encodes
E2E_CLIENT_SECRET=$(python3 -c 'import secrets; print(secrets.token_hex(24) + "&b\"c<d>e")')
E2E_WRONG_CLIENT_SECRET=$(generate)
E2E_USER_PASSWORD=$(generate)

# the browser container of a phase, then the stack with its derived images, then the images
# under test of this checkout; a resource of another owner stays
cleanup() {
    local status=0
    stack_container_rm "${BROWSER}" || status=1
    stack_down || status=1
    stack_image_rm "${E2E_IMAGE_NGINX}" "${E2E_IMAGE_PHP}" "${E2E_IMAGE_AUTHENTIK}" || status=1
    return "${status}"
}
stack_container_rm "${BROWSER}" || exit 1
stack_down || exit 1
STACK_CLEANUP=cleanup
trap stack_finish EXIT
mkdir -p "${ARTIFACTS}"

# Chromium runs the tests of one phase; its pictures of a failure are kept
browser() {
    local markers="$1" pictures="$2"
    stack_container_rm "${BROWSER}" || { FAIL=1; return; }
    E2E_MARKERS="${markers}" "${COMPOSE[@]}" run --name "${BROWSER}" browser || FAIL=1
    rm -rf "${ARTIFACTS}/screenshots-oidc/${pictures}"
    mkdir -p "${ARTIFACTS}/screenshots-oidc"
    docker cp "${BROWSER}:/tmp/screenshots" "${ARTIFACTS}/screenshots-oidc/${pictures}" > /dev/null 2>&1
    stack_container_rm "${BROWSER}" || FAIL=1
}

echo "==> Building the OpenID Connect test stack, compose project ${COMPOSE_PROJECT_NAME}"
"${COMPOSE[@]}" build --quiet wordpress-nginx wordpress-php-fpm authentik browser || exit 1

echo "==> Starting WordPress and Authentik..."
"${COMPOSE[@]}" up -d "${SERVICES[@]}" || exit 1

# PHP-FPM is created again with the settings of a phase before Chromium runs its tests
phase() {
    local title="$1" markers="$2" pictures="$3"
    shift 3
    echo "==> ${title}..."
    env "$@" "${COMPOSE[@]}" up -d --no-deps --force-recreate wordpress-php-fpm || exit 1
    browser "${markers}" "${pictures}"
}

# the client secret is in no row of the options table, also after the settings page was saved
secret_not_in_database() {
    local rows
    rows=$("${COMPOSE[@]}" exec -T wordpress-db sh -c 'MYSQL_PWD="$MYSQL_PASSWORD" mariadb -uwordpress wordpress -N -e "SELECT option_name, option_value FROM wp_options"')
    if [[ -z "${rows}" ]]; then
        echo "  FAIL  client_secret_not_in_database: the options table gave no rows"
        FAIL=1
    elif grep -qF -- "${E2E_CLIENT_SECRET}" <<< "${rows}"; then
        echo "  FAIL  client_secret_not_in_database: the client secret stands in the options table"
        FAIL=1
    else
        echo "  PASS  client_secret_not_in_database"
    fi
}

echo "==> Phase 1: the client secret of Authentik..."
browser "not wrong_secret and not link_by_email and not no_create and not internal_idp_refused" correct-secret
secret_not_in_database

phase "Phase 2: PHP-FPM with a client secret that Authentik does not know" wrong_secret wrong-secret E2E_SECRET_NAME=oidc_client_secret_wrong
phase "Phase 3: linking users by their email address" link_by_email link-by-email E2E_LINK_BY_EMAIL=true
phase "Phase 4: no user is created" no_create no-create E2E_CREATE_USER=false
phase "Phase 5: Authentik at a private address without the permission" internal_idp_refused internal-idp-refused E2E_ALLOW_INTERNAL_IDP=false

if [[ ${FAIL} -ne 0 ]]; then
    echo "==> Collecting logs on failure..."
    "${COMPOSE[@]}" logs --tail 80 wordpress-nginx wordpress-php-fpm authentik authentik-worker
fi

exit ${FAIL}
