#!/usr/bin/env bash
# Run the full Zig test suite and generate a precise progress table.
set -e

cd /workspace/github__bpavuk__numen/zig

echo "=== Running full test suite ==="
echo ""

# Run tests and capture output
OUTPUT=$(zig build test 2>&1 || true)

# Extract corpus results
declare -A RESULTS
TOTAL_PASSED=0
TOTAL_TESTS=0

while IFS= read -r line; do
    if [[ "$line" =~ ^([a-z-]+)\.corpus:\ ([0-9]+)/([0-9]+)\ passed ]]; then
        name="${BASH_REMATCH[1]}"
        passed="${BASH_REMATCH[2]}"
        total="${BASH_REMATCH[3]}"
        RESULTS["$name"]="$passed/$total"
        TOTAL_PASSED=$((TOTAL_PASSED + passed))
        TOTAL_TESTS=$((TOTAL_TESTS + total))
    fi
done <<< "$OUTPUT"

# Unit test results
if [[ "$OUTPUT" =~ ([0-9]+)/([0-9]+)\ tests\ passed ]]; then
    UNIT_PASSED="${BASH_REMATCH[1]}"
    UNIT_TOTAL="${BASH_REMATCH[2]}"
else
    UNIT_PASSED="?"
    UNIT_TOTAL="?"
fi

# Check for leaks and failures
if [[ "$OUTPUT" =~ "leaked" ]]; then
    LEAK_STATUS="⚠ LEAKS"
else
    LEAK_STATUS="✓ no leaks"
fi

if [[ "$OUTPUT" =~ "signal" ]]; then
    CRASH_STATUS="💥 CRASH"
else
    CRASH_STATUS="✓ no crashes"
fi

echo "=== Progress Table ==="
echo ""
printf "%-20s %10s %8s %8s\n" "Corpus" "Passing" "Total" "%"
printf "%s\n" "------------------------------------------------------------"

for name in arithmetic compare logic functions units datetime duration ambiguity errors fault-tolerance nlp prime strings; do
    if [[ -n "${RESULTS[$name]:-}" ]]; then
        IFS='/' read -r passed total <<< "${RESULTS[$name]}"
        pct=$(awk "BEGIN {printf \"%.1f\", ($passed/$total)*100}")
        printf "%-20s %10s %8s %7.1f%%\n" "$name" "$passed" "$total" "$pct"
    else
        printf "%-20s %10s %8s %7s\n" "$name" "—" "—" "not run"
    fi
done

printf "%s\n" "------------------------------------------------------------"
overall_pct=$(awk "BEGIN {printf \"%.1f\", ($TOTAL_PASSED/$TOTAL_TESTS)*100}")
printf "%-20s %10s %8s %7.1f%%\n" "TOTAL" "$TOTAL_PASSED" "$TOTAL_TESTS" "$overall_pct"
echo ""
echo "Unit tests: $UNIT_PASSED/$UNIT_TOTAL passed"
echo "Memory: $LEAK_STATUS"
echo "Crashes: $CRASH_STATUS"
echo ""
