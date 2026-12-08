# The same statements as a normalised OpenVEX document (vex-normalize.jq),
# written as a standalone CycloneDX 1.6 VEX: a BOM with no inventory of its
# own, only `vulnerabilities`, each saying which components it affects and
# how.
#
# Input: the finished OpenVEX document. Arguments:
#   $product    purl of the main module, the OpenVEX product
#   $tool       govulncheck version, recorded as the tool that did the analysis
#   $author     who publishes the document
#   $goos, $goarch, $cgo, $tags
#               the build settings the analysis ran with, from the binary's
#               build info; $tags may be empty
#   $modified   the Go database's own `modified`; the document's timestamp is
#               when the snapshot was checked, which may be later
#   $ghsa       (slurped) one object, GitHub advisories keyed by GHSA id
#
# STATUS: OpenVEX's four states map one to one onto CycloneDX analysis states,
# following CISA's "Minimum Requirements for VEX" mapping. `affected` becomes
# `exploitable`, which is how CycloneDX names "the component is affected and
# nothing has been ruled out" -- for govulncheck: the vulnerable symbol is
# reachable from the program's code.
#
# JUSTIFICATION: govulncheck only ever emits the two "code" justifications,
# which have exact CycloneDX counterparts. Every other OpenVEX justification is
# mapped too, but where the vocabularies do not line up an unknown value stops
# the build instead of being guessed: a wrong justification is worse than none,
# because a consumer acts on it.
#
# REFERENCES: `affects[].ref` must name something. A standalone VEX has no BOM
# to point into -- the SBOM is shipped without a serialNumber, so a BOM-Link
# to it cannot be formed -- so the affected components are listed in
# this document, with their purl as bom-ref. Every ref then resolves inside the
# document, and a consumer matches it to its SBOM by purl, written the same way
# as there.
#
# PLATFORM: govulncheck analyses one GOOS/GOARCH at a time, because build
# constraints decide which files -- and so which calls -- exist. The settings
# it ran with go into metadata.properties, under the names `go version -m`
# uses. Without them the amd64 and arm64 documents of a package are often
# byte-identical, and nothing in the arm64 one shows it was checked for arm64.
#
# RATINGS: the Go database assigns no severity, by design, and admission
# policies count exploitable findings by severity -- a finding without a
# rating is not counted at all. The severity comes from the GitHub advisory
# the Go entry lists as an alias: its `database_specific.severity`
# (MODERATE is CycloneDX's `medium`) and its CVSS vector, v4 preferred.
# A vulnerability without such an advisory is rated `unknown`, explicitly,
# so the gap is visible rather than read as harmless.
#
# IDS: the Go database's own id (GO-YYYY-NNNN) is the vulnerability id, because
# that is what the analysis is about. CVE and GHSA aliases become `references`,
# each with its own source, so a consumer that knows the finding by its CVE
# still finds the statement.
#
# Deterministic: every array is sorted and the timestamp is the OpenVEX one
# (the database snapshot's). The serialNumber is added afterwards by
# go-vex.nix, derived from the content this produces.

def cdx_state:
  {
    "not_affected": "not_affected",
    "affected": "exploitable",
    "fixed": "resolved",
    "under_investigation": "in_triage"
  }[.] // error("vex-cyclonedx: unknown OpenVEX status \(.)");

def cdx_justification:
  {
    "vulnerable_code_not_in_execute_path": "code_not_reachable",
    "vulnerable_code_not_present": "code_not_present",
    "component_not_present": "code_not_present",
    "inline_mitigations_already_exist": "protected_by_mitigating_control"
  }[.] // error("vex-cyclonedx: no CycloneDX justification for \(.)");

def alias_source:
  if startswith("CVE-") then { name: "NVD", url: "https://nvd.nist.gov/vuln/detail/\(.)" }
  elif startswith("GHSA-") then { name: "GitHub Advisory Database", url: "https://github.com/advisories/\(.)" }
  else { name: "Go Vulnerability Database", url: "https://pkg.go.dev/vuln/\(.)" }
  end;

# "pkg:golang/golang.org/x/net@v0.30.0" -> name and version, as the SBOM
# writes them: the full module path is the name.
def component:
  (sub("^pkg:golang/"; "") | split("@")) as [$name, $version]
  | { type: "library", "bom-ref": ., name: $name, version: $version, purl: . };

