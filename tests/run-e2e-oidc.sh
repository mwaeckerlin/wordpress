#!/usr/bin/env bash
# Run the OpenID Connect e2e test suite: both images of this project with a MariaDB
# database and a real Authentik with its PostgreSQL database, on fresh volumes. Every
# secret is generated here and lives only in this run. The first phase runs Chromium
# against the correct client secret: login through Authentik, the user created with
# the default role, the second login, the normal login, the logout and the client
# secret that no page prints; the options table is then searched for the secret. Each
# further phase recreates PHP-FPM with the setting of its tests: a client secret that
# Authentik does not know, linking users by email, no creation of users, and no
# permission for a private identity provider, the login type auto, a fake identity
# provider whose ID tokens carry a wrong signature or a wrong issuer, and the wait after
# a failed refresh of the discovery document. The stack belongs to this checkout: its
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
SERVICES=(wordpress-db wp-access-fix wordpress-php-fpm wordpress-nginx authentik authentik-worker fake-idp)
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
"${COMPOSE[@]}" build --quiet wordpress-nginx wordpress-php-fpm authentik fake-idp browser || exit 1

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

# the marker of the failed refresh of the discovery document of the fake identity provider, which wp-config.php
# keeps in the temporary directory of PHP-FPM, gets the time of <seconds> ago; no marker, a failing touch or a
# time that did not change fails the run
age_failed_refresh() {
    local code='$marker = sys_get_temp_dir() . "/wp-oidc-discovery-" . md5("http://fake-idp:8000/") . ".failed"; if (!is_file($marker)) { fwrite(STDERR, "no failed refresh stands in " . $marker . "\n"); exit(1); } if (!touch($marker, time() - '"$1"')) { fwrite(STDERR, "the time of " . $marker . " could not be changed\n"); exit(1); } clearstatcache(); if (abs(time() - filemtime($marker) - '"$1"') > 2) { fwrite(STDERR, "the time of " . $marker . " is not " . '"$1"' . " seconds ago\n"); exit(1); }'
    "${COMPOSE[@]}" exec -T wordpress-php-fpm /usr/bin/php -r "${code}" || FAIL=1
}

echo "==> Phase 1: the client secret of Authentik..."
browser "not wrong_secret and not link_by_email and not no_create and not internal_idp_refused and not login_auto and not fake_idp and not discovery_wait and not discovery_hold and not discovery_after" correct-secret
secret_not_in_database

phase "Phase 2: PHP-FPM with a client secret that Authentik does not know" wrong_secret wrong-secret E2E_SECRET_NAME=oidc_client_secret_wrong
phase "Phase 3: linking users by their email address" link_by_email link-by-email E2E_LINK_BY_EMAIL=true
phase "Phase 4: no user is created" no_create no-create E2E_CREATE_USER=false
phase "Phase 5: Authentik at a private address without the permission" internal_idp_refused internal-idp-refused E2E_ALLOW_INTERNAL_IDP=false
phase "Phase 6: login type auto" login_auto login-auto E2E_LOGIN_TYPE=auto
phase "Phase 7: a fake identity provider that signs bad ID tokens" fake_idp fake-idp E2E_ISSUER=http://fake-idp:8000/

# The failed refresh of the discovery document is not tried again for 60 seconds: the first part of the tests
# makes the fake identity provider stop answering and shows that the wait holds, then the time of the failed
# refresh is moved 20 seconds into the past in PHP-FPM and the wait still holds (the browser run takes well under
# 40 more seconds), then it is moved 61 seconds into the past, never waited for, and the last part shows that the
# refresh is tried again
echo "==> Phase 8: the wait after a failed refresh of the discovery document..."
E2E_ISSUER=http://fake-idp:8000/ E2E_DISCOVERY_TTL=1 "${COMPOSE[@]}" up -d --no-deps --force-recreate wordpress-php-fpm || exit 1
browser discovery_wait discovery-wait
age_failed_refresh 20
browser discovery_hold discovery-hold
age_failed_refresh 61
browser discovery_after discovery-after

if [[ ${FAIL} -ne 0 ]]; then
    echo "==> Collecting logs on failure..."
    "${COMPOSE[@]}" logs --tail 80 wordpress-nginx wordpress-php-fpm authentik authentik-worker
fi

exit ${FAIL}
