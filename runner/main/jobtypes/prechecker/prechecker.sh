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
# Runs local_ci's remote_branch_checker.sh against a remote branch, inside a container built
# from the moodlehq/prechecker image. CODEDIR is the CI site (a Moodle checkout whose database
# is installed on the fly), and the local_ci, local_codechecker and local_moodlecheck checkouts are
# bind mounted (read-only) into the site as local/ci, local/codechecker and local/moodlecheck
# (local_ci depends on local_moodlecheck, so the site cannot be installed without it).

# Directory, within the PHP container, where the CI site lives.
PRECHECKER_SITEROOT=/var/www/html

# Optional "compare base": a second checkout (COMPAREBASE_CODEDIR), running in its own PHP container
# (COMPAREBASE_PHP_VERSION or COMPAREBASE_IMAGE), is installed first, then the CI site (CODEDIR, with its own PHP
# version) upgrades the same database and moodledata. This allows upgrading from any version to any version,
# regardless of their minimum PHP versions. The installed base is cached, the upgrade always runs.

# Directory, within the PHP container, used as dataroot (see config.template.php).
PRECHECKER_DATAROOT=/var/www/moodledata

# Home of the user running the checker (the default one isn't writable, and git needs it for its config).
PRECHECKER_HOME=/tmp/precheck-home

# Directory, within the PHP container, where the branch being checked is cloned (WORKSPACE for the checker).
# The checker removes and clones it, so it's created by the checker itself inside the writable home.
PRECHECKER_CHECKDIR="${PRECHECKER_HOME}/workspace"

# Inputs of remote_branch_checker.sh that must be set.
PRECHECKER_REQUIRED_INPUTS=(remote branch integrateto issue)

# Inputs of remote_branch_checker.sh that are optional.
PRECHECKER_OPTIONAL_INPUTS=(
    filtering format rebasewarn rebaseerror maxcommitswarn maxcommitserror pushremote
)

# Prechecker needed variables to go to the env file.
# Note that githuboauthtoken is deliberately not here: it is secret, so it is only passed (by name) to the checker.
function prechecker_to_env_file() {
    local env=(
        DBTYPE
        DBTAG
        DBHOST
        DBNAME
        DBUSER
        DBPASS
        DBCOLLATION
        DBREPLICAS
        DBHOST_DBREPLICA
    )
    echo "${env[@]}"
}

# Prechecker information to be added to the summary.
function prechecker_to_summary() {
    echo "== Moodle branch (CI site, from version.php): ${MOODLE_BRANCH}"
    echo "== Image: ${DOCKER_PHP}"
    echo "== DBTYPE: ${DBTYPE}"
    echo "== Local CI path: ${LOCAL_CI_PATH}"
    echo "== Local codechecker path: ${LOCAL_CODECHECKER_PATH}"
    echo "== Local moodlecheck path: ${LOCAL_MOODLECHECK_PATH}"
    echo "== remote: ${remote}"
    echo "== branch: ${branch}"
    echo "== integrateto: ${integrateto}"
    echo "== issue: ${issue}"
    if [[ -n "${COMPAREBASE_CODEDIR}" ]]; then
        echo "== Compare base path: ${COMPAREBASE_CODEDIR}"
        echo "== Compare base image: ${COMPAREBASE_IMAGE}"
    fi
}

# This job type defines the following env variables
function prechecker_env() {
    env=(
        PRECHECKER_IMAGE
        LOCAL_CODECHECKER_PATH
        LOCAL_MOODLECHECK_PATH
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
        COMPAREBASE_CODEDIR
        COMPAREBASE_PHP_VERSION
        COMPAREBASE_IMAGE
        COMPAREBASE_WEBSERVER
        EXITCODE
    )
    echo "${env[@]}"
}

# Prechecker needed modules. Note that the order is important.
function prechecker_modules() {
    local modules=(
        env
        moodle-branch
        docker
        docker-logs
        git
        docker-database
        docker-php
        moodle-config
        docker-healthy
        docker-summary
    )
    echo "${modules[@]}"
}

