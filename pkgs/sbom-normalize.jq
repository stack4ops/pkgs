# Normalise a `cyclonedx-gomod bin` SBOM into the supplementary-SBOM
# convention (see pkgs/zot-sbom.nix). Called with `jq -S --arg name <path>`;
# the -S key sort lives on the invocation.
#
# Generic on purpose: nothing here is specific to zot, so the next Go package
# reuses it unchanged.

# The root component is the binary at its path in the image. That is the key a
# reader uses to tie this document to a file, whatever the generator put there
# (cyclonedx-gomod writes the Go module path).
.metadata.component.name = $name
| .metadata.component.type = "application"

# Reproducible output: the same binary gives the same bytes. -noserial already
# omits the serial number; the generation timestamp goes too, and a reader
# derives its own serial from the content if it needs one.
| del(.serialNumber)
| del(.metadata.timestamp)

# The Go standard library under the name vulnerability databases file their
# advisories against: pkg:golang/stdlib@<version>, version without the "go"
# prefix -- the convention syft and grype use, and the one argunix's own Go
# analyzer emits. cyclonedx-gomod may write it as "std" with a "go" version;
# only name, version and purl change, the bom-ref stays, so the dependency
# graph still points at it.
| .components |= map(
    if (.name == "std" or .name == "stdlib"
        or ((.purl // "") | test("^pkg:golang/std(lib)?@")))
    then
      ((.version // "") | ltrimstr("go")) as $v
      | .name = "stdlib"
      | .version = $v
      | .purl = "pkg:golang/stdlib@\($v)"
    else . end
  )
