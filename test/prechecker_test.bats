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

setup() {
    load 'helpers/bats-support/load'
    load 'helpers/bats-assert/load'
    BASEDIR="${BATS_TEST_DIRNAME}/../runner/main"
    source "${BASEDIR}/modules/docker-php/docker-php.sh"
    source "${BASEDIR}/jobtypes/prechecker/prechecker.sh"
    verify_modules() { :; }
    verify_utilities() { command -v "$1" > /dev/null; }
    verify_env() {
        local name
        for name in "$@"; do [[ -v "${name}" ]] || return 1; done
    }
    exit_error() { echo "ERROR: $*"; exit 1; }
    print_warning() { echo "WARNING: $*"; }

    __CHECKED_MODULES=(env docker docker-logs docker-php docker-healthy docker-summary)
    UUID=test
    ENVIROPATH="${BATS_TEST_TMPDIR}/env"
    WEBSERVER=webserver-test
    WORKSPACE="${BATS_TEST_TMPDIR}/workspace"
    SHAREDDIR="${BATS_TEST_TMPDIR}/shared"
    LOCAL_CI_PATH="${BATS_TEST_TMPDIR}/local ci"
    mkdir -p "${WORKSPACE}" "${SHAREDDIR}" "${LOCAL_CI_PATH}/remote_branch_checker"
    touch "${LOCAL_CI_PATH}/composer.json"

    remote=https://example.invalid/moodle.git
    branch=MDL-12345
    integrateto=MOODLE_503_STABLE
    issue=MDL-12345
    filtering='' format='' rebasewarn='' rebaseerror='' maxcommitswarn='' maxcommitserror=''
    pushremote='' githuboauthtoken=''
    PRECHECKER_IMAGE='' PRECHECKER_REFERENCE_PATH='' NODE_VERSION=''
    DOCKER_PHP=moodlehq/moodle-php-apache:8.3
    DOCKER_PHP_MOUNTS=()
}

# Stub docker so that the "container" checkout is the given repository and PRECHECKER_HOME is a host directory.
prechecker_fake_container() {
    FAKE_CONTAINER_REPO="$1"
    PRECHECKER_HOME="${BATS_TEST_TMPDIR}/container-home"
    mkdir -p "${PRECHECKER_HOME}"
    docker() {
        if [[ "$1" == cp ]]; then
            cp "${2#*:}" "$3"
            return
        fi
        local args=("$@") i
        for i in "${!args[@]}"; do
            if [[ "${args[$i]}" == git ]]; then
                git -C "${FAKE_CONTAINER_REPO}" "${args[@]:$((i + 1))}"
                return
            fi
        done
        # docker exec <container> rm -f -- <file>
        if [[ "${args[*]}" == *" rm -f -- "* ]]; then
            rm -f -- "${args[-1]}"
        fi
    }
}

@test "required checker inputs must be nonempty" {
    local name
    for name in remote branch integrateto issue; do
        run bash -c '
            source "$1"
            source "$2"
            verify_modules() { :; }
            verify_utilities() { :; }
            UUID=x ENVIROPATH=x WEBSERVER=x WORKSPACE=x LOCAL_CI_PATH=x
            remote=x branch=x integrateto=x issue=x
            printf -v "$3" "%s" ""
            prechecker_check
        ' _ "${BASEDIR}/lib.sh" "${BASEDIR}/jobtypes/prechecker/prechecker.sh" "${name}"
        assert_failure
        assert_output --partial "${name} must be defined"
    done
}

@test "local_ci must contain the checker and either installed dependencies or composer.json" {
    run prechecker_check
    assert_success
    prechecker_config
    assert_equal "${PRECHECKER_INSTALL_DEPENDENCIES}" 1

    rm "${LOCAL_CI_PATH}/composer.json"
    run prechecker_check
    assert_failure
    assert_output --partial 'must contain composer.json'

    mkdir -p "${LOCAL_CI_PATH}/vendor/bin"
    touch "${LOCAL_CI_PATH}/vendor/bin/phpcs" "${LOCAL_CI_PATH}/vendor/autoload.php"
    run prechecker_check
    assert_success
    prechecker_config
    assert_equal "${PRECHECKER_INSTALL_DEPENDENCIES}" 0

    LOCAL_CI_PATH="${BATS_TEST_TMPDIR}"
    run prechecker_check
    assert_failure
    assert_output --partial 'valid moodle-local_ci checkout'
}

