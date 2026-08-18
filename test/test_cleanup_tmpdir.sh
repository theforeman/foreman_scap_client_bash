#!/usr/bin/env bash

set -eo pipefail

# Colors for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m' # No Color

# Test counters
TESTS_PASSED=0
TESTS_FAILED=0
TOTAL_TESTS=0

# Get the directory of this script
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(dirname "$SCRIPT_DIR")"

# Path to the binary
BINARY="$PROJECT_ROOT/bin/foreman_scap_client"

# Function to print test results
print_test_result() {
    local test_name="$1"
    local expected="$2"
    local actual="$3"
    local result="$4"

    TOTAL_TESTS=$((TOTAL_TESTS + 1))

    if [ "$result" = "PASS" ]; then
        echo -e "${GREEN}✓ PASS${NC}: $test_name"
        TESTS_PASSED=$((TESTS_PASSED + 1))
    else
        echo -e "${RED}✗ FAIL${NC}: $test_name"
        echo -e "  Expected: ${YELLOW}$expected${NC}"
        echo -e "  Actual:   ${YELLOW}$actual${NC}"
        TESTS_FAILED=$((TESTS_FAILED + 1))
    fi
}

echo "=== Testing foreman_scap_client temporary dir cleanup ==="
echo

# Create a temporary file with functions only (exclude main entry)
TEMP_FUNCTIONS=$(mktemp)
limit=$(grep -n "# MAIN ENTRY" "$BINARY" | cut -d: -f1)
if [ -z "$limit" ]; then
    echo -e "${RED}Error:${NC} '# MAIN ENTRY' pattern not found in $BINARY. Cannot extract functions."
    exit 1
fi
head -n "$limit" "$BINARY" > "$TEMP_FUNCTIONS"

echo "Sourcing functions from binary..."
# shellcheck source=/dev/null
source "$TEMP_FUNCTIONS"
rm -f "$TEMP_FUNCTIONS"

# TRACKER records the TMP_DIR created inside run_in_tmpdir so the parent shell
# can inspect it after run_in_tmpdir exits (it runs in a subshell because the
# scan/bzip/upload failure paths call `exit`).
TRACKER=$(mktemp)

# Override the heavy steps with mocks driven by SCAN_FAIL/BZIP_FAIL/UPLOAD_FAIL.
# This exercises the real run_in_tmpdir + cleanup_tmpdir + EXIT trap logic
# without running oscap/bzip2/curl.
scan() {
    echo "$TMP_DIR" > "$TRACKER"
    if [ "${SCAN_FAIL:-0}" = "1" ]; then
        echo "Scan failed"
        exit 2
    fi
    : > "$(results_path)"
}

bzip() {
    if [ "${BZIP_FAIL:-0}" = "1" ]; then
        echo "bzip failed"
        exit 2
    fi
    : > "$(results_bzip_path)"
}

upload() {
    if [ "${UPLOAD_FAIL:-0}" = "1" ]; then
        echo "Upload failed"
        exit 4
    fi
    echo "Report uploaded"
}

# Runs run_in_tmpdir in a subshell with the given failure flags and skip-upload
# argument, then echoes the TMP_DIR that was created.
# Params: scan_fail bzip_fail upload_fail skip_upload_arg
run_case() {
    : > "$TRACKER"
    SCAN_FAIL="$1" BZIP_FAIL="$2" UPLOAD_FAIL="$3" \
        bash_run_in_tmpdir "$4"
    cat "$TRACKER"
}

# Wrapper so `set -e` in this script does not abort when run_in_tmpdir exits
# with a non-zero status from a simulated failure.
bash_run_in_tmpdir() {
    ( run_in_tmpdir "$1" ) >/dev/null 2>&1 || true
}

assert_removed() {
    local test_name="$1"
    local dir="$2"
    if [ -n "$dir" ] && [ ! -d "$dir" ]; then
        print_test_result "$test_name" "temp dir removed" "temp dir removed" "PASS"
    else
        print_test_result "$test_name" "temp dir removed" "temp dir still exists: $dir" "FAIL"
    fi
}

assert_preserved() {
    local test_name="$1"
    local dir="$2"
    if [ -n "$dir" ] && [ -d "$dir" ]; then
        print_test_result "$test_name" "temp dir preserved" "temp dir preserved" "PASS"
        rm -rf -- "$dir"
    else
        print_test_result "$test_name" "temp dir preserved" "temp dir missing: $dir" "FAIL"
    fi
}

echo "Testing scan failure..."
dir=$(run_case 1 0 0 "false")
assert_removed "Scan failure removes temp dir" "$dir"

echo
echo "Testing bzip failure..."
dir=$(run_case 0 1 0 "false")
assert_removed "Bzip failure removes temp dir" "$dir"

echo
echo "Testing upload failure..."
dir=$(run_case 0 0 1 "false")
assert_removed "Upload failure removes temp dir" "$dir"

echo
echo "Testing successful scan+upload..."
dir=$(run_case 0 0 0 "false")
assert_removed "Successful upload removes temp dir" "$dir"

echo
echo "Testing --skip-upload preserves results..."
dir=$(run_case 0 0 0 "true")
assert_preserved "Skip-upload preserves temp dir" "$dir"

echo
echo "Testing scan failure still cleans up with --skip-upload..."
dir=$(run_case 1 0 0 "true")
assert_removed "Scan failure removes temp dir even with --skip-upload" "$dir"

rm -f "$TRACKER"

echo
echo "=== Test Summary ==="
echo -e "Total tests: $TOTAL_TESTS"
echo -e "${GREEN}Passed: $TESTS_PASSED${NC}"
echo -e "${RED}Failed: $TESTS_FAILED${NC}"

if [ $TESTS_FAILED -eq 0 ]; then
    echo -e "\n${GREEN}All tests passed! ✓${NC}"
    exit 0
else
    echo -e "\n${RED}Some tests failed! ✗${NC}"
    exit 1
fi
