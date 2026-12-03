#!/usr/bin/env bash
# Ownership contract of tests/stack.sh and of the runners tests/run-e2e.sh,
# tests/run-e2e-oidc.sh and tests/image-check.sh, with a fake `docker` first in
# PATH: a stack is changed only when its containers, volumes and networks were
# listed and every one of them carries this checkout's owner label, only while
# the lock of the stack is free, and a failed removal stops the runner before
# it starts anything. The fake docker records its calls; no stack is started.
#
# Usage: tests/stack-ownership.sh

set -uo pipefail
# the probes of the image contract carry the label of the run of the machine queue, which the cases below read as empty
unset PACTA_LOCK_HOLDER_MACHINE
ROOT="$(dirname "$(dirname "$(realpath "$0")")")"
OWNER="$(printf '%s' "${ROOT}" | sha256sum | cut -c1-8)"

PASS=0
FAIL=0
declare -a FAILED_NAMES

_pass() { PASS=$((PASS + 1)); echo "  PASS  $1"; }
_fail() { FAIL=$((FAIL + 1)); FAILED_NAMES+=("$1"); echo "  FAIL  $1: $2"; }

WORK=$(mktemp -d)
trap 'rm -rf "${WORK}"' EXIT
mkdir "${WORK}/bin"
cat > "${WORK}/bin/docker" << 'FAKE'
#!/usr/bin/env bash
echo "$* [project=${COMPOSE_PROJECT_NAME:-}]" >> "${FAKE_DOCKER_LOG}"
# compose refuses a file whose ${VAR:?message} variable is unset or empty
if [[ "$1" == compose ]]; then
    args=("$@")
    for ((i = 0; i < ${#args[@]}; i++)); do
        [[ "${args[i]}" == -f ]] || continue
        for var in $(grep -o -E '\$\{[A-Za-z_][A-Za-z0-9_]*:\?' "${args[i+1]}" 2> /dev/null | tr -d '${:?'); do
            if [[ -z "${!var:-}" ]]; then
                echo "required variable ${var} is missing a value" >&2
                exit 1
            fi
        done
    done
fi
if [[ "$1" == ps ]]; then
    if [[ " $* " == *" --filter name=^"* ]]; then
        # the lookup of a container a runner named itself
        [[ "${FAKE_CONTAINER:-absent}" == absent ]] || echo "abc"
    else
        case "${FAKE_PS}" in
            fail) exit 1 ;;
            empty) ;;
            own) echo "c1 ${FAKE_OWNER}" ;;
            foreign) echo "c1 ffffffff" ;;
            unlabelled) echo "c1 " ;;
            mixed) echo "c1 ${FAKE_OWNER}"; echo "c2 ${FAKE_OWNER}"; echo "c3 " ;;
        esac
    fi
fi
if [[ "$1" == compose && " $* " == *" down "* && "${FAKE_DOWN:-ok}" == fail ]]; then
    exit 1
fi
[[ "$1 $2" == "image rm" && -n "${FAKE_RM_SLEEP:-}" ]] && { sleep "${FAKE_RM_SLEEP}"; echo "removal finished" >> "${FAKE_DOCKER_LOG}"; }
if [[ "$1 $2" == "image rm" && "${FAKE_RM:-ok}" == fail ]]; then
    exit 1
fi
# a build that takes its time, for the signal that arrives while it runs
if [[ "$1" == compose && " $* " == *" build "* && -n "${FAKE_BUILD_SLEEP:-}" ]]; then
    sleep "${FAKE_BUILD_SLEEP}"
fi
# a compose command that fails: the build or the start of the services
if [[ "$1" == compose && " $* " == *" ${FAKE_COMPOSE:-none} "* ]]; then
    exit 1
fi
case "$1" in
    rm) [[ "${FAKE_CONTAINER_RM:-ok}" == fail ]] && { echo "Error: cannot remove" >&2; exit 1; } ;;
    run)
        [[ -n "${FAKE_RUN_SLEEP:-}" ]] && sleep "${FAKE_RUN_SLEEP}"
        [[ -n "${FAKE_RUN_STATUS:-}" ]] && exit "${FAKE_RUN_STATUS}" ;;
    container)
        if [[ "$2" == inspect ]]; then
            case "${FAKE_CONTAINER:-absent}" in
                own) echo "${FAKE_OWNER}" ;;
                foreign) echo "ffffffff" ;;
                unlabelled) echo "" ;;
                inspectfail) exit 1 ;;
            esac
        fi ;;
    volume | network)
        if [[ "$2" == ls ]]; then
            mode="${FAKE_VOLUMES:-absent}"
            [[ "$1" == network ]] && mode="${FAKE_NETWORKS:-absent}"
            case "${mode}" in
                fail) exit 1 ;;
                own) echo "${COMPOSE_PROJECT_NAME}_x ${FAKE_OWNER}" ;;
                foreign) echo "${COMPOSE_PROJECT_NAME}_x ffffffff" ;;
                unlabelled) echo "${COMPOSE_PROJECT_NAME}_x " ;;
                mixed) echo "${COMPOSE_PROJECT_NAME}_x ${FAKE_OWNER}"; echo "${COMPOSE_PROJECT_NAME}_y " ;;
            esac
        fi ;;
    image)
        if [[ "$2" == ls ]]; then
            case "${FAKE_IMAGE_LS:-present}" in
                fail) exit 1 ;;
                absent) ;;
                *) echo "0123456789ab" ;;
            esac
        fi ;;
esac
exit 0
FAKE
chmod +x "${WORK}/bin/docker"
export PATH="${WORK}/bin:${PATH}"
export FAKE_DOCKER_LOG="${WORK}/docker.log"
export FAKE_OWNER="${OWNER}"
export E2E_LOCK_DIR="${WORK}/locks"

# a command of the fake log that changes a stack
_changed() { grep -q -E '^(compose .* )?(down|up|run|build|rm|kill|start|restart|exec|tag|save|image)( |$)' "${FAKE_DOCKER_LOG}"; }

# the runners of the checkout and the stack each of them uses
RUNNERS=(run-e2e.sh run-e2e-oidc.sh)
STACKS=(wordpress-e2e wordpress-e2e-oidc)

# _helper <listing> <down> <stack>: stack_down of the helper under the fake listing
_helper() {
    : > "${FAKE_DOCKER_LOG}"
    OUTPUT=$(FAKE_PS="$1" FAKE_DOWN="$2" bash -c 'source "$1/tests/stack.sh"; stack_use "$2"; COMPOSE=(docker compose -f x.yml); stack_down' _ "${ROOT}" "$3" 2>&1)
    STATUS=$?
}

echo "==> Ownership contract: tests/stack.sh and the runners of tests/"

# the own stack, and a successfully listed empty one, are removed under the project of the checkout
for listing in own empty; do
    _helper "${listing}" ok wordpress-e2e
    if [[ ${STATUS} -eq 0 ]] && grep -q "^compose -f x.yml down --volumes --remove-orphans \[project=wordpress-e2e-${OWNER}\]" "${FAKE_DOCKER_LOG}"; then
        _pass "${listing}_stack_is_removed_under_the_project_of_the_checkout"
    else
        _fail "${listing}_stack_is_removed_under_the_project_of_the_checkout" "exit ${STATUS}: ${OUTPUT}; $(cat "${FAKE_DOCKER_LOG}")"
    fi
done

# a failing removal fails the helper
_helper own fail wordpress-e2e
if [[ ${STATUS} -ne 0 && "${OUTPUT}" == *"failed"* ]]; then
    _pass "failed_removal_fails_the_helper"
else
    _fail "failed_removal_fails_the_helper" "exit ${STATUS}: ${OUTPUT}"
fi

