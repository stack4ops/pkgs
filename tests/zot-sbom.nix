# Checks the SBOM against the binary it describes, using the Go toolchain's own
# reading of the build info (`go version -m`) as the reference.
#
# What breaks silently otherwise: a cyclonedx-gomod release that changes its
# output, a normaliser that drops components, the stdlib under a name
# vulnerability databases do not know, a root component name that no longer
# matches the binary's path -- after which no reader can tie the SBOM to the
# file any more, and the image scan quietly falls back to guessing.
#
# Builds the SBOM and reads the binary, executes nothing; runs on any builder.
{
  lib,
  runCommand,
  go,
  jq,
  zot-sbom,
}:

runCommand "zot-sbom-check"
  {
    nativeBuildInputs = [
      go
      jq
    ];
  }
  ''
    export HOME="$TMPDIR" GOTOOLCHAIN=local
    sbom=${zot-sbom}/sboms/zot.json
    bin=${lib.escapeShellArg zot-sbom.binary}
    fail() { echo "FAIL: $*" >&2; exit 1; }

    [ -f "$sbom" ] || fail "no $sbom"
    [ "$(jq -r .bomFormat "$sbom")" = CycloneDX ] || fail "not a CycloneDX document"
    [ "$(jq -r .specVersion "$sbom")" = 1.6 ] || fail "specVersion is $(jq -r .specVersion "$sbom"), want 1.6"

    # The convention: the root component names the binary's in-image path.
    want_name=${lib.escapeShellArg zot-sbom.componentName}
    have_name="$(jq -r .metadata.component.name "$sbom")"
    [ "$have_name" = "$want_name" ] || fail "metadata.component.name is '$have_name', want '$want_name'"

    # Reproducible: no per-run values.
    jq -e '(has("serialNumber") or (.metadata | has("timestamp"))) | not' "$sbom" >/dev/null \
      || fail "serialNumber or timestamp present; output is not reproducible"

    info="$(go version -m "$bin")"
    echo "$info"

    # The standard library, under the name and version vulnerability
    # databases use.
    want_go="$(head -n1 <<<"$info" | awk '{print $2}')"
    want_go="''${want_go#go}"
    have_go="$(jq -r '[.components[] | select(.purl == "pkg:golang/stdlib@\(.version)")][0].version // ""' "$sbom")"
    [ "$have_go" = "$want_go" ] || fail "stdlib component is '$have_go', binary was built with go $want_go"

    # One component per linked module: as many as `dep` lines in the build
    # info. The root component and the stdlib are counted apart.
    want_deps="$(awk -F'\t' '$2 == "dep"' <<<"$info" | wc -l)"
    have_deps="$(jq '
      .metadata.component["bom-ref"] as $root
      | [ .components[]
          | select((.purl // "") | startswith("pkg:golang/"))
          | select(.name != "stdlib")
          | select(.["bom-ref"] != $root) ]
      | length' "$sbom")"
    [ "$have_deps" = "$want_deps" ] \
      || fail "SBOM lists $have_deps Go modules, the binary links $want_deps"

    echo "OK: $have_deps modules + stdlib $have_go, root '$have_name'"
    touch "$out"
  ''
