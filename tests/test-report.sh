#!/bin/bash
# Report gate checks caller-selected files against an explicit candidate.
set -euo pipefail
gate=$(cd "$(dirname "$0")/../bin" && pwd -P)/corral-report
fixture=$(mktemp -d "${TMPDIR:-/tmp}/report-fixture.XXXXXX")
echo "Fixture: $fixture"
export HOME="$fixture/home" GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL="$fixture/home/gitconfig"
mkdir -p "$HOME" "$fixture/repo"
cd "$fixture/repo"
git init -q --template=
git config --local user.name ReportFixture
git config --local user.email report@example.invalid
git commit -qm base --allow-empty
base=$(git rev-parse HEAD)
git commit -qm candidate --allow-empty
candidate=$(git rev-parse HEAD)
good="$fixture/implementer.md"
cat > "$good" <<MD
candidate=$candidate verdict=PASS
base=$base

## What changed
Only gate scripts.

## How it is proven
Fixture command: exit=0.

## Remaining risk
No real App evidence.
MD

expect() {
    local verdict=$1 name=$2 rc=0
    shift 2
    "$gate" "$@" > "$fixture/$name.log" 2>&1 || rc=$?
    cat "$fixture/$name.log"
    if [[ $verdict == PASS ]]; then
        [[ $rc == 0 ]] || { echo "$name: expected PASS, exit=$rc" >&2; exit 1; }
    else
        [[ $rc == 1 ]] || { echo "$name: expected BLOCK, exit=$rc" >&2; exit 1; }
    fi
    grep -q "^${verdict} report" "$fixture/$name.log"
}

expect PASS valid "$base" "$candidate" "$good"
other="$fixture/verifier.md"
cp "$good" "$other"
printf '\nPASS\n' >> "$other" # Legacy footer is optional, not a second verdict field.
expect PASS multiple "$base" "$candidate" "$good" "$other"
expect BLOCK missing "$base" "$candidate" "$good" "$fixture/missing.md"
expect BLOCK no-files "$base" "$candidate"
expect BLOCK abbrev-arg "$base" "${candidate:0:7}" "$good"
sed "1s/$candidate/$base/" "$good" > "$fixture/stale.md"
expect BLOCK stale "$base" "$candidate" "$fixture/stale.md"
sed "2s/$base/$candidate/" "$good" > "$fixture/wrong-base.md"
expect BLOCK wrong-base "$base" "$candidate" "$fixture/wrong-base.md"
sed "1s/$candidate/${candidate:0:7}/" "$good" > "$fixture/short.md"
expect BLOCK abbreviated "$base" "$candidate" "$fixture/short.md"
sed '1s/verdict=PASS/verdict=BLOCK/' "$good" > "$fixture/blocked.md"
expect BLOCK blocked "$base" "$candidate" "$good" "$fixture/blocked.md"
sed '1s/verdict=PASS/PASS/' "$good" > "$fixture/malformed.md"
expect BLOCK malformed "$base" "$candidate" "$fixture/malformed.md"
# Only actual lines count as the header; a control separator is not a newline.
{ printf 'candidate=%s verdict=PASS\v' "$candidate"; tail -n +2 "$good"; } > "$fixture/control.md"
expect BLOCK control-header "$base" "$candidate" "$fixture/control.md"
sed '/^## Remaining risk$/d' "$good" > "$fixture/missing-section.md"
expect BLOCK missing-section "$base" "$candidate" "$fixture/missing-section.md"
cp "$good" "$fixture/duplicate.md"
printf '\n## What changed\nDuplicate\n' >> "$fixture/duplicate.md"
expect BLOCK duplicate-heading "$base" "$candidate" "$fixture/duplicate.md"
sed 's/^## What changed$/## TMP/;s/^## How it is proven$/## What changed/;s/^## TMP$/## How it is proven/' "$good" > "$fixture/out-of-order.md"
expect BLOCK out-of-order "$base" "$candidate" "$fixture/out-of-order.md"
sed '/^Only gate scripts\.$/d' "$good" > "$fixture/empty.md"
expect BLOCK empty-section "$base" "$candidate" "$fixture/empty.md"
# Optional extra sections are allowed, but cannot lend their text to an empty required one.
cp "$good" "$fixture/extra.md"
printf '\n## Tried and failed\n- Approach X: failed because Y.\n' >> "$fixture/extra.md"
expect PASS extra-section "$base" "$candidate" "$fixture/extra.md"
sed '/^No real App evidence\.$/d' "$fixture/extra.md" > "$fixture/empty-before-extra.md"
expect BLOCK empty-before-extra "$base" "$candidate" "$fixture/empty-before-extra.md"
grep -qF 'empty section: ## Remaining risk' "$fixture/empty-before-extra.log"
awk '/^## How it is proven$/ { print "## Notes"; print "note"; print "" } !/^Only gate scripts\.$/' "$good" > "$fixture/empty-before-middle.md"
expect BLOCK empty-before-middle "$base" "$candidate" "$fixture/empty-before-middle.md"
grep -qF 'empty section: ## What changed' "$fixture/empty-before-middle.log"
awk '/^## How it is proven$/ { print "# Notes"; print "note"; print "" } !/^Only gate scripts\.$/' "$good" > "$fixture/empty-before-h1.md"
expect BLOCK empty-before-h1 "$base" "$candidate" "$fixture/empty-before-h1.md"
grep -qF 'empty section: ## What changed' "$fixture/empty-before-h1.log"
echo "PASS report fixtures; logs=$fixture"