# the final cleanup of a runner: it keeps the status of the work, and a green
# run turns red when the removal of the stack or of an image fails
# _finish <work-status> <down> <image-rm>: a runner trap around work that exits with <work-status>
_finish() {
    : > "${FAKE_DOCKER_LOG}"
    OUTPUT=$(FAKE_PS=own FAKE_DOWN="$2" FAKE_RM="$3" bash -c 'source "$1/tests/stack.sh"; stack_use "$2"; COMPOSE=(docker compose -f x.yml); cleanup() { stack_down && stack_image_rm img:1; }; STACK_CLEANUP=cleanup; trap stack_finish EXIT; exit "$3"' _ "${ROOT}" wordpress-e2e "$1" 2>&1)
    STATUS=$?
}
_finish 0 ok ok
if [[ ${STATUS} -eq 0 ]]; then _pass "green_run_stays_green_after_a_clean_cleanup"; else _fail "green_run_stays_green_after_a_clean_cleanup" "exit ${STATUS}: ${OUTPUT}"; fi
_finish 0 fail ok
if [[ ${STATUS} -ne 0 ]]; then _pass "green_run_turns_red_when_the_stack_removal_fails"; else _fail "green_run_turns_red_when_the_stack_removal_fails" "exit ${STATUS}: ${OUTPUT}"; fi
_finish 0 ok fail
if [[ ${STATUS} -ne 0 ]]; then _pass "green_run_turns_red_when_the_image_removal_fails"; else _fail "green_run_turns_red_when_the_image_removal_fails" "exit ${STATUS}: ${OUTPUT}"; fi
_finish 3 fail fail
if [[ ${STATUS} -eq 3 ]]; then _pass "red_run_keeps_its_status_when_the_cleanup_fails"; else _fail "red_run_keeps_its_status_when_the_cleanup_fails" "exit ${STATUS}: ${OUTPUT}"; fi

# negative in a copy: when a failed final cleanup no longer turns a green run red, the same case stays green
mkdir -p "${WORK}/lenient/tests"
LENIENT=$(<"${ROOT}/tests/stack.sh")
RED='[[ ${status} -eq 0 ]] && status=1'
GREEN=':'
LENIENT="${LENIENT/"${RED}"/"${GREEN}"}"
if [[ "${LENIENT}" != *"${RED}"* ]]; then
    printf '%s\n' "${LENIENT}" > "${WORK}/lenient/tests/stack.sh"
    : > "${FAKE_DOCKER_LOG}"
    OUTPUT=$(FAKE_PS=own FAKE_DOWN=fail bash -c 'source "$1/tests/stack.sh"; stack_use "$2"; COMPOSE=(docker compose -f x.yml); cleanup() { stack_down; }; STACK_CLEANUP=cleanup; trap stack_finish EXIT; exit 0' _ "${WORK}/lenient" wordpress-e2e 2>&1)
    STATUS=$?
    if [[ ${STATUS} -eq 0 ]]; then _pass "mutant_that_keeps_a_green_run_green_after_a_failed_cleanup_is_detected"; else _fail "mutant_that_keeps_a_green_run_green_after_a_failed_cleanup_is_detected" "exit ${STATUS}: ${OUTPUT}"; fi
else
    _fail "mutant_of_the_final_cleanup_was_built" "the line of stack_finish has another form"
fi

for index in 0 1; do
    RUNNER="${RUNNERS[index]}"
    STACK="${STACKS[index]}"

    # the runner keeps a stack it cannot list, one with a container of another
    # owner, and one with a container without an owner label, also at the end of a list
    for listing in fail foreign unlabelled mixed; do
        : > "${FAKE_DOCKER_LOG}"
        OUTPUT=$(FAKE_PS="${listing}" bash "${ROOT}/tests/${RUNNER}" 2>&1)
        STATUS=$?
        if [[ ${STATUS} -ne 0 ]] && ! _changed && [[ "${OUTPUT}" == *"could not be listed"* || "${OUTPUT}" == *"another owner or without an owner label"* ]]; then
            _pass "${RUNNER}_keeps_the_stack_on_a_${listing}_listing"
        else
            _fail "${RUNNER}_keeps_the_stack_on_a_${listing}_listing" "exit ${STATUS}: ${OUTPUT: -300}; $(cat "${FAKE_DOCKER_LOG}")"
        fi
    done

    # a removal that fails at the start stops the runner before it builds or starts anything
    : > "${FAKE_DOCKER_LOG}"
    OUTPUT=$(FAKE_PS=own FAKE_DOWN=fail bash "${ROOT}/tests/${RUNNER}" 2>&1)
    STATUS=$?
    if [[ ${STATUS} -ne 0 ]] && ! grep -q -E '^(compose .* )?(up|run|build|exec|tag|save|image)( |$)' "${FAKE_DOCKER_LOG}" && [[ "${OUTPUT}" == *"failed, so it may still stand"* ]]; then
        _pass "${RUNNER}_does_not_start_after_a_failed_removal"
    else
        _fail "${RUNNER}_does_not_start_after_a_failed_removal" "exit ${STATUS}: ${OUTPUT: -300}; $(cat "${FAKE_DOCKER_LOG}")"
    fi

    # the variables the compose files require are defined before the first compose
    # call, with none of them in the environment of the runner
    for variable in E2E_OWNER E2E_IMAGE_NGINX E2E_IMAGE_PHP E2E_IMAGE_AUTHENTIK; do unset "${variable}"; done
    : > "${FAKE_DOCKER_LOG}"
    OUTPUT=$(FAKE_PS=own FAKE_DOWN=fail bash "${ROOT}/tests/${RUNNER}" 2>&1)
    if [[ "${OUTPUT}" != *"required variable"* ]] && grep -q -E '^compose .* down ' "${FAKE_DOCKER_LOG}"; then
        _pass "${RUNNER}_defines_the_required_variables_before_the_first_compose_call"
    else
        _fail "${RUNNER}_defines_the_required_variables_before_the_first_compose_call" "${OUTPUT: -300}; $(cat "${FAKE_DOCKER_LOG}")"
    fi

    # a build that fails stops the runner before it starts anything, and a start that fails stops it before it runs a test
    : > "${FAKE_DOCKER_LOG}"
    OUTPUT=$(FAKE_PS=own FAKE_COMPOSE=build bash "${ROOT}/tests/${RUNNER}" 2>&1)
    STATUS=$?
    if [[ ${STATUS} -ne 0 ]] && ! grep -q -E '^compose .* (up|run|exec) ' "${FAKE_DOCKER_LOG}"; then
        _pass "${RUNNER}_stops_when_the_build_fails"
    else
        _fail "${RUNNER}_stops_when_the_build_fails" "exit ${STATUS}: ${OUTPUT: -300}; $(cat "${FAKE_DOCKER_LOG}")"
    fi
    : > "${FAKE_DOCKER_LOG}"
    OUTPUT=$(FAKE_PS=own FAKE_COMPOSE=up bash "${ROOT}/tests/${RUNNER}" 2>&1)
    STATUS=$?
    if [[ ${STATUS} -ne 0 ]] && ! grep -q -E '^compose .* (run|exec) ' "${FAKE_DOCKER_LOG}"; then
        _pass "${RUNNER}_stops_when_a_service_does_not_start"
    else
        _fail "${RUNNER}_stops_when_a_service_does_not_start" "exit ${STATUS}: ${OUTPUT: -300}; $(cat "${FAKE_DOCKER_LOG}")"
    fi

    # the lock of the stack is held: the runner touches nothing
    mkdir -p "${E2E_LOCK_DIR}"
    exec 8> "${E2E_LOCK_DIR}/e2e-${STACK}.lock"
    flock -n 8
    : > "${FAKE_DOCKER_LOG}"
    OUTPUT=$(FAKE_PS=own bash "${ROOT}/tests/${RUNNER}" 2>&1)
    STATUS=$?
    if [[ ${STATUS} -ne 0 ]] && [[ ! -s "${FAKE_DOCKER_LOG}" ]] && [[ "${OUTPUT}" == *"another command of the stack ${STACK}"* ]]; then
        _pass "${RUNNER}_changes_nothing_while_the_lock_is_held"
    else
        _fail "${RUNNER}_changes_nothing_while_the_lock_is_held" "exit ${STATUS}: ${OUTPUT: -300}; $(cat "${FAKE_DOCKER_LOG}")"
    fi
    exec 8>&-
