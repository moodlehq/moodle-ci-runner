#!/usr/bin/env bash
#
# This file is part of the Moodle Continuous Integration Project.
#
# Moodle is free software: you can redistribute it and/or modify
# it under the terms of the GNU General Public License as published by
# the Free Software Foundation, either version 3 of the License, or
# (at your option) any later version.
#
# Moodle is distributed in the hope that it will be useful,
# but WITHOUT ANY WARRANTY; without even the implied warranty of
# MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
# GNU General Public License for more details.
#
# You should have received a copy of the GNU General Public License
# along with Moodle.  If not, see <https://www.gnu.org/licenses/>.

# Prechecker job type functions.
#
# Runs local_ci's remote_branch_checker.sh against a remote branch in the PHP image.
# The local_ci checkout is mounted read-only.

# Working directory within the PHP container.
PRECHECKER_SITEROOT=/var/www/html

# Home of the user running the checker (the default one isn't writable, and git needs it for its config).
PRECHECKER_HOME=/tmp/precheck-home

# Directory, within the PHP container, where the branch being checked is cloned (WORKSPACE for the checker).
# The checker removes and clones it, so it's created by the checker itself inside the writable home.
PRECHECKER_CHECKDIR="${PRECHECKER_HOME}/workspace"

# Read-only reference repository, when supplied by the worker.
PRECHECKER_REFERENCE_DIR=/tmp/precheck-reference

# Moodle repository cloned when a reference repository is available (local_ci clones this same one otherwise).
PRECHECKER_MOODLE_REPOSITORY_DEFAULT=https://github.com/moodle/moodle.git

# Path to the local_ci checker inside the container.
PRECHECKER_CI_DIR="${PRECHECKER_SITEROOT}/local/ci"

# Inputs of remote_branch_checker.sh that must be set.
PRECHECKER_REQUIRED_INPUTS=(remote branch integrateto issue)

# Inputs of remote_branch_checker.sh that are optional.
# (pushremote is deliberately not here: the push is done from the host, so the container never needs credentials).
PRECHECKER_OPTIONAL_INPUTS=(
    filtering format rebasewarn rebaseerror maxcommitswarn maxcommitserror
)

# The prechecker clones the branch to check itself, it doesn't use a Moodle checkout (CODEDIR).
function prechecker_needs_codedir() {
    return 1
}

# Prechecker information to be added to the summary.
function prechecker_to_summary() {
    echo "== Image: ${DOCKER_PHP}"
    echo "== Local CI path: ${LOCAL_CI_PATH}"
    echo "== remote: ${remote}"
    echo "== branch: ${branch}"
    echo "== integrateto: ${integrateto}"
    echo "== issue: ${issue}"
    echo "== phpdoc (moodlecheck): not run, it needs an installed Moodle site"
}

function prechecker_to_env_file() {
    echo NODE_VERSION
}

# This job type defines the following env variables
function prechecker_env() {
    env=(
        PRECHECKER_IMAGE
        PRECHECKER_REFERENCE_PATH
        PRECHECKER_MOODLE_REPOSITORY
        NODE_VERSION
        remote
        branch
        integrateto
        issue
        filtering
        format
        rebasewarn
        rebaseerror
        maxcommitswarn
        maxcommitserror
        pushremote
        githuboauthtoken
        EXITCODE
    )
    echo "${env[@]}"
}

# Prechecker needed modules. Note that the order is important.
function prechecker_modules() {
    local modules=(
        env
        docker
        docker-logs
        docker-php
        docker-healthy
        docker-summary
    )
    echo "${modules[@]}"
}

