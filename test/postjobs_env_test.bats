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
    BASEDIR="${BATS_TEST_DIRNAME}/../runner/main"
    source "${BASEDIR}/lib.sh"
    source "${BASEDIR}/jobtypes/postjobs/postjobs.sh"
    source "${BASEDIR}/modules/env/env.sh"
    JOBTYPE=postjobs
    BUILD_ID=42
    BUILD_NUMBER=42
    GIT_BRANCH=main
    CODEDIR="${BATS_TEST_TMPDIR}"
    ENVIROPATH="${BATS_TEST_TMPDIR}/container.env"
    unset phpcmd
}

@test "savepoints check exports its PHP command when run alone" {
    SCRIPTS=check_upgrade_savepoints
    postjobs_config
    env_setup

    grep -Fx 'phpcmd=php' "${ENVIROPATH}"
}

@test "versions check exports its PHP command when run alone" {
    SCRIPTS=versions_check_set
    postjobs_config
    env_setup

    grep -Fx 'phpcmd=php' "${ENVIROPATH}"
}