done

# the image check defines the required variables before the build and takes the lock of the e2e stack
: > "${FAKE_DOCKER_LOG}"
OUTPUT=$(FAKE_PS=own bash "${ROOT}/tests/image-check.sh" image 2>&1)
if [[ "${OUTPUT}" != *"required variable"* ]] && grep -q -E '^compose .* build ' "${FAKE_DOCKER_LOG}"; then
    _pass "image_check_defines_the_required_variables_before_the_build"
else
    _fail "image_check_defines_the_required_variables_before_the_build" "${OUTPUT: -300}; $(cat "${FAKE_DOCKER_LOG}")"
fi
mkdir -p "${E2E_LOCK_DIR}"
exec 8> "${E2E_LOCK_DIR}/e2e-wordpress-e2e.lock"
flock -n 8
: > "${FAKE_DOCKER_LOG}"
OUTPUT=$(FAKE_PS=own bash "${ROOT}/tests/image-check.sh" image 2>&1)
STATUS=$?
if [[ ${STATUS} -ne 0 ]] && [[ ! -s "${FAKE_DOCKER_LOG}" ]] && [[ "${OUTPUT}" == *"another command of the stack wordpress-e2e"* ]]; then
    _pass "image_check_builds_nothing_while_the_lock_is_held"
else
    _fail "image_check_builds_nothing_while_the_lock_is_held" "exit ${STATUS}: ${OUTPUT: -300}; $(cat "${FAKE_DOCKER_LOG}")"
fi
exec 8>&-

# a failed removal of the images of the check turns a green check red
: > "${FAKE_DOCKER_LOG}"
OUTPUT=$(FAKE_PS=own FAKE_RM=fail bash "${ROOT}/tests/image-check.sh" image 2>&1)
STATUS=$?
if [[ ${STATUS} -ne 0 && "${OUTPUT}" == *"could not be removed"* ]]; then _pass "failed_image_removal_turns_the_image_check_red"; else _fail "failed_image_removal_turns_the_image_check_red" "exit ${STATUS}: ${OUTPUT: -300}"; fi

# the check of unprivileged helpers, on fixtures of its own
_fixture() {
    rm -rf "${WORK}/fx" && mkdir -p "${WORK}/fx/$1"
    printf '%b' "$2" > "${WORK}/fx/$1/$3"
}
_unprivileged() {
    OUTPUT=$(bash "${ROOT}/tests/unprivileged-contract.sh" "${WORK}/fx" 2>&1)
    STATUS=$?
}
_fixture a 'FROM python:3.12-slim\nRUN true\n' Dockerfile
_unprivileged
if [[ ${STATUS} -ne 0 && "${OUTPUT}" == *"FAIL  dockerfile_a_Dockerfile_ends_with_a_non_root_user"* ]]; then _pass "dockerfile_without_user_fails"; else _fail "dockerfile_without_user_fails" "exit ${STATUS}: ${OUTPUT}"; fi
_fixture a 'FROM python:3.12-slim\nUSER root\n' Dockerfile
_unprivileged
if [[ ${STATUS} -ne 0 ]]; then _pass "dockerfile_with_root_user_fails"; else _fail "dockerfile_with_root_user_fails" "exit ${STATUS}: ${OUTPUT}"; fi
_fixture a 'FROM python:3.12-slim\nUSER app:app\n' Dockerfile
_unprivileged
if [[ ${STATUS} -eq 0 ]]; then _pass "dockerfile_with_non_root_user_passes"; else _fail "dockerfile_with_non_root_user_passes" "exit ${STATUS}: ${OUTPUT}"; fi
_fixture a 'services:\n  helper:\n    image: alpine\n' docker-compose.yml
_unprivileged
if [[ ${STATUS} -ne 0 && "${OUTPUT}" == *"FAIL  compose_a_docker-compose.yml_helper_sets_user"* ]]; then _pass "compose_foreign_image_without_user_fails"; else _fail "compose_foreign_image_without_user_fails" "exit ${STATUS}: ${OUTPUT}"; fi
_fixture a 'services:\n  helper:\n    image: alpine\n    user: "10001:10001"\n' docker-compose.yml
_unprivileged
if [[ ${STATUS} -eq 0 ]]; then _pass "compose_foreign_image_with_user_passes"; else _fail "compose_foreign_image_with_user_passes" "exit ${STATUS}: ${OUTPUT}"; fi
_fixture a 'FROM python:3.12-slim\nUSER app\nUSER root\n' Dockerfile
_unprivileged
if [[ ${STATUS} -ne 0 ]]; then _pass "dockerfile_with_a_later_root_user_fails"; else _fail "dockerfile_with_a_later_root_user_fails" "exit ${STATUS}: ${OUTPUT}"; fi
_fixture a 'services:\n  helper:\n    image: alpine\n    user: "0:0"\n' docker-compose.yml
_unprivileged
if [[ ${STATUS} -ne 0 && "${OUTPUT}" == *"FAIL  compose_a_docker-compose.yml_helper_sets_user"* ]]; then _pass "foreign_image_with_user_0_0_fails"; else _fail "foreign_image_with_user_0_0_fails" "exit ${STATUS}: ${OUTPUT}"; fi
# the helpers of this checkout themselves run unprivileged
OUTPUT=$(bash "${ROOT}/tests/unprivileged-contract.sh" 2>&1)
STATUS=$?
if [[ ${STATUS} -eq 0 ]]; then _pass "the_helpers_of_the_checkout_run_unprivileged"; else _fail "the_helpers_of_the_checkout_run_unprivileged" "exit ${STATUS}: ${OUTPUT: -400}"; fi

# the images of this checkout are found by reference first; an absent one is left alone,
# a listing or a removal that fails fails, and nothing is pruned
_image_rm() {
    : > "${FAKE_DOCKER_LOG}"
    OUTPUT=$(FAKE_IMAGE_LS="$1" FAKE_RM="$2" bash -c 'source "$1/tests/stack.sh"; stack_image_rm img:1' _ "${ROOT}" 2>&1)
    STATUS=$?
}
_image_rm present ok
if [[ ${STATUS} -eq 0 ]] && grep -q "^image ls --quiet --filter reference=img:1" "${FAKE_DOCKER_LOG}" && grep -q "^image rm img:1" "${FAKE_DOCKER_LOG}" && ! grep -q "prune" "${FAKE_DOCKER_LOG}"; then _pass "image_is_listed_by_reference_then_removed"; else _fail "image_is_listed_by_reference_then_removed" "exit ${STATUS}: ${OUTPUT}; $(cat "${FAKE_DOCKER_LOG}")"; fi
_image_rm absent ok
if [[ ${STATUS} -eq 0 ]] && ! grep -q "^image rm" "${FAKE_DOCKER_LOG}"; then _pass "absent_image_is_not_removed"; else _fail "absent_image_is_not_removed" "exit ${STATUS}: ${OUTPUT}; $(cat "${FAKE_DOCKER_LOG}")"; fi
_image_rm fail ok
if [[ ${STATUS} -ne 0 ]] && ! grep -q "^image rm" "${FAKE_DOCKER_LOG}"; then _pass "failed_image_listing_fails_and_removes_nothing"; else _fail "failed_image_listing_fails_and_removes_nothing" "exit ${STATUS}: ${OUTPUT}; $(cat "${FAKE_DOCKER_LOG}")"; fi
_image_rm present fail
if [[ ${STATUS} -ne 0 ]]; then _pass "failed_image_removal_fails"; else _fail "failed_image_removal_fails" "exit ${STATUS}: ${OUTPUT}"; fi