# Prechecker job type checks.
function prechecker_check() {
    # Check all module dependencies.
    verify_modules $(prechecker_modules)
    verify_utilities git

    # These env variables must be set for the job to work.
    verify_env UUID ENVIROPATH WEBSERVER WORKSPACE LOCAL_CI_PATH

    local input
    for input in "${PRECHECKER_REQUIRED_INPUTS[@]}"; do
        if [[ -z "${!input}" ]]; then
            exit_error "${input} must be defined (required inputs: ${PRECHECKER_REQUIRED_INPUTS[*]})."
        fi
    done

    # issue and integrateto end up in the name of the branch pushed from the host, so keep them to safe characters.
    for input in issue integrateto; do
        if [[ ! "${!input}" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]]; then
            exit_error "${input} contains invalid characters: ${!input}"
        fi
    done
    if [[ "${pushremote}" == -* ]]; then
        exit_error "pushremote must be a git remote, not an option: ${pushremote}"
    fi

    if [[ -z "${LOCAL_CI_PATH}" ]] || [[ ! -d "${LOCAL_CI_PATH}/remote_branch_checker" ]]; then
        exit_error "LOCAL_CI_PATH must be defined and point to a valid moodle-local_ci checkout"
    fi
    if ! prechecker_local_ci_has_dependencies && [[ ! -f "${LOCAL_CI_PATH}/composer.json" ]]; then
        exit_error "LOCAL_CI_PATH must contain composer.json when its Composer dependencies are missing"
    fi
}

# Whether the local_ci checkout already has its Composer dependencies installed.
function prechecker_local_ci_has_dependencies() {
    [[ -f "${LOCAL_CI_PATH}/vendor/bin/phpcs" ]] && [[ -f "${LOCAL_CI_PATH}/vendor/autoload.php" ]]
}

# Prechecker job type config.
function prechecker_config() {
    # Apply some defaults.
    PRECHECKER_IMAGE="${PRECHECKER_IMAGE:-${DOCKER_PHP}}"
    DOCKER_PHP="${PRECHECKER_IMAGE}"
    NODE_VERSION="${NODE_VERSION:-24}"
    PRECHECKER_MOODLE_REPOSITORY="${PRECHECKER_MOODLE_REPOSITORY:-${PRECHECKER_MOODLE_REPOSITORY_DEFAULT}}"
    EXITCODE=0

    PRECHECKER_INSTALL_DEPENDENCIES=0
    if ! prechecker_local_ci_has_dependencies; then
        PRECHECKER_INSTALL_DEPENDENCIES=1
    fi

    # Resolve to absolute paths, as required by docker bind mounts.
    LOCAL_CI_PATH="$(cd "${LOCAL_CI_PATH}" && pwd)"
    # Keep local_ci at its expected path for its own relative includes.
    DOCKER_PHP_MOUNTS+=(
        -v "${LOCAL_CI_PATH}:${PRECHECKER_SITEROOT}/local/ci:ro"
    )
    if [[ -n "${PRECHECKER_REFERENCE_PATH}" ]]; then
        if [[ -d "${PRECHECKER_REFERENCE_PATH}" ]] &&
            git -C "${PRECHECKER_REFERENCE_PATH}" rev-parse --git-dir > /dev/null 2>&1; then
            PRECHECKER_REFERENCE_PATH="$(cd "${PRECHECKER_REFERENCE_PATH}" && pwd -P)"
            DOCKER_PHP_MOUNTS+=(
                -v "${PRECHECKER_REFERENCE_PATH}:${PRECHECKER_REFERENCE_DIR}:ro"
            )
        else
            print_warning "Moodle reference repository is unavailable; the checker will clone normally."
            PRECHECKER_REFERENCE_PATH=""
        fi
    fi
}

