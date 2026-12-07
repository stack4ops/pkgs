# Checks a *-vex document (pkgs/go-vex.nix) against the binary it is about.
#
# What breaks silently otherwise: a govulncheck release that changes its
# output, so the normaliser leaves placeholders or %2F-escaped purls behind and
# no consumer can match a statement to an SBOM component any more; a statement
# about a module the binary does not contain, or about another version of it;
# a timestamp from the clock instead of the database, after which freshness
# checks measure the build, not the data.
#
# Reads the document, the snapshot and the binary's build info; executes
# nothing. A document with no statements passes -- "nothing known applies" is
# a valid result.
{
  lib,
  runCommand,
  go,
  jq,
  vex,
}:

runCommand "${vex.name}-check"
  {
    nativeBuildInputs = [
      go
      jq
    ];
  }
  ''
    export HOME="$TMPDIR" GOTOOLCHAIN=local
    doc=${vex}/${vex.document}
    bin=${lib.escapeShellArg vex.binary}
    fail() { echo "FAIL: $*" >&2; exit 1; }

    [ "$(jq -r '."@context"' "$doc")" = https://openvex.dev/ns/v0.2.0 ] \
      || fail "not an OpenVEX v0.2.0 document"
    jq -e '."@id" | startswith("urn:sha256:")' "$doc" >/dev/null || fail "@id not content-derived"
    jq -e '.author != "Unknown Author"' "$doc" >/dev/null || fail "author placeholder left"

    want=$(jq -r .modified ${vex.govulndb}/db/index/db.json)
    [ "$(jq -r .timestamp "$doc")" = "$want" ] \
      || fail "timestamp $(jq -r .timestamp "$doc") is not the snapshot's modified $want"

    mod=$(go version -m "$bin" | awk '$1 == "mod" { print $2 }')
    jq -e --arg p "pkg:golang/$mod@v" \
      '[.statements[].products[]."@id"] | all(startswith($p))' "$doc" >/dev/null \
      || fail "a statement names another product than $mod"

    jq -e '[.statements[].status] | all(. == "affected" or . == "not_affected")' "$doc" >/dev/null \
      || fail "unexpected status"
    jq -e '[.statements[] | select(.status == "not_affected") | .justification] | all(. != null)' \
      "$doc" >/dev/null || fail "not_affected without justification"
    jq -e '[.statements[].vulnerability.name] | . == sort' "$doc" >/dev/null \
      || fail "statements not sorted"

    # Every subcomponent is a module of the binary, at the version linked in.
    go version -m "$bin" \
      | awk '$1 == "dep" { print "pkg:golang/" $2 "@" $3 }' | sort > linked
    toolchain=$(go version -m "$bin" | awk 'NR == 1 { sub(/^go/, "", $2); print $2 }')
    echo "pkg:golang/stdlib@$toolchain" >> linked
    jq -r '.statements[].products[].subcomponents[]."@id"' "$doc" | sort -u > named
    grep -q '%2F' named && fail "escaped purls left: $(grep '%2F' named | head -3)"
    stray=$(comm -23 named <(sort -u linked))
    [ -z "$stray" ] || fail "subcomponents not linked into the binary: $stray"

    echo "$(jq '.statements | length' "$doc") statements," \
      "$(jq '[.statements[] | select(.status == "affected")] | length' "$doc") affected," \
      "database $want"
    touch $out
  ''