# a container that a runner named itself is removed only when it carries this checkout's owner
_container_rm() {
    : > "${FAKE_DOCKER_LOG}"
    OUTPUT=$(FAKE_CONTAINER="$1" FAKE_CONTAINER_RM="$2" bash -c 'source "$1/tests/stack.sh"; stack_container_rm named' _ "${ROOT}" 2>&1)
    STATUS=$?
}
_container_rm absent ok
if [[ ${STATUS} -eq 0 ]] && ! grep -q "^rm " "${FAKE_DOCKER_LOG}"; then _pass "absent_container_is_left_alone"; else _fail "absent_container_is_left_alone" "exit ${STATUS}: ${OUTPUT}; $(cat "${FAKE_DOCKER_LOG}")"; fi
_container_rm own ok
if [[ ${STATUS} -eq 0 ]] && grep -q "^rm -f named" "${FAKE_DOCKER_LOG}"; then _pass "own_container_is_removed"; else _fail "own_container_is_removed" "exit ${STATUS}: ${OUTPUT}; $(cat "${FAKE_DOCKER_LOG}")"; fi
for state in foreign unlabelled inspectfail; do
    _container_rm "${state}" ok
    if [[ ${STATUS} -ne 0 ]] && ! grep -q "^rm " "${FAKE_DOCKER_LOG}"; then _pass "${state}_container_stays"; else _fail "${state}_container_stays" "exit ${STATUS}: ${OUTPUT}; $(cat "${FAKE_DOCKER_LOG}")"; fi
done
_container_rm own fail
if [[ ${STATUS} -ne 0 && "${OUTPUT}" == *"could not be removed"* ]]; then _pass "failed_container_removal_fails"; else _fail "failed_container_removal_fails" "exit ${STATUS}: ${OUTPUT}"; fi

# the probe of an interpreter shows its absence only with status 127
_contract() {
    : > "${FAKE_DOCKER_LOG}"
    OUTPUT=$(bash "${ROOT}/tests/$1" "${@:2}" 2>&1)
    STATUS=$?
}
for pair in "127:pass" "126:fail" "125:fail" "0:fail"; do
    status="${pair%%:*}"
    FAKE_RUN_STATUS="${status}" _contract image-contract.sh img:1
    if [[ "${pair##*:}" == pass ]]; then
        if [[ "${OUTPUT}" == *"PASS  img:1_no_sh"* && "${OUTPUT}" == *"PASS  img:1_no_perl"* ]]; then _pass "probe_status_${status}_shows_absence"; else _fail "probe_status_${status}_shows_absence" "${OUTPUT: -300}"; fi
    elif [[ "${status}" == 0 ]]; then
        if [[ "${OUTPUT}" == *"FAIL  img:1_no_sh: /bin/sh exists — image is not headless"* ]]; then _pass "probe_status_0_fails_as_not_headless"; else _fail "probe_status_0_fails_as_not_headless" "${OUTPUT: -300}"; fi
    else
        if [[ "${OUTPUT}" == *"FAIL  img:1_no_sh: docker run of /bin/sh ended with status ${status}"* && "${OUTPUT}" == *"FAIL  img:1_no_perl: docker run of /usr/bin/perl ended with status ${status}"* ]]; then _pass "probe_status_${status}_fails_naming_the_status"; else _fail "probe_status_${status}_fails_naming_the_status" "${OUTPUT: -300}"; fi
    fi
done
# the probe carries both labels, and the contract checks every image it gets
_contract image-contract.sh img:1 img:2
if grep -q "^run --rm --pull=never --label claude.machine-run= --label wordpress.e2e-owner=${OWNER} --entrypoint /bin/sh img:1" "${FAKE_DOCKER_LOG}" && [[ "${OUTPUT}" == *"img:2_no_sh"* ]]; then _pass "image_contract_labels_every_probe_and_checks_every_image"; else _fail "image_contract_labels_every_probe_and_checks_every_image" "${OUTPUT: -300}; $(head -c 600 "${FAKE_DOCKER_LOG}")"; fi

# the volumes and networks of the project are owner-checked as the containers are: with no
# container listed, a missing, foreign or mixed owner or a failed listing keeps everything
for kind in volume network; do
    var=FAKE_VOLUMES
    [[ "${kind}" == network ]] && var=FAKE_NETWORKS
    for state in unlabelled foreign mixed fail; do
        : > "${FAKE_DOCKER_LOG}"
        OUTPUT=$(env FAKE_PS=empty "${var}=${state}" bash -c 'source "$1/tests/stack.sh"; stack_use "$2"; COMPOSE=(docker compose -f x.yml); stack_down' _ "${ROOT}" wordpress-e2e 2>&1)
        STATUS=$?
        if [[ ${STATUS} -ne 0 ]] && ! grep -q -E '^compose .* down ' "${FAKE_DOCKER_LOG}" && [[ "${OUTPUT}" == *"another owner or without an owner label"* || "${OUTPUT}" == *"could not be listed"* ]]; then
            _pass "empty_containers_with_${state}_${kind}s_keep_the_stack"
        else
            _fail "empty_containers_with_${state}_${kind}s_keep_the_stack" "exit ${STATUS}: ${OUTPUT}; $(cat "${FAKE_DOCKER_LOG}")"
        fi
    done
done
: > "${FAKE_DOCKER_LOG}"
OUTPUT=$(env FAKE_PS=empty FAKE_VOLUMES=own FAKE_NETWORKS=own bash -c 'source "$1/tests/stack.sh"; stack_use "$2"; COMPOSE=(docker compose -f x.yml); stack_down' _ "${ROOT}" wordpress-e2e 2>&1)
STATUS=$?
if [[ ${STATUS} -eq 0 ]] && grep -q "^compose -f x.yml down --volumes --remove-orphans \[project=wordpress-e2e-${OWNER}\]" "${FAKE_DOCKER_LOG}" && grep -q "^volume ls --filter name=wordpress-e2e-${OWNER}_" "${FAKE_DOCKER_LOG}" && grep -q "^network ls --filter label=com.docker.compose.project=wordpress-e2e-${OWNER}" "${FAKE_DOCKER_LOG}"; then _pass "owned_volumes_and_networks_are_removed_with_the_stack"; else _fail "owned_volumes_and_networks_are_removed_with_the_stack" "exit ${STATUS}: ${OUTPUT}; $(cat "${FAKE_DOCKER_LOG}")"; fi
for index in 0 1; do
    for var in FAKE_VOLUMES FAKE_NETWORKS; do
        : > "${FAKE_DOCKER_LOG}"
        OUTPUT=$(env FAKE_PS=empty "${var}=foreign" bash "${ROOT}/tests/${RUNNERS[index]}" 2>&1)
        STATUS=$?
        if [[ ${STATUS} -ne 0 ]] && ! _changed && [[ "${OUTPUT}" == *"another owner or without an owner label"* ]]; then _pass "${RUNNERS[index]}_keeps_a_stack_with_foreign_${var#FAKE_}"; else _fail "${RUNNERS[index]}_keeps_a_stack_with_foreign_${var#FAKE_}" "exit ${STATUS}: ${OUTPUT: -300}; $(cat "${FAKE_DOCKER_LOG}")"; fi
    done
done