# Prechecker job type setup.
function prechecker_setup() {
    echo
    echo ">>> startsection Initialising Prechecker environment at $(date) <<<"
    echo "============================================================================"

    # The summary module requires moodle-core-copy, which isn't used here, so print our own.
    prechecker_to_summary

    echo "== Configuring git."
    docker exec "${WEBSERVER}" install -d -o www-data -g www-data "${PRECHECKER_HOME}"
    docker exec -u www-data -e HOME="${PRECHECKER_HOME}" "${WEBSERVER}" bash -c \
        'git config --global --add safe.directory "*" && git config --global user.email precheck@moodle.invalid && git config --global user.name precheck'

    if [[ -n "${PRECHECKER_REFERENCE_PATH}" ]]; then
        echo "== Cloning Moodle using the worker reference repository."
        if ! docker exec -u www-data -e HOME="${PRECHECKER_HOME}" "${WEBSERVER}" \
            git clone -q --reference "${PRECHECKER_REFERENCE_DIR}" --dissociate \
            "${PRECHECKER_MOODLE_REPOSITORY}" "${PRECHECKER_CHECKDIR}"; then
            print_warning "Reference clone failed; the checker will clone normally."
            docker exec -u www-data "${WEBSERVER}" rm -rf -- "${PRECHECKER_CHECKDIR}"
        fi
    fi

    if [[ "${PRECHECKER_INSTALL_DEPENDENCIES:-0}" == 1 ]]; then
        echo "== Installing local_ci Composer dependencies in an isolated container copy."
        # The list of files to copy is only needed here: it's removed afterwards so it doesn't end up in the artifacts.
        local filelist="${SHAREDDIR}/prechecker-local-ci-files"
        git -C "${LOCAL_CI_PATH}" ls-files -z --cached --others --exclude-standard > "${filelist}"
        local status=0
        docker exec -u www-data -e HOME="${PRECHECKER_HOME}" \
            -e COMPOSER_CACHE_DIR=/var/www/.composer "${WEBSERVER}" \
            bash -e -o pipefail -c '
                mkdir -p "$2"
                tar -C "$1" --null --no-recursion -T /shared/prechecker-local-ci-files -cf - | tar -C "$2" -xf -
                if [[ -f "$1/composer.lock" ]]; then
                    cp "$1/composer.lock" "$2/composer.lock"
                fi
                if [[ -d "$1/node_modules" && ! -e "$2/node_modules" ]]; then
                    ln -s "$1/node_modules" "$2/node_modules"
                fi
                cd "$2"
                composer install --no-interaction --no-progress --prefer-dist
            ' _ "${PRECHECKER_CI_DIR}" "${PRECHECKER_HOME}/local_ci" || status=$?
        rm -f -- "${filelist}"
        if [[ "${status}" -ne 0 ]]; then
            exit_error "Could not install the local_ci Composer dependencies."
        fi
        PRECHECKER_CI_DIR="${PRECHECKER_HOME}/local_ci"
    fi

    echo "============================================================================"
    echo ">>> stopsection <<<"
}

# Push the precheck branch (the candidate merged into the base) to pushremote, for inspection.
# This runs on the host (the Jenkins agent), so it uses the agent's own git/ssh configuration, never the container's.
# The checker ran code from the candidate (npm, grunt...) in the container, so its repository (config, hooks) is not
# trusted: only a bundle (plain data) leaves the container, and it's pushed from a fresh repository on the host.
# The branch is named like the checker used to: <issue>-<integrateto>-<base short sha>-<candidate short sha>.
function prechecker_push_branch() {
    if [[ -z "${pushremote}" ]]; then
        return 0
    fi

    local precheckbranch="${integrateto}_precheck"
    local gitexec=(docker exec -u www-data -e HOME="${PRECHECKER_HOME}" -w "${PRECHECKER_CHECKDIR}" "${WEBSERVER}" git)

    # Nothing to push when the merge did not happen (the candidate isn't in the precheck branch).
    if ! "${gitexec[@]}" merge-base --is-ancestor FETCH_HEAD "${precheckbranch}" 2> /dev/null; then
        echo "== The branch was not merged, not pushing to ${pushremote}."
        return 0
    fi

    # The branch is created from the base, so the oldest entry of its reflog is the base commit.
    local base candidate
    base="$("${gitexec[@]}" reflog show --format=%H "${precheckbranch}" 2> /dev/null | tail -n 1 | cut -c1-16)"
    candidate="$("${gitexec[@]}" rev-parse --short=16 FETCH_HEAD 2> /dev/null)"
    if [[ ! "${base}" =~ ^[0-9a-f]{16}$ ]] || [[ ! "${candidate}" =~ ^[0-9a-f]{16}$ ]]; then
        print_warning "Could not work out the name of the branch to push to ${pushremote}."
        return 0
    fi
    local pushbranch="${issue}-${integrateto}-${base}-${candidate}"

    echo "== Pushing ${precheckbranch} to ${pushremote} as ${pushbranch}."
    local bundle="${PRECHECKER_HOME}/precheck.bundle"
    local tmpdir
    tmpdir="$(mktemp -d)"
    if "${gitexec[@]}" bundle create -q "${bundle}" "refs/heads/${precheckbranch}" &&
        docker cp "${WEBSERVER}":"${bundle}" "${tmpdir}/precheck.bundle" &&
        git init -q --bare "${tmpdir}/push.git" &&
        git --git-dir="${tmpdir}/push.git" fetch -q --no-tags "${tmpdir}/precheck.bundle" \
            "refs/heads/${precheckbranch}:refs/heads/${pushbranch}" &&
        git --git-dir="${tmpdir}/push.git" -c core.hooksPath=/dev/null \
            push --force -- "${pushremote}" "refs/heads/${pushbranch}:refs/heads/${pushbranch}"; then
        :
    else
        print_warning "Could not push ${pushbranch} to ${pushremote}."
    fi
    rm -rf "${tmpdir}"
    docker exec "${WEBSERVER}" rm -f -- "${bundle}" > /dev/null 2>&1 || true
}

