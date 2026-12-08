# Checks the *-vex documents (pkgs/go-vex.nix) against the binary they are
# about, and the CycloneDX one against the OpenVEX one it is derived from.
#
# What breaks silently otherwise: a govulncheck release that changes its
# output, so the normaliser leaves placeholders or %2F-escaped purls behind and
# no consumer can match a statement to an SBOM component any more; a statement
# about a module the binary does not contain, or about another version of it;
# a timestamp from the clock instead of the database, after which freshness
# checks measure the build, not the data; a CycloneDX document that says
# something the OpenVEX one does not -- a vulnerability more or less, another
# state, a ref that resolves to nothing.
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

    # Dated by when the snapshot was checked; a snapshot from before
    # checked.json existed falls back to the database's own `modified`.
    modified=$(jq -r .modified ${vex.govulndb}/db/index/db.json)
    want=$(jq -er .checked ${vex.govulndb}/checked.json 2>/dev/null || printf '%s' "$modified")
    [ "$(jq -r .timestamp "$doc")" = "$want" ] \
      || fail "timestamp $(jq -r .timestamp "$doc") is not the snapshot's check time $want"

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

    # --- CycloneDX: the same statements, nothing more, nothing less ---------
    cdx=${vex}/${vex.cyclonedx}
    jq -e '.bomFormat == "CycloneDX" and .specVersion == "1.6"' "$cdx" >/dev/null \
      || fail "not a CycloneDX 1.6 document"
    # The serial is derived from the rest of the document, so it moves
    # exactly when the statements do.
    h=$(jq -S 'del(.serialNumber)' "$cdx" | sha256sum | cut -c1-32)
    variant=$(printf '%x' $(( (0x''${h:16:1} & 0x3) | 0x8 )))
    serial="urn:uuid:''${h:0:8}-''${h:8:4}-8''${h:13:3}-$variant''${h:17:3}-''${h:20:12}"
    [ "$(jq -r .serialNumber "$cdx")" = "$serial" ] \
      || fail "serialNumber $(jq -r .serialNumber "$cdx") is not derived from the content ($serial)"
    [ "$(jq -r .metadata.timestamp "$cdx")" = "$want" ] || fail "CycloneDX timestamp is not the snapshot's"
    jq -e --arg p "pkg:golang/$mod@v" '.metadata.component.purl | startswith($p)' "$cdx" >/dev/null \
      || fail "CycloneDX product is not $mod"

    [ "$(jq -r '.metadata.properties[] | select(.name == "go:vulndb-modified") | .value' "$cdx")" = "$modified" ] \
      || fail "go:vulndb-modified is not the database's modified $modified"

    # Every vulnerability is rated, with a CycloneDX severity; a rating
    # sourced from an advisory names one of the vulnerability's aliases.
    jq -e '[.vulnerabilities[] | (.ratings // []) | length > 0] | all' "$cdx" >/dev/null \
      || fail "a vulnerability has no rating"
    jq -e '[.vulnerabilities[].ratings[].severity]
           | all(. as $s | ["critical","high","medium","low","info","none","unknown"] | index($s))' \
      "$cdx" >/dev/null || fail "a rating has no CycloneDX severity"
    jq -e '[.vulnerabilities[] | ([.references[]?.id]) as $aliases
            | .ratings[] | .source.url? // empty
            | sub("^https://github.com/advisories/"; "") | . as $g | $aliases | index($g)]
           | all' "$cdx" >/dev/null || fail "a rating names an advisory that is not an alias"

    # The platform it says it was analysed for is the one the binary is for.
    for key in GOOS GOARCH CGO_ENABLED; do
      have=$(go version -m "$bin" | awk -v k="$key" '
        $1 == "build" { i = index($2, "="); if (substr($2, 1, i - 1) == k) print substr($2, i + 1) }')
      said=$(jq -r --arg k "go:$key" '.metadata.properties[] | select(.name == $k) | .value' "$cdx")
      [ -n "$have" ] && [ "$said" = "$have" ] \
        || fail "CycloneDX says go:$key=$said, the binary was built with $key=$have"
    done

    # id -> state, from both sides, with the documented mapping applied.
    jq -S '[.statements[] | {(.vulnerability.name): ({
             not_affected: "not_affected", affected: "exploitable",
             fixed: "resolved", under_investigation: "in_triage" }[.status])}] | add // {}' \
      "$doc" > want-states
    jq -S '[.vulnerabilities[] | {(.id): .analysis.state}] | add // {}' "$cdx" > got-states
    cmp -s want-states got-states \
      || fail "CycloneDX states differ from OpenVEX: $(diff want-states got-states | head -10)"
    jq -e '[.vulnerabilities[] | select(.analysis.state == "not_affected") | .analysis.justification]
           | all(. != null)' "$cdx" >/dev/null || fail "CycloneDX not_affected without justification"

    # Every ref resolves inside the document, and the affected sets agree.
    jq -e '([.metadata.component."bom-ref"] + [(.components // [])[]."bom-ref"]) as $known
           | [.vulnerabilities[].affects[].ref] | all(. as $r | $known | index($r))' "$cdx" >/dev/null \
      || fail "an affects ref resolves to no component"
    jq -e '[(.components // [])[]."bom-ref"] | . == unique' "$cdx" >/dev/null || fail "duplicate bom-ref"
    jq -r '.vulnerabilities[].affects[].ref' "$cdx" | sort -u > cdx-refs
    jq -r '.metadata.component.purl' "$cdx" > product
    comm -23 cdx-refs product > cdx-named
    comm -23 named product | cmp -s - cdx-named \
      || fail "CycloneDX affects other components than OpenVEX names"

    echo "$(jq '.statements | length' "$doc") statements," \
      "$(jq '[.statements[] | select(.status == "affected")] | length' "$doc") affected," \
      "database $want"
    touch $out
  ''