# negative in a copy: without the volume and network check, the same foreign volume is removed with the stack
mkdir -p "${WORK}/idle/tests"
IDLE=$(<"${ROOT}/tests/stack.sh")
LOOP='for kind in volume network; do'
NOLOOP='for kind in; do'
IDLE="${IDLE/"${LOOP}"/"${NOLOOP}"}"
if [[ "${IDLE}" != *"${LOOP}"* ]]; then
    printf '%s\n' "${IDLE}" > "${WORK}/idle/tests/stack.sh"
    : > "${FAKE_DOCKER_LOG}"
    OUTPUT=$(env FAKE_PS=empty FAKE_VOLUMES=foreign bash -c 'source "$1/tests/stack.sh"; stack_use "$2"; COMPOSE=(docker compose -f x.yml); stack_down' _ "${WORK}/idle" wordpress-e2e 2>&1)
    STATUS=$?
    if [[ ${STATUS} -eq 0 ]] && grep -q -E '^compose .* down ' "${FAKE_DOCKER_LOG}"; then _pass "mutant_without_the_volume_and_network_check_removes_the_foreign_volume"; else _fail "mutant_without_the_volume_and_network_check_removes_the_foreign_volume" "exit ${STATUS}: ${OUTPUT}"; fi
else
    _fail "mutant_of_the_volume_check_was_built" "the loop of stack_owned has another form"
fi

# the stacks of the compose files carry the owner label on every container, volume and network,
# and no compose file names a project or a product tag of its own
for file in tests/e2e/docker-compose.yml tests/e2e-oidc/docker-compose.yml; do
    if grep -q '^name:' "${ROOT}/${file}" || grep -q -E 'image: mwaeckerlin/wordpress-' "${ROOT}/${file}"; then
        _fail "$(basename "$(dirname "${file}")")_compose_has_no_fixed_project_or_product_tag" "${file} names a project or a product tag"
    else
        _pass "$(basename "$(dirname "${file}")")_compose_has_no_fixed_project_or_product_tag"
    fi
    # a service without `networks:` joins the default network, which then needs the owner label too
    if grep -q -A1 '^  default:$' "${ROOT}/${file}" && grep -A1 '^  default:$' "${ROOT}/${file}" | grep -q 'labels: \*labels'; then
        _pass "$(basename "$(dirname "${file}")")_compose_labels_the_default_network"
    else
        _fail "$(basename "$(dirname "${file}")")_compose_labels_the_default_network" "${file} does not label the default network"
    fi
done

# the wrapper removes its private tags on every way out: a signal while the build or the contract still
# runs in the foreground ends it with 143 and leaves no tag, also when the lookup or the removal fails;
# a copy without the exit trap leaves the tags behind
for phase in build contract; do
    for failure in none rm ls; do
        : > "${FAKE_DOCKER_LOG}"
        sleeper=FAKE_RUN_SLEEP=5
        [[ "${phase}" == build ]] && sleeper=FAKE_BUILD_SLEEP=5
        injected=FAKE_UNUSED=1
        [[ "${failure}" == rm ]] && injected=FAKE_RM=fail
        [[ "${failure}" == ls ]] && injected=FAKE_IMAGE_LS=fail
        env "${sleeper}" "${injected}" timeout --preserve-status --signal=TERM 2 bash "${ROOT}/tests/image-check.sh" image > "${WORK}/interrupted.out" 2>&1
        STATUS=$?
        lookup="^image ls --quiet --filter reference=.*-test:"
        removal="^image rm .*-test:"
        if [[ ${STATUS} -eq 143 ]] && grep -q -E "${lookup}" "${FAKE_DOCKER_LOG}" && { [[ "${failure}" != none ]] || grep -q -E "${removal}" "${FAKE_DOCKER_LOG}"; }; then
            _pass "signal_during_the_${phase}_removes_the_tags_and_keeps_143_with_failing_${failure}"
        else
            _fail "signal_during_the_${phase}_removes_the_tags_and_keeps_143_with_failing_${failure}" "exit ${STATUS}: $(cat "${FAKE_DOCKER_LOG}")"
        fi
    done
done
mkdir -p "${WORK}/leakywrapper/tests"
LEAKY=$(<"${ROOT}/tests/image-check.sh")
TRAP='trap finish EXIT'
NOTRAP='trap : EXIT'
LEAKY="${LEAKY/"${TRAP}"/"${NOTRAP}"}"
if [[ "${LEAKY}" == *"${NOTRAP}"* ]]; then
    cp "${ROOT}/tests/stack.sh" "${WORK}/leakywrapper/tests/stack.sh"
    mkdir -p "${WORK}/leakywrapper/tests/e2e"
    cp "${ROOT}/tests/e2e/docker-compose.yml" "${WORK}/leakywrapper/tests/e2e/docker-compose.yml"
    printf '%s\n' "${LEAKY}" > "${WORK}/leakywrapper/tests/image-check.sh"
    : > "${FAKE_DOCKER_LOG}"
    env FAKE_BUILD_SLEEP=5 timeout --preserve-status --signal=TERM 2 bash "${WORK}/leakywrapper/tests/image-check.sh" image > "${WORK}/leaky.out" 2>&1
    if ! grep -q -E "^image rm .*-test:" "${FAKE_DOCKER_LOG}"; then _pass "mutant_wrapper_without_the_exit_trap_leaves_the_tags_behind"; else _fail "mutant_wrapper_without_the_exit_trap_leaves_the_tags_behind" "$(cat "${FAKE_DOCKER_LOG}")"; fi
else
    _fail "mutant_of_the_wrapper_trap_was_built" "the trap of tests/image-check.sh has another form"
fi

# a second TERM while the removal of the tag runs does not end the wrapper: the removal is finished, the lock stays
# held until then and is free after, and the status is that of the first signal; a copy that resets INT and TERM
# before the cleanup is ended by the second signal
_twice() {
    : > "${FAKE_DOCKER_LOG}"
    env FAKE_BUILD_SLEEP=2 FAKE_RM_SLEEP=4 timeout --preserve-status --signal=TERM 3 timeout --foreground --preserve-status --signal=TERM 1 bash "${ROOT}/tests/image-check.sh" image > "${WORK}/twice.out" 2>&1 &
    local outer=$!
    for _ in $(seq 1 100); do grep -q "^image rm " "${FAKE_DOCKER_LOG}" && break; sleep 0.1; done
    sleep 1.5
    if flock -n "${E2E_LOCK_DIR}/e2e-wordpress-e2e.lock" true; then DURING=free; else DURING=held; fi
    wait "${outer}"
    STATUS=$?
    echo "wrapper ended" >> "${FAKE_DOCKER_LOG}"
    if flock -n "${E2E_LOCK_DIR}/e2e-wordpress-e2e.lock" true; then AFTER=free; else AFTER=held; fi
    if grep -q "^removal finished" "${FAKE_DOCKER_LOG}"; then FINISHED=yes; else FINISHED=no; fi
    FIN_LINE=$(grep -n "^removal finished" "${FAKE_DOCKER_LOG}" | head -n 1 | cut -d: -f1)
    END_LINE=$(grep -n "^wrapper ended" "${FAKE_DOCKER_LOG}" | head -n 1 | cut -d: -f1)
}
_twice
if [[ "${DURING}" == held && "${AFTER}" == free && "${FINISHED}" == yes && ${STATUS} -eq 143 && -n "${FIN_LINE}" && -n "${END_LINE}" && ${FIN_LINE} -lt ${END_LINE} ]]; then _pass "second_term_during_the_removal_does_not_end_the_wrapper_and_the_lock_stays_held"; else _fail "second_term_during_the_removal_does_not_end_the_wrapper_and_the_lock_stays_held" "during ${DURING}, after ${AFTER}, removal finished ${FINISHED}, exit ${STATUS}: $(cat "${FAKE_DOCKER_LOG}")"; fi
mkdir -p "${WORK}/twicewrapper"
mkdir -p "${WORK}/twicewrapper/tests/e2e"
cp "${ROOT}/tests/stack.sh" "${WORK}/twicewrapper/tests/stack.sh"
cp "${ROOT}/tests/e2e/docker-compose.yml" "${WORK}/twicewrapper/tests/e2e/docker-compose.yml"
OLDTRAP="trap '' INT TERM"
NEWTRAP="trap - INT TERM"
TWICE=$(<"${ROOT}/tests/image-check.sh")
TWICE="${TWICE/"${OLDTRAP}"/"${NEWTRAP}"}"
if [[ "${TWICE}" == *"${NEWTRAP}"* && "${TWICE}" != *"${OLDTRAP}"* ]]; then
    printf '%s\n' "${TWICE}" > "${WORK}/twicewrapper/tests/image-check.sh"
    _twice_mutant() { :; }
    : > "${FAKE_DOCKER_LOG}"
    env FAKE_BUILD_SLEEP=2 FAKE_RM_SLEEP=4 timeout --preserve-status --signal=TERM 3 timeout --foreground --preserve-status --signal=TERM 1 bash "${WORK}/twicewrapper/tests/image-check.sh" image > "${WORK}/twice-mutant.out" 2>&1
    echo "wrapper ended" >> "${FAKE_DOCKER_LOG}"
    # the orphaned removal ends later; the wrapper itself must have ended before it
    sleep 3.5
    FIN_LINE=$(grep -n "^removal finished" "${FAKE_DOCKER_LOG}" | head -n 1 | cut -d: -f1)
    END_LINE=$(grep -n "^wrapper ended" "${FAKE_DOCKER_LOG}" | head -n 1 | cut -d: -f1)
    if [[ -n "${END_LINE}" && ( -z "${FIN_LINE}" || ${END_LINE} -lt ${FIN_LINE} ) ]]; then _pass "mutant_that_resets_int_and_term_before_the_cleanup_is_ended_by_the_second_signal"; else _fail "mutant_that_resets_int_and_term_before_the_cleanup_is_ended_by_the_second_signal" "$(cat "${FAKE_DOCKER_LOG}")"; fi