@test "inputs used in the pushed branch name and push command are validated" {
    local value
    for value in 'MDL-1 2' 'MDL-1;id' '../MDL-1' '-MDL-1'; do
        issue="${value}"
        run prechecker_check
        assert_failure
        assert_output --partial 'issue contains invalid characters'
    done
    issue=MDL-12345

    integrateto='main:refs/heads/x'
    run prechecker_check
    assert_failure
    assert_output --partial 'integrateto contains invalid characters'
    integrateto=MOODLE_503_STABLE

    pushremote='--upload-pack=touch /tmp/x'
    run prechecker_check
    assert_failure
    assert_output --partial 'pushremote must be a git remote'

    pushremote=git@git.in.moodle.com:integration/prechecker.git
    run prechecker_check
    assert_success
}

@test "configuration mounts local_ci and a valid reference read-only" {
    local reference="${BATS_TEST_TMPDIR}/reference repo"
    git init -q "${reference}"
    reference="$(cd "${reference}" && pwd -P)"
    PRECHECKER_REFERENCE_PATH="${reference}"
    PRECHECKER_IMAGE=example/php:8.4
    NODE_VERSION=22

    prechecker_config

    assert_equal "${DOCKER_PHP}" example/php:8.4
    assert_equal "${NODE_VERSION}" 22
    assert_equal "${DOCKER_PHP_MOUNTS[1]}" "${LOCAL_CI_PATH}:/var/www/html/local/ci:ro"
    assert_equal "${DOCKER_PHP_MOUNTS[3]}" "${reference}:/tmp/precheck-reference:ro"

    NETWORK=test PHPWORKINGDIR=/var/www/html APACHE_DOCUMENT_ROOT=/var/www/html
    COMPOSERCACHE="${BATS_TEST_TMPDIR}/composer"
    docker() { printf 'docker'; printf ' <%s>' "$@"; echo; }
    run docker-php_setup
    assert_success
    assert_output --partial "<${LOCAL_CI_PATH}:/var/www/html/local/ci:ro>"
    assert_output --partial "<${reference}:/tmp/precheck-reference:ro>"
    assert_output --partial '<example/php:8.4>'
}

@test "invalid reference falls back to normal cloning" {
    PRECHECKER_REFERENCE_PATH="${BATS_TEST_TMPDIR}/missing"
    prechecker_config
    assert_equal "${PRECHECKER_REFERENCE_PATH}" ''
    assert_equal "${#DOCKER_PHP_MOUNTS[@]}" 2
    assert_equal "${NODE_VERSION}" 24
    assert_equal "${PRECHECKER_MOODLE_REPOSITORY}" https://github.com/moodle/moodle.git
}

@test "setup falls back after reference clone failure and isolates missing dependencies" {
    git -C "${LOCAL_CI_PATH}" init -q
    PRECHECKER_REFERENCE_PATH="${BATS_TEST_TMPDIR}/reference"
    PRECHECKER_INSTALL_DEPENDENCIES=1
    docker() {
        printf 'docker' >> "${BATS_TEST_TMPDIR}/docker.log"
        printf ' <%s>' "$@" >> "${BATS_TEST_TMPDIR}/docker.log"
        echo >> "${BATS_TEST_TMPDIR}/docker.log"
        [[ " $* " != *' git clone '* ]]
    }

    run prechecker_setup
    assert_success
    assert_output --partial 'Reference clone failed; the checker will clone normally'
    grep -F -- '<--reference> </tmp/precheck-reference> <--dissociate>' "${BATS_TEST_TMPDIR}/docker.log"
    grep -F -- '<rm> <-rf> <--> </tmp/precheck-home/workspace>' "${BATS_TEST_TMPDIR}/docker.log"
    grep -F -- 'composer install --no-interaction --no-progress --prefer-dist' "${BATS_TEST_TMPDIR}/docker.log"
    # The list of local_ci files is not left in SHAREDDIR (it would be archived with the build).
    assert [ ! -e "${SHAREDDIR}/prechecker-local-ci-files" ]
}