# Prechecker job type run.
function prechecker_run() {
    echo
    echo ">>> startsection Starting Prechecker run at $(date) <<<"
    echo "============================================================================"

    # Variables are passed by name (-e VAR) so secrets (githuboauthtoken) don't show in the logs.
    # phpcmd has no memory limit: phpcs runs out of the default 128M on real branches (and then the cs report is lost).
    # LOCAL_CI_TESTS_RUNNING is how local_ci skips moodlecheck (phpdoc), which needs an installed Moodle site
    # (and local/moodlecheck) that this job doesn't have. So phpdoc is not checked, and is reported as passing.
    local envopts=(-e "HOME=${PRECHECKER_HOME}" -e "COMPOSER_HOME=${PRECHECKER_HOME}/composer" \
        -e "WORKSPACE=${PRECHECKER_CHECKDIR}" \
        -e "phpcmd=php -d memory_limit=-1" -e gitcmd=git -e LOCAL_CI_TESTS_RUNNING=1)
    local input
    for input in "${PRECHECKER_REQUIRED_INPUTS[@]}" "${PRECHECKER_OPTIONAL_INPUTS[@]}" githuboauthtoken; do
        if [[ -n "${!input}" ]]; then
            envopts+=(-e "${input}")
        fi
    done

    local attempt
    for attempt in 1 2; do
        docker exec -t -u www-data -w "${PRECHECKER_SITEROOT}" "${envopts[@]}" "${WEBSERVER}" \
            bash -e -c '
                validatorjar="/usr/local/node${NODE_VERSION}/lib/node_modules/vnu-jar/build/dist/vnu.jar"
                if [[ -s "${validatorjar}" ]]; then
                    export validator="${validatorjar}"
                fi
                exec bash -e "$1"
            ' _ "${PRECHECKER_CI_DIR}/remote_branch_checker/remote_branch_checker.sh"
        EXITCODE=$?
        # Git operation failures (128) are normally transient, retry once.
        if [[ "${EXITCODE}" -ne 128 ]] || [[ "${attempt}" -eq 2 ]]; then
            break
        fi
        echo "git operation failed (exit 128), retrying once in 30s"
        # The retry replaces the first attempt's output, so keep its errors in the log.
        docker exec "${WEBSERVER}" cat "${PRECHECKER_CHECKDIR}/work/errors.txt" 2> /dev/null || true
        sleep 30
    done

    prechecker_push_branch

    echo "============================================================================"
    echo ">>> stopsection <<<"
}

# Prechecker job type teardown, collect the artifacts (runs even if the job failed).
function prechecker_teardown() {
    mkdir -p "${WORKSPACE}/work"
    docker cp "${WEBSERVER}":"${PRECHECKER_CHECKDIR}/work/." "${WORKSPACE}/work" 2>/dev/null || true
}