else
    _fail "mutant_of_the_signal_reset_was_built" "the reset of the wrapper has another form"
fi

# a second INT while the removal of the tag runs does not end the wrapper: the removal is finished, the lock stays
# held until then and is free after, and the status is that of the first signal; a copy that resets only INT
# before the cleanup is ended by the second signal
_twiceint() {
    : > "${FAKE_DOCKER_LOG}"
    env FAKE_BUILD_SLEEP=2 FAKE_RM_SLEEP=4 timeout --preserve-status --signal=INT 3 timeout --foreground --preserve-status --signal=TERM 1 bash "${ROOT}/tests/image-check.sh" image > "${WORK}/twiceint.out" 2>&1 &
    local outer=$!
    for _ in $(seq 1 100); do grep -q "^image rm " "${FAKE_DOCKER_LOG}" && break; sleep 0.1; done
    sleep 1.5
    if flock -n "${E2E_LOCK_DIR}/e2e-wordpress-e2e.lock" true; then DURING=free; else DURING=held; fi
    wait "${outer}"
    STATUS=$?
    echo "wrapper ended" >> "${FAKE_DOCKER_LOG}"
    if flock -n "${E2E_LOCK_DIR}/e2e-wordpress-e2e.lock" true; then AFTER=free; else AFTER=held; fi
    if grep -q "^removal finished" "${FAKE_DOCKER_LOG}"; then FINISHED=yes; else FINISHED=no; fi
    FIN_LINE=$(grep -n "^removal finished" "${FAKE_DOCKER_LOG}" | head -n 1 | cut -d: -f1)
    END_LINE=$(grep -n "^wrapper ended" "${FAKE_DOCKER_LOG}" | head -n 1 | cut -d: -f1)
}
_twiceint
if [[ "${DURING}" == held && "${AFTER}" == free && "${FINISHED}" == yes && ${STATUS} -eq 143 && -n "${FIN_LINE}" && -n "${END_LINE}" && ${FIN_LINE} -lt ${END_LINE} ]]; then _pass "second_int_during_the_removal_does_not_end_the_wrapper_and_the_lock_stays_held"; else _fail "second_int_during_the_removal_does_not_end_the_wrapper_and_the_lock_stays_held" "during ${DURING}, after ${AFTER}, removal finished ${FINISHED}, exit ${STATUS}: $(cat "${FAKE_DOCKER_LOG}")"; fi
mkdir -p "${WORK}/twiceintwrapper"
mkdir -p "${WORK}/twiceintwrapper/tests/e2e"
cp "${ROOT}/tests/stack.sh" "${WORK}/twiceintwrapper/tests/stack.sh"
cp "${ROOT}/tests/e2e/docker-compose.yml" "${WORK}/twiceintwrapper/tests/e2e/docker-compose.yml"
OLDTRAP="trap '' INT TERM"
NEWTRAP="trap - INT"$'\n'"    trap '' TERM"
TWICE=$(<"${ROOT}/tests/image-check.sh")
TWICE="${TWICE/"${OLDTRAP}"/"${NEWTRAP}"}"
if [[ "${TWICE}" == *"${NEWTRAP}"* && "${TWICE}" != *"${OLDTRAP}"* ]]; then
    printf '%s\n' "${TWICE}" > "${WORK}/twiceintwrapper/tests/image-check.sh"
    _twiceint_mutant() { :; }
    : > "${FAKE_DOCKER_LOG}"
    env FAKE_BUILD_SLEEP=2 FAKE_RM_SLEEP=4 timeout --preserve-status --signal=INT 3 timeout --foreground --preserve-status --signal=TERM 1 bash "${WORK}/twiceintwrapper/tests/image-check.sh" image > "${WORK}/twiceint-mutant.out" 2>&1
    echo "wrapper ended" >> "${FAKE_DOCKER_LOG}"
    # the orphaned removal ends later; the wrapper itself must have ended before it
    sleep 3.5
    FIN_LINE=$(grep -n "^removal finished" "${FAKE_DOCKER_LOG}" | head -n 1 | cut -d: -f1)
    END_LINE=$(grep -n "^wrapper ended" "${FAKE_DOCKER_LOG}" | head -n 1 | cut -d: -f1)
    if [[ -n "${END_LINE}" && ( -z "${FIN_LINE}" || ${END_LINE} -lt ${FIN_LINE} ) ]]; then _pass "mutant_that_resets_only_int_before_the_cleanup_is_ended_by_the_second_int"; else _fail "mutant_that_resets_only_int_before_the_cleanup_is_ended_by_the_second_int" "$(cat "${FAKE_DOCKER_LOG}")"; fi
else
    _fail "mutant_of_the_int_reset_was_built" "the reset of the wrapper has another form"
fi

# an interrupt from the keyboard ends the wrapper with 130 and cleans up as a termination does
for phase in build contract; do
    : > "${FAKE_DOCKER_LOG}"
    sleeper=FAKE_RUN_SLEEP=5
    [[ "${phase}" == build ]] && sleeper=FAKE_BUILD_SLEEP=5
    env "${sleeper}" timeout --preserve-status --signal=INT 2 bash "${ROOT}/tests/image-check.sh" image > "${WORK}/interrupted-int.out" 2>&1
    STATUS=$?
    if [[ ${STATUS} -eq 130 ]] && grep -q -E "^image ls --quiet --filter reference=.*-test:" "${FAKE_DOCKER_LOG}" && grep -q -E "^image rm .*-test:" "${FAKE_DOCKER_LOG}"; then
        _pass "interrupt_during_the_${phase}_ends_with_130_and_removes_the_tags"
    else
        _fail "interrupt_during_the_${phase}_ends_with_130_and_removes_the_tags" "exit ${STATUS}: $(cat "${FAKE_DOCKER_LOG}")"
    fi
done