# Prechecker job type checks.
function prechecker_check() {
    # Check all module dependencies.
    verify_modules $(prechecker_modules)

    # These env variables must be set for the job to work.
    verify_env UUID ENVIROPATH WEBSERVER CODEDIR WORKSPACE LOCAL_CI_PATH LOCAL_CODECHECKER_PATH LOCAL_MOODLECHECK_PATH

    local input
    for input in "${PRECHECKER_REQUIRED_INPUTS[@]}"; do
        if [[ -z "${!input}" ]]; then
            exit_error "${input} must be defined (required inputs: ${PRECHECKER_REQUIRED_INPUTS[*]})."
        fi
    done

    if [[ -z "${LOCAL_CI_PATH}" ]] || [[ ! -d "${LOCAL_CI_PATH}/remote_branch_checker" ]]; then
        exit_error "LOCAL_CI_PATH must be defined and point to a valid moodle-local_ci checkout"
    fi
    if [[ -z "${LOCAL_CODECHECKER_PATH}" ]] || [[ ! -f "${LOCAL_CODECHECKER_PATH}/version.php" ]]; then
        exit_error "LOCAL_CODECHECKER_PATH must be defined and point to a valid moodle-local_codechecker checkout"
    fi
    if [[ -z "${LOCAL_MOODLECHECK_PATH}" ]] || [[ ! -f "${LOCAL_MOODLECHECK_PATH}/version.php" ]]; then
        exit_error "LOCAL_MOODLECHECK_PATH must be defined and point to a valid moodle-local_moodlecheck checkout"
    fi
    if [[ -n "${COMPAREBASE_CODEDIR}" ]] && { [[ ! -d "${COMPAREBASE_CODEDIR}" ]] || [[ "${DBTYPE:-mariadb}" != "mariadb" ]]; }; then
        exit_error "COMPAREBASE_CODEDIR must point to a Moodle checkout (and the database must be mariadb)"
    fi

    # The CI site uses MariaDB. This is set here, and not in _config, because the docker-database
    # module config (which needs DBTYPE) runs before the job config.
    DBTYPE="${DBTYPE:-mariadb}"
}

# Prechecker job type config.
function prechecker_config() {
    # Apply some defaults.
    PRECHECKER_IMAGE="${PRECHECKER_IMAGE:-moodlehq/prechecker}"
    DOCKER_PHP="${PRECHECKER_IMAGE}"
    EXITCODE=0

    # Resolve to absolute paths, as required by docker bind mounts.
    LOCAL_CI_PATH="$(cd "${LOCAL_CI_PATH}" && pwd)"
    LOCAL_CODECHECKER_PATH="$(cd "${LOCAL_CODECHECKER_PATH}" && pwd)"
    LOCAL_MOODLECHECK_PATH="$(cd "${LOCAL_MOODLECHECK_PATH}" && pwd)"

    # Bind mount local_ci and local_codechecker in place, within the CI site.
    DOCKER_PHP_MOUNTS+=(
        -v "${LOCAL_CI_PATH}:${PRECHECKER_SITEROOT}/local/ci:ro"
        -v "${LOCAL_CODECHECKER_PATH}:${PRECHECKER_SITEROOT}/local/codechecker:ro"
        -v "${LOCAL_MOODLECHECK_PATH}:${PRECHECKER_SITEROOT}/local/moodlecheck:ro"
    )

    if [[ -n "${COMPAREBASE_CODEDIR}" ]]; then
        COMPAREBASE_CODEDIR="$(cd "${COMPAREBASE_CODEDIR}" && pwd)"
        COMPAREBASE_IMAGE="${COMPAREBASE_IMAGE:-moodlehq/moodle-php-apache:${COMPAREBASE_PHP_VERSION:-8.3}}"
        COMPAREBASE_WEBSERVER="basewebserver${UUID}"

        # Both PHP containers share the same moodledata.
        mkdir -p "${SHAREDDIR}/moodledata"
        DOCKER_PHP_MOUNTS+=(-v "${SHAREDDIR}/moodledata:${PRECHECKER_DATAROOT}")
    fi
}