@test "setup fails, and cleans up, if the local_ci dependencies can't be installed" {
    git -C "${LOCAL_CI_PATH}" init -q
    PRECHECKER_INSTALL_DEPENDENCIES=1
    docker() { [[ " $* " != *' composer install '* ]]; }

    run prechecker_setup
    assert_failure
    assert_output --partial 'Could not install the local_ci Composer dependencies'
    assert [ ! -e "${SHAREDDIR}/prechecker-local-ci-files" ]
}

@test "setup uses the mounted checker when its dependencies are installed" {
    PRECHECKER_INSTALL_DEPENDENCIES=0
    docker() { printf '%s\n' "$*" >> "${BATS_TEST_TMPDIR}/docker.log"; }

    prechecker_setup
    assert_equal "${PRECHECKER_CI_DIR}" /var/www/html/local/ci
    run grep -E 'git clone|composer' "${BATS_TEST_TMPDIR}/docker.log"
    assert_failure
}

@test "checker receives selected inputs without push credentials and preserves its exit code" {
    run bash -c '
        source "$1"
        source "$2"
        remote=origin branch=candidate integrateto=MOODLE_503_STABLE issue=MDL-12345
        filtering=false format=html rebasewarn="" rebaseerror="" maxcommitswarn="" maxcommitserror=""
        githuboauthtoken=secret-token pushremote=ssh://example.invalid/repo WEBSERVER=webserver-test
        docker() { printf "docker"; printf " <%s>" "$@"; echo; return 42; }
        prechecker_push_branch() { echo "push attempted"; }
        if prechecker_run; then :; fi
        exit "$EXITCODE"
    ' _ "${BASEDIR}/lib.sh" "${BASEDIR}/jobtypes/prechecker/prechecker.sh"
    assert_failure 42
    assert_output --partial '<-e> <integrateto>'
    assert_output --partial '<-e> <filtering>'
    assert_output --partial '<-e> <githuboauthtoken>'
    assert_output --partial '<-e> <phpcmd=php -d memory_limit=-1>'
    assert_output --partial 'push attempted'
    refute_output --partial '<-e> <pushremote>'
    refute_output --partial 'secret-token'
}

@test "checker retries git failures once but not other failures" {
    docker() {
        # Only count the checker runs (not the other docker calls, like printing errors.txt before the retry).
        [[ "$*" == *remote_branch_checker.sh* ]] || return 0
        echo call >> "${BATS_TEST_TMPDIR}/calls"
        return "${DOCKER_RESULT}"
    }
    sleep() { echo "sleep $*"; }
    prechecker_push_branch() { :; }

    DOCKER_RESULT=128
    if prechecker_run; then :; fi
    assert_equal "${EXITCODE}" 128
    assert_equal "$(wc -l < "${BATS_TEST_TMPDIR}/calls" | tr -d ' ')" 2

    : > "${BATS_TEST_TMPDIR}/calls"
    DOCKER_RESULT=1
    if prechecker_run; then :; fi
    assert_equal "${EXITCODE}" 1
    assert_equal "$(wc -l < "${BATS_TEST_TMPDIR}/calls" | tr -d ' ')" 1
}

@test "checker succeeds when the retry recovers" {
    docker() {
        if [[ ! -f "${BATS_TEST_TMPDIR}/retried" ]]; then
            touch "${BATS_TEST_TMPDIR}/retried"
            return 128
        fi
    }
    sleep() { :; }
    prechecker_push_branch() { :; }

    if prechecker_run; then :; fi
    assert_equal "${EXITCODE}" 0
}