RUNNER=run-e2e.sh
# the normal cleanup of the runner, which the EXIT trap starts after a signal, holds the lock and ignores a second INT or
# TERM: the first TERM ends the runner during its build, the second signal arrives while the removal of its image runs;
# the removal is finished before the runner ends, the lock is held until then and free after, and the status is that
# of the first signal; a copy with the old stack_finish is ended by the second signal
_finish_signals() {
    : > "${FAKE_DOCKER_LOG}"
    # a plain `&` starts the job with SIGINT ignored, so the second INT would reach nothing: job control starts it as a terminal does
    set -m
    env FAKE_PS=empty FAKE_BUILD_SLEEP=2 FAKE_RM_SLEEP=4 timeout --preserve-status --signal="$1" 3 timeout --foreground --preserve-status --signal=TERM 1 bash "$2/tests/${RUNNER}" > "${WORK}/finish-$1.out" 2>&1 &
    local outer=$!
    set +m
    for _ in $(seq 1 100); do grep -q "^image rm " "${FAKE_DOCKER_LOG}" && break; sleep 0.1; done
    sleep 1.5
    if flock -n "${E2E_LOCK_DIR}/e2e-wordpress-e2e.lock" true; then DURING=free; else DURING=held; fi
    wait "${outer}"
    STATUS=$?
    echo "runner ended" >> "${FAKE_DOCKER_LOG}"
    if flock -n "${E2E_LOCK_DIR}/e2e-wordpress-e2e.lock" true; then AFTER=free; else AFTER=held; fi
    # the orphaned removal of a runner that was ended early finishes later
    sleep "$3"
    REMOVALS=$(grep -c "^image rm " "${FAKE_DOCKER_LOG}")
    FINISHED=$(grep -c "^removal finished" "${FAKE_DOCKER_LOG}")
    FIN_LINE=$(grep -n "^removal finished" "${FAKE_DOCKER_LOG}" | tail -n 1 | cut -d: -f1)
    END_LINE=$(grep -n "^runner ended" "${FAKE_DOCKER_LOG}" | head -n 1 | cut -d: -f1)
}
# the copy of the checkout with the old stack_finish: the other entries are links, tests/ is a copy
FINISHROOT="${WORK}/finishroot"
mkdir -p "${FINISHROOT}"
for entry in "${ROOT}"/* "${ROOT}"/.[!.]*; do
    [[ -e "${entry}" ]] || continue
    case "${entry##*/}" in tests | build | node_modules | .git) continue ;; esac
    ln -s "${entry}" "${FINISHROOT}/${entry##*/}"
done
cp -r "${ROOT}/tests" "${FINISHROOT}/tests"
OLDFINISH=$(<"${FINISHROOT}/tests/stack.sh")
IGNORING="    trap '' INT TERM"$'\n'
NOTIGNORING=""
OLDFINISH="${OLDFINISH/"${IGNORING}"/"${NOTIGNORING}"}"
FINISH_MUTANT=1
if [[ "${OLDFINISH}" == *"trap '' INT TERM"* ]]; then
    FINISH_MUTANT=0
    _fail "mutant_of_stack_finish_was_built" "stack_finish has another form"
else
    printf '%s\n' "${OLDFINISH}" > "${FINISHROOT}/tests/stack.sh"
fi
for sig in INT TERM; do
    _finish_signals "${sig}" "${ROOT}" 0
    if [[ "${DURING}" == held && "${AFTER}" == free && ${STATUS} -eq 143 && ${REMOVALS} -ge 1 && ${FINISHED} -eq ${REMOVALS} && -n "${FIN_LINE}" && -n "${END_LINE}" && ${FIN_LINE} -lt ${END_LINE} ]]; then
        _pass "second_${sig}_during_the_runner_cleanup_does_not_end_it_and_the_lock_stays_held"
    else
        _fail "second_${sig}_during_the_runner_cleanup_does_not_end_it_and_the_lock_stays_held" "during ${DURING}, after ${AFTER}, exit ${STATUS}, removals ${REMOVALS}, finished ${FINISHED}: $(cat "${FAKE_DOCKER_LOG}")"
    fi
    if [[ ${FINISH_MUTANT} -eq 1 ]]; then
        _finish_signals "${sig}" "${FINISHROOT}" 3.5
        if [[ -n "${END_LINE}" && ( -z "${FIN_LINE}" || ${END_LINE} -lt ${FIN_LINE} ) ]]; then
            _pass "mutant_with_the_old_stack_finish_is_ended_by_a_second_${sig}"
        else
            _fail "mutant_with_the_old_stack_finish_is_ended_by_a_second_${sig}" "$(cat "${FAKE_DOCKER_LOG}")"
        fi
    fi
done

# the contract of the unprivileged helpers on more fixtures: a product image keeps its own user unless a user: names root,
# a helper image built here ends with its non-root user, and a directory that was not measured fails
_fixture a 'FROM mwaeckerlin/php-fpm\nUSER root\n' Dockerfile
_unprivileged
if [[ ${STATUS} -ne 0 ]]; then _pass "product_dockerfile_with_root_user_fails"; else _fail "product_dockerfile_with_root_user_fails" "exit ${STATUS}: ${OUTPUT}"; fi
_fixture a 'FROM python:3.12-slim\nUSER 10001\n' Dockerfile
_unprivileged
if [[ ${STATUS} -eq 0 ]]; then _pass "built_helper_with_user_10001_passes"; else _fail "built_helper_with_user_10001_passes" "exit ${STATUS}: ${OUTPUT}"; fi
_fixture a 'FROM python:3.12-slim\nUSER tester\nUSER root\n' Dockerfile
_unprivileged
if [[ ${STATUS} -ne 0 ]]; then _pass "built_helper_with_user_tester_and_user_root_fails"; else _fail "built_helper_with_user_tester_and_user_root_fails" "exit ${STATUS}: ${OUTPUT}"; fi
_fixture a 'services:\n  product:\n    image: mwaeckerlin/wordpress-nginx\n    user: "0"\n' docker-compose.yml
_unprivileged
if [[ ${STATUS} -ne 0 ]]; then _pass "product_image_with_user_0_fails"; else _fail "product_image_with_user_0_fails" "exit ${STATUS}: ${OUTPUT}"; fi
# the root image of the volume fix is exempt for the service wp-access-fix only, and only as a one-shot without ports or restart
_fixture a 'services:\n  wp-access-fix:\n    image: mwaeckerlin/allow-write-access\n' docker-compose.yml
_unprivileged
if [[ ${STATUS} -eq 0 ]]; then _pass "wp_access_fix_with_the_root_image_is_exempt"; else _fail "wp_access_fix_with_the_root_image_is_exempt" "exit ${STATUS}: ${OUTPUT}"; fi
_fixture a 'services:\n  other:\n    image: mwaeckerlin/allow-write-access\n' docker-compose.yml
_unprivileged
if [[ ${STATUS} -ne 0 && "${OUTPUT}" == *"FAIL  compose_a_docker-compose.yml_other_sets_user"* ]]; then _pass "another_service_with_the_root_image_fails"; else _fail "another_service_with_the_root_image_fails" "exit ${STATUS}: ${OUTPUT}"; fi
_fixture a 'services:\n  wp-access-fix:\n    image: mwaeckerlin/allow-write-access\n    ports:\n      - "8080:80"\n' docker-compose.yml
_unprivileged
if [[ ${STATUS} -ne 0 ]]; then _pass "wp_access_fix_with_ports_fails"; else _fail "wp_access_fix_with_ports_fails" "exit ${STATUS}: ${OUTPUT}"; fi
_fixture a 'services:\n  wp-access-fix:\n    image: mwaeckerlin/allow-write-access\n    restart: always\n' docker-compose.yml
_unprivileged
if [[ ${STATUS} -ne 0 ]]; then _pass "wp_access_fix_with_a_restart_policy_fails"; else _fail "wp_access_fix_with_a_restart_policy_fails" "exit ${STATUS}: ${OUTPUT}"; fi
_fixture a 'services:\n  wp-access-fix:\n    image: mwaeckerlin/allow-write-access\n    user: root\n' docker-compose.yml
_unprivileged
if [[ ${STATUS} -ne 0 ]]; then _pass "wp_access_fix_with_user_root_fails"; else _fail "wp_access_fix_with_user_root_fails" "exit ${STATUS}: ${OUTPUT}"; fi
_fixture a 'services:\n  other:\n    image: mwaeckerlin/wordpress-nginx\n    user: root\n' docker-compose.yml
_unprivileged
if [[ ${STATUS} -ne 0 ]]; then _pass "another_product_service_with_user_root_fails"; else _fail "another_product_service_with_user_root_fails" "exit ${STATUS}: ${OUTPUT}"; fi
OUTPUT=$(bash "${ROOT}/tests/unprivileged-contract.sh" "${WORK}/no-such-directory" 2>&1)
STATUS=$?
if [[ ${STATUS} -eq 2 ]]; then _pass "missing_directory_ends_the_contract_with_status_2"; else _fail "missing_directory_ends_the_contract_with_status_2" "exit ${STATUS}: ${OUTPUT}"; fi
rm -rf "${WORK}/fx" && mkdir -p "${WORK}/fx"
_unprivileged
if [[ ${STATUS} -ne 0 && "${OUTPUT}" == *"FAIL  directory_holds_a_dockerfile_or_a_compose_file"* ]]; then _pass "empty_directory_fails"; else _fail "empty_directory_fails" "exit ${STATUS}: ${OUTPUT}"; fi
_fixture a 'FROM python:3.12-slim\nUSER app\n' Dockerfile
chmod 000 "${WORK}/fx/a/Dockerfile"
_unprivileged
chmod 644 "${WORK}/fx/a/Dockerfile"
if [[ "$(id -u)" == 0 ]]; then
    _pass "unreadable_file_fails_skipped_as_root"