# Prechecker job type setup.
function prechecker_setup() {
    echo
    echo ">>> startsection Initialising Prechecker environment at $(date) <<<"
    echo "============================================================================"

    # The summary module requires moodle-core-copy, which isn't used here, so print our own.
    prechecker_to_summary

    if [[ -n "${COMPAREBASE_CODEDIR}" ]]; then
        prechecker_start_base_container
        prechecker_copy_site "${COMPAREBASE_WEBSERVER}" "${COMPAREBASE_CODEDIR}"
        prechecker_install_database "${COMPAREBASE_WEBSERVER}" "${COMPAREBASE_CODEDIR}"
        prechecker_copy_site "${WEBSERVER}" "${CODEDIR}"
        prechecker_upgrade_database
    else
        prechecker_copy_site "${WEBSERVER}" "${CODEDIR}"
        prechecker_install_database "${WEBSERVER}" "${CODEDIR}" "${LOCAL_CI_PATH}" "${LOCAL_CODECHECKER_PATH}" "${LOCAL_MOODLECHECK_PATH}"
    fi

    echo "== Configuring git."
    docker exec "${WEBSERVER}" install -d -o www-data -g www-data "${PRECHECKER_HOME}"
    docker exec -u www-data -e HOME="${PRECHECKER_HOME}" "${WEBSERVER}" bash -c \
        'git config --global --add safe.directory "*" && git config --global user.email precheck@moodle.invalid && git config --global user.name precheck'

    echo "============================================================================"
    echo ">>> stopsection <<<"
}

# Start the PHP container of the compare base (same network, env and shared moodledata as the main one).
function prechecker_start_base_container() {
    echo "== Starting the compare base web server (${COMPAREBASE_IMAGE})."
    docker run \
        --network "${NETWORK}" \
        --name "${COMPAREBASE_WEBSERVER}" \
        --detach \
        --env-file "${ENVIROPATH}" \
        --workdir="${PHPWORKINGDIR}" \
        -e "APACHE_DOCUMENT_ROOT=${APACHE_DOCUMENT_ROOT}" \
        -v "${COMPOSERCACHE}:/var/www/.composer:rw" \
        -v "${SHAREDDIR}":/shared \
        -v "${BASEDIR}/modules/docker-php/entrypoint":/docker-entrypoint.d \
        -v "${SHAREDDIR}/moodledata:${PRECHECKER_DATAROOT}" \
        "${COMPAREBASE_IMAGE}"
    docker exec "${COMPAREBASE_WEBSERVER}" chmod -R go+rw /var/www/.composer
}

# Copy a Moodle checkout (and the configuration) in place in a container, skipping the bind mounted plugins
# (docker cp cannot write to read-only mounts).
function prechecker_copy_site() {
    local container="$1"
    local sourcedir="$2"

    echo "== Copying ${sourcedir} in place (${container})."
    tar -C "${sourcedir}" --exclude=./.git --exclude=./local/ci --exclude=./local/codechecker --exclude=./local/moodlecheck --no-xattrs -cf - . |
        docker exec -i "${container}" tar -xf - -C "${PRECHECKER_SITEROOT}" --no-same-owner
    docker exec "${container}" find "${PRECHECKER_SITEROOT}" \
        \( -path "${PRECHECKER_SITEROOT}/local/ci" -o -path "${PRECHECKER_SITEROOT}/local/codechecker" \
        -o -path "${PRECHECKER_SITEROOT}/local/moodlecheck" \) -prune \
        -o -exec chown www-data:www-data {} +

    docker cp "${BASEDIR}/modules/docker-php/config.template.php" "${container}":"${PRECHECKER_SITEROOT}/config.php"
    docker exec "${container}" chown www-data:www-data "${PRECHECKER_SITEROOT}/config.php"
}

# Upgrade the database installed by the compare base to the version of the CI site.
function prechecker_upgrade_database() {
    echo "== Upgrading the database from the compare base to the CI site."
    docker exec -u www-data -w "${PRECHECKER_SITEROOT}" "${WEBSERVER}" php admin/cli/upgrade.php --non-interactive ||
        exit_error "The upgrade from the compare base failed"
}

# Key identifying an installed site (database and moodledata): the commit of each of the given directories, the PHP image and the database engine
# (falls back to a hash of the version.php files for checkouts that aren't git repositories).
function prechecker_database_key() {
    local container="$1"
    shift
    local dir
    local id="$(docker inspect -f '{{.Config.Image}}' "${container}")"
    for dir in "$@"; do
        id+="$(git -C "${dir}" rev-parse HEAD 2> /dev/null || cat "${dir}/version.php" "${dir}/public/version.php" 2> /dev/null)"
    done
    echo "$(git -C "$1" rev-parse HEAD 2> /dev/null || echo nogit)-$(echo "${id}${DBTYPE}${DBTAG}" | sha1sum | cut -c1-12)"
}