@test "entrypoint allows prechecker without a checkout but keeps checkout validation for other jobs" {
    local fixture="${BATS_TEST_TMPDIR}/runner"
    mkdir -p "${fixture}/jobtypes/prechecker" "${fixture}/jobtypes/phpunit" "${fixture}/bin" "${WORKSPACE}/public"
    cp "${BASEDIR}/run.sh" "${fixture}/run.sh"
    touch "${fixture}/jobtypes/phpunit/phpunit.sh"
    echo 'prechecker_needs_codedir() { return 1; }' > "${fixture}/jobtypes/prechecker/prechecker.sh"
    cat > "${fixture}/lib.sh" <<'EOF'
verify_utilities() { :; }
trap_exit() { :; }
trap_ctrl_c() { :; }
exit_error() { echo "ERROR: $*"; exit 1; }
print_warning() { echo "WARNING: $*"; }
run() { echo "JOBTYPE=$1 CODEDIR=$CODEDIR PUBLICROOT=$PUBLICROOT APACHE_DOCUMENT_ROOT=$APACHE_DOCUMENT_ROOT"; EXITCODE=0; }
EOF
    printf '#!/usr/bin/env bash\necho test-uuid\n' > "${fixture}/bin/uuid"
    chmod +x "${fixture}/bin/uuid"

    run env -u COMPOSERINSTALL -u TESTTORUN -u APACHE_DOCUMENT_ROOT -u PUBLICROOT -u PHPWORKINGDIR -u CODEDIR \
        PATH="${fixture}/bin:${PATH}" WORKSPACE="${WORKSPACE}" JOBTYPE=prechecker \
        bash "${fixture}/run.sh"
    assert_success
    assert_output --partial "JOBTYPE=prechecker CODEDIR=${WORKSPACE} PUBLICROOT= APACHE_DOCUMENT_ROOT=/var/www/html"

    run env -u COMPOSERINSTALL -u TESTTORUN -u APACHE_DOCUMENT_ROOT -u PUBLICROOT -u PHPWORKINGDIR \
        PATH="${fixture}/bin:${PATH}" WORKSPACE="${WORKSPACE}" JOBTYPE=prechecker \
        CODEDIR="${BATS_TEST_TMPDIR}/missing" bash "${fixture}/run.sh"
    assert_success
    assert_output --partial "CODEDIR=${BATS_TEST_TMPDIR}/missing"

    run env -u COMPOSERINSTALL -u TESTTORUN -u APACHE_DOCUMENT_ROOT -u PUBLICROOT -u PHPWORKINGDIR \
        PATH="${fixture}/bin:${PATH}" WORKSPACE="${WORKSPACE}" JOBTYPE=phpunit \
        CODEDIR="${BATS_TEST_TMPDIR}/missing" bash "${fixture}/run.sh"
    assert_failure
    assert_output --partial 'CODEDIR directory does not exist'

    mkdir -p "${WORKSPACE}/moodle/public"
    run env -u COMPOSERINSTALL -u TESTTORUN -u APACHE_DOCUMENT_ROOT -u PUBLICROOT -u PHPWORKINGDIR -u CODEDIR \
        PATH="${fixture}/bin:${PATH}" WORKSPACE="${WORKSPACE}" JOBTYPE=phpunit bash "${fixture}/run.sh"
    assert_success
    assert_output --partial "JOBTYPE=phpunit CODEDIR=${WORKSPACE}/moodle PUBLICROOT=public/ APACHE_DOCUMENT_ROOT=/var/www/html/public"

    run env -u COMPOSERINSTALL -u JOBTYPE -u APACHE_DOCUMENT_ROOT -u PUBLICROOT -u PHPWORKINGDIR -u CODEDIR \
        PATH="${fixture}/bin:${PATH}" WORKSPACE="${WORKSPACE}" TESTTORUN=prechecker bash "${fixture}/run.sh"
    assert_success
    assert_output --partial 'TESTTORUN variable is deprecated'
    assert_output --partial "JOBTYPE=prechecker CODEDIR=${WORKSPACE} PUBLICROOT="
}