elif [[ ${STATUS} -ne 0 && "${OUTPUT}" == *"FAIL  dockerfile_a_Dockerfile_is_read"* ]]; then
    _pass "unreadable_file_fails"
else
    _fail "unreadable_file_fails" "exit ${STATUS}: ${OUTPUT}"
fi

# every service, volume and network of a compose file of the runners carries the owner labels, and the images are the private tags
_compose_labels() {
    local file="$1" line section="" key="" labelled=0 missing=""
    local text
    text=$(<"${file}") || { echo "unreadable"; return; }
    while IFS= read -r line; do
        if [[ "${line}" =~ ^([a-z-]+):[[:space:]]*$ ]]; then
            [[ -n "${key}" && ${labelled} -eq 0 ]] && missing+=" ${section}/${key}"
            section="${BASH_REMATCH[1]}"; key=""; labelled=0
            continue
        fi
        [[ "${section}" == services || "${section}" == volumes || "${section}" == networks ]] || continue
        if [[ "${line}" =~ ^\ \ ([A-Za-z0-9_-]+):[[:space:]]*(\{\})?[[:space:]]*$ ]]; then
            [[ -n "${key}" && ${labelled} -eq 0 ]] && missing+=" ${section}/${key}"
            key="${BASH_REMATCH[1]}"; labelled=0
        elif [[ "${line}" =~ labels:\ \*labels ]]; then
            labelled=1
        fi
    done <<< "${text}"
    [[ -n "${key}" && ${labelled} -eq 0 ]] && missing+=" ${section}/${key}"
    echo "${missing}"
}
for compose in tests/e2e/docker-compose.yml tests/e2e-oidc/docker-compose.yml; do
    MISSING=$(_compose_labels "${ROOT}/${compose}")
    if [[ -z "${MISSING}" ]]; then _pass "every_resource_of_${compose//\//_}_carries_the_owner_labels"; else _fail "every_resource_of_${compose//\//_}_carries_the_owner_labels" "without labels:${MISSING}"; fi
done
_fixture a 'x-labels: &labels\n  a: b\nservices:\n  one:\n    labels: *labels\n  two:\n    image: x\nvolumes:\n  data:\n    labels: *labels\nnetworks:\n  default:\n' docker-compose.yml
MISSING=$(_compose_labels "${WORK}/fx/a/docker-compose.yml")
if [[ "${MISSING}" == *"services/two"* && "${MISSING}" == *"networks/default"* && "${MISSING}" != *"services/one"* && "${MISSING}" != *"volumes/data"* ]]; then _pass "unlabelled_service_and_default_network_of_a_fixture_are_found"; else _fail "unlabelled_service_and_default_network_of_a_fixture_are_found" "found:${MISSING}"; fi
if grep -q -E 'image: *mwaeckerlin/wordpress-(nginx|php-fpm)(:|$)' "${ROOT}/tests/e2e/docker-compose.yml" "${ROOT}/tests/e2e-oidc/docker-compose.yml"; then _fail "compose_files_name_no_published_product_tag" "a compose file of the runners names the published tag"; else _pass "compose_files_name_no_published_product_tag"; fi

# the OpenID Connect runner: a browser container of another owner or one that cannot be inspected stops it before it builds,
# its project carries the hash of the checkout, and a failing phase does not skip the later ones
for container in foreign inspectfail; do
    : > "${FAKE_DOCKER_LOG}"
    OUTPUT=$(FAKE_PS=empty FAKE_CONTAINER="${container}" bash "${ROOT}/tests/run-e2e-oidc.sh" 2>&1)
    STATUS=$?
    if [[ ${STATUS} -ne 0 ]] && ! grep -q -E '^compose .* (up|run|build|exec) ' "${FAKE_DOCKER_LOG}" && ! grep -q "^rm " "${FAKE_DOCKER_LOG}"; then
        _pass "run_e2e_oidc_stops_at_a_${container}_browser_container_before_it_builds"
    else
        _fail "run_e2e_oidc_stops_at_a_${container}_browser_container_before_it_builds" "exit ${STATUS}: ${OUTPUT: -300}; $(cat "${FAKE_DOCKER_LOG}")"
    fi
done
: > "${FAKE_DOCKER_LOG}"
OUTPUT=$(FAKE_PS=own FAKE_COMPOSE=run bash "${ROOT}/tests/run-e2e-oidc.sh" 2>&1)
STATUS=$?
PHASES=$(grep -c -E "^compose .* up -d --no-deps --force-recreate wordpress-php-fpm \[project=wordpress-e2e-oidc-${OWNER}\]" "${FAKE_DOCKER_LOG}")
if [[ ${STATUS} -ne 0 && ${PHASES} -eq 4 ]]; then _pass "run_e2e_oidc_runs_every_phase_after_a_failing_phase_under_the_project_of_the_checkout"; else _fail "run_e2e_oidc_runs_every_phase_after_a_failing_phase_under_the_project_of_the_checkout" "exit ${STATUS}, phases ${PHASES}: ${OUTPUT: -300}"; fi
: > "${FAKE_DOCKER_LOG}"
OUTPUT=$(FAKE_PS=own FAKE_DOWN=fail bash "${ROOT}/tests/run-e2e-oidc.sh" 2>&1)
STATUS=$?
if [[ ${STATUS} -ne 0 ]]; then _pass "run_e2e_oidc_fails_when_the_stack_cannot_be_removed"; else _fail "run_e2e_oidc_fails_when_the_stack_cannot_be_removed" "exit ${STATUS}: ${OUTPUT: -300}"; fi

echo ""
echo "==> Ownership contract results: ${PASS} passed, ${FAIL} failed"
if [[ ${FAIL} -gt 0 ]]; then
    echo "==> Failed contracts: ${FAILED_NAMES[*]}"
    exit 1
fi
