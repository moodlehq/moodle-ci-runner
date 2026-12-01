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
    source "${BATS_TEST_DIRNAME}/../runner/main/jobtypes/jest/jest.sh"
    NODESERVER=nodeserver-test
    CODEDIR=/moodle
    JOBTYPE=jest
    BUILD_ID=1
    SHAREDDIR=/shared
    UUID=test
    GIT_COMMIT=test
    MOODLE_BRANCH=main
    NODE_VERSION=22
}

@test "Jest setup installs dependencies without allocating a TTY" {
    docker() { printf 'docker'; printf ' <%s>' "$@"; echo; }

    run jest_setup
    assert_success
    assert_output --partial 'docker <exec> <nodeserver-test> <npm> <install>'
}

@test "Jest run without a filter does not allocate a TTY" {
    JEST_FILTER=''
    docker() { printf 'docker'; printf ' <%s>' "$@"; echo; }

    run jest_run
    assert_success
    assert_output --partial 'docker <exec> <nodeserver-test> <npm> <test>'
}

@test "Jest run does not allocate a TTY and preserves the filter and exit code" {
    run bash -c '
        source "$1"
        NODESERVER=nodeserver-test
        JEST_FILTER="filter with spaces"
        docker() { printf "docker"; printf " <%s>" "$@"; echo; return 42; }
        jest_run
        exit "$EXITCODE"
    ' _ "${BATS_TEST_DIRNAME}/../runner/main/jobtypes/jest/jest.sh"
    assert_failure 42
    assert_output --partial 'docker <exec> <nodeserver-test> <npm> <test> <--> <--passWithNoTests> <filter with spaces>'
}