def refs_of: [.products[] | (.subcomponents // []) | .[]["@id"]];

def cdx_severity:
  { "LOW": "low", "MODERATE": "medium", "MEDIUM": "medium", "HIGH": "high", "CRITICAL": "critical" }[ascii_upcase]
  // "unknown";

def cvss_method:
  if startswith("CVSS:4.0") then "CVSSv4"
  elif startswith("CVSS:3.1") then "CVSSv31"
  elif startswith("CVSS:3.0") then "CVSSv3"
  else "other"
  end;

# Ratings for a vulnerability known under `names` (its id and aliases).
def ratings_for(names):
  ($ghsa[0] // {}) as $advisories
  | [ names[] | select(startswith("GHSA-")) | $advisories[.] // empty
      | . as $a
      | ((.severity // []) | map(select(.type == "CVSS_V4")) + map(select(.type == "CVSS_V3")) | .[0]) as $cvss
      | { source: { name: "GitHub Advisory Database", url: "https://github.com/advisories/\($a.id)" },
          severity: (($a.database_specific.severity // "") | cdx_severity) }
        + (if $cvss then { method: ($cvss.score | cvss_method), vector: $cvss.score } else {} end)
    ]
  | unique_by(.source.url)
  | if length == 0 then
      [ { severity: "unknown", justification: "no GitHub advisory among the aliases carries a severity" } ]
    else . end;

(.statements // []) as $statements
# The product is metadata.component already; listing it again would give two
# components the same bom-ref.
| ($statements | map(refs_of) | add // [] | unique - [ $product ]) as $affected
| {
    bomFormat: "CycloneDX",
    specVersion: "1.6",
    version: 1,
    metadata: {
      timestamp: .timestamp,
      authors: [ { name: $author } ],
      tools: { components: [ { type: "application", name: "govulncheck", version: $tool } ] },
      properties: (
        [
          { name: "go:GOOS", value: $goos },
          { name: "go:GOARCH", value: $goarch },
          { name: "go:CGO_ENABLED", value: $cgo },
          { name: "go:vulndb-modified", value: $modified }
        ]
        + (if $tags == "" then [] else [ { name: "go:-tags", value: $tags } ] end)
      ),
      component: (
        ($product | sub("^pkg:golang/"; "") | split("@")) as [$name, $version]
        | { type: "application", "bom-ref": $product, name: $name, version: $version, purl: $product }
      )
    },
    components: ($affected | map(component)),
    vulnerabilities: (
      $statements
      | group_by(.vulnerability.name)
      | map(
          . as $group
          | ($group | map(.status) | unique) as $states
          | if ($states | length) > 1 then
              error("vex-cyclonedx: \($group[0].vulnerability.name) has conflicting statuses \($states)")
            else . end
          | $group[0] as $s
          | ($group | map(refs_of) | add // [] | unique) as $refs
          | {
              id: $s.vulnerability.name,
              source: { name: "Go Vulnerability Database", url: "https://pkg.go.dev/vuln/\($s.vulnerability.name)" },
              references: (
                ($s.vulnerability.aliases // [])
                | map(select(. != $s.vulnerability.name)) | unique
                | map({ id: ., source: alias_source })
              ),
              description: $s.vulnerability.description,
              ratings: ratings_for([ $s.vulnerability.name ] + ($s.vulnerability.aliases // [])),
              analysis: (
                { state: ($s.status | cdx_state) }
                + (if $s.justification then { justification: ($s.justification | cdx_justification) } else {} end)
                + (
                    [ $s.impact_statement, $s.status_notes, $s.action_statement ]
                    | map(select(. != null and . != "")) | unique
                    | if length > 0 then { detail: join("\n") } else {} end
                  )
              ),
              # A statement naming no subcomponent is about the product as a
              # whole.
              affects: ((if $refs == [] then [ $product ] else $refs end) | map({ ref: . }))
            }
          | if .references == [] then del(.references) else . end
          | if .description == null then del(.description) else . end
        )
      | sort_by(.id)
    )
  }
| if .components == [] then del(.components) else . end