# Install a site database in the given container, restoring it from the cache when the same one was installed before.
# The directories are the ones that identify the site (the first is the Moodle checkout).
function prechecker_install_database() {
    local container="$1"
    shift
    local cachedir="${CACHEDIR}/prechecker"
    local cachefile="${cachedir}/${DBTYPE}-$(prechecker_database_key "${container}" "$@").sql.gz"
    local datafile="${cachefile%.sql.gz}.moodledata.tar.gz"
    mkdir -p "${cachedir}"

    if [[ -s "${cachefile}" ]] && [[ -s "${datafile}" ]]; then
        echo "== Restoring the site database and moodledata from ${cachefile%.sql.gz}."
        if gunzip -c "${cachefile}" |
            docker exec -i "${DBHOST}" mariadb -u"${DBUSER}" -p"${DBPASS}" "${DBNAME}" &&
            docker exec -u root "${container}" find "${PRECHECKER_DATAROOT}" -mindepth 1 -delete &&
            gunzip -c "${datafile}" |
            docker exec -i -u root "${container}" tar -xf - -C "${PRECHECKER_DATAROOT}" --no-same-owner &&
            docker exec -u root "${container}" chown -R www-data:www-data "${PRECHECKER_DATAROOT}"; then
            return
        fi
        echo "== Restore failed, installing the database instead."
        rm -f "${cachefile}" "${datafile}"
        docker exec -u root "${container}" find "${PRECHECKER_DATAROOT}" -mindepth 1 -delete
        docker exec "${DBHOST}" mariadb -uroot -p"${DBPASS}" \
            -e "DROP DATABASE ${DBNAME}; CREATE DATABASE ${DBNAME} CHARACTER SET utf8mb4 COLLATE ${DBCOLLATION};"
    fi

    echo "== Installing the CI site database."
    docker exec -u www-data -w "${PRECHECKER_SITEROOT}" "${container}" \
        php admin/cli/install_database.php --agree-license --fullname=ci --shortname=ci \
        --adminpass='Pc-test-1234!' --adminemail=ci@example.invalid

    # Cache it (via a temporary file, so concurrent runs never see a partial one).
    echo "== Caching the CI site database and moodledata in ${cachefile%.sql.gz}."
    if docker exec "${DBHOST}" mariadb-dump -uroot -p"${DBPASS}" --single-transaction "${DBNAME}" |
        gzip > "${cachefile}.$$.tmp" &&
        docker exec -u root "${container}" tar -C "${PRECHECKER_DATAROOT}" -cf - . |
        gzip > "${datafile}.$$.tmp"; then
        mv "${cachefile}.$$.tmp" "${cachefile}"
        mv "${datafile}.$$.tmp" "${datafile}"
    else
        rm -f "${cachefile}.$$.tmp" "${datafile}.$$.tmp"
        print_warning "Could not cache the database."
    fi
}

# Prechecker job type run.
function prechecker_run() {
    echo
    echo ">>> startsection Starting Prechecker run at $(date) <<<"
    echo "============================================================================"

    # Variables are passed by name (-e VAR) so secrets (githuboauthtoken) don't show in the logs.
    local envopts=(-e "HOME=${PRECHECKER_HOME}" -e "WORKSPACE=${PRECHECKER_CHECKDIR}" -e phpcmd=php -e gitcmd=git)
    local input
    for input in "${PRECHECKER_REQUIRED_INPUTS[@]}" "${PRECHECKER_OPTIONAL_INPUTS[@]}" githuboauthtoken; do
        if [[ -n "${!input}" ]]; then
            envopts+=(-e "${input}")
        fi
    done

    local attempt
    for attempt in 1 2; do
        docker exec -t -u www-data -w "${PRECHECKER_SITEROOT}" "${envopts[@]}" "${WEBSERVER}" \
            bash -e "${PRECHECKER_SITEROOT}/local/ci/remote_branch_checker/remote_branch_checker.sh"
        EXITCODE=$?
        # Git operation failures (128) are normally transient, retry once.
        if [[ "${EXITCODE}" -ne 128 ]] || [[ "${attempt}" -eq 2 ]]; then
            break
        fi
        echo "git operation failed (exit 128), retrying once in 30s"
        sleep 30
    done

    echo "============================================================================"
    echo ">>> stopsection <<<"
}

# Prechecker job type teardown, collect the artifacts (runs even if the job failed).
function prechecker_teardown() {
    mkdir -p "${WORKSPACE}/work"
    docker cp "${WEBSERVER}":"${PRECHECKER_CHECKDIR}/work/." "${WORKSPACE}/work" 2>/dev/null || true
}