@test "host-side push publishes the merged commit under the expected branch name" {
    local repo="${BATS_TEST_TMPDIR}/candidate"
    local target="${BATS_TEST_TMPDIR}/target.git"
    git init -q "${repo}"
    git -C "${repo}" config user.name Tester
    git -C "${repo}" config user.email test@example.invalid
    git -C "${repo}" commit -q --allow-empty -m base
    local base
    base="$(git -C "${repo}" rev-parse --short=16 HEAD)"
    git -C "${repo}" checkout -qb candidate
    git -C "${repo}" commit -q --allow-empty -m candidate
    local candidate
    candidate="$(git -C "${repo}" rev-parse --short=16 HEAD)"
    git -C "${repo}" checkout -qb "${integrateto}_precheck" "${base}"
    git -C "${repo}" fetch -q . candidate
    git -C "${repo}" merge -q --no-ff FETCH_HEAD -m merge
    git init -q --bare "${target}"
    pushremote="${target}"
    prechecker_fake_container "${repo}"

    run prechecker_push_branch
    assert_success
    refute_output --partial 'Could not push'
    assert_equal "$(git --git-dir="${target}" rev-parse "refs/heads/${issue}-${integrateto}-${base}-${candidate}")" \
        "$(git -C "${repo}" rev-parse HEAD)"
    # The bundle is removed from the container afterwards.
    assert [ ! -e "${PRECHECKER_HOME}/precheck.bundle" ]
}

@test "host-side push ignores hooks and config planted in the checked repository" {
    local repo="${BATS_TEST_TMPDIR}/candidate"
    local target="${BATS_TEST_TMPDIR}/target.git"
    local marker="${BATS_TEST_TMPDIR}/pwned"
    git init -q "${repo}"
    git -C "${repo}" config user.name Tester
    git -C "${repo}" config user.email test@example.invalid
    git -C "${repo}" commit -q --allow-empty -m base
    local base
    base="$(git -C "${repo}" rev-parse HEAD)"
    git -C "${repo}" checkout -qb candidate
    git -C "${repo}" commit -q --allow-empty -m candidate
    git -C "${repo}" checkout -qb "${integrateto}_precheck" "${base}"
    git -C "${repo}" fetch -q . candidate
    git -C "${repo}" merge -q --no-ff FETCH_HEAD -m merge
    git init -q --bare "${target}"
    pushremote="${target}"

    # What a malicious candidate could leave behind in the container's repository.
    local hook
    mkdir -p "${repo}/.git/evil-hooks"
    for hook in "${repo}/.git/hooks/pre-push" "${repo}/.git/evil-hooks/pre-push"; do
        printf '#!/bin/sh\ntouch "%s"\n' "${marker}" > "${hook}"
        chmod +x "${hook}"
    done
    git -C "${repo}" config core.hooksPath "${repo}/.git/evil-hooks"
    prechecker_fake_container "${repo}"

    run prechecker_push_branch
    assert_success
    refute_output --partial 'Could not push'
    assert [ ! -e "${marker}" ]
}

@test "push is skipped if the candidate was not merged" {
    pushremote=ssh://example.invalid/repo
    docker() { return 1; }
    run prechecker_push_branch
    assert_success
    assert_output --partial 'The branch was not merged, not pushing'
}

@test "teardown copies checker artifacts without failing when unavailable" {
    docker() { printf 'docker'; printf ' <%s>' "$@"; echo; return 1; }
    run prechecker_teardown
    assert_success
    assert [ -d "${WORKSPACE}/work" ]
    assert_output --partial "<webserver-test:/tmp/precheck-home/workspace/work/.>"
    assert_output --partial "<${WORKSPACE}/work>"
}
