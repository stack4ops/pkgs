# Normalise govulncheck's OpenVEX output. Generic: used for every Go package.
#
# Arguments:
#   $author     who stands behind the statements (govulncheck writes
#               "Unknown Author")
#   $timestamp  the vulnerability database snapshot's `modified`, so the
#               document is dated by the data it was checked against and not
#               by the moment the build ran
#   $product    purl of the analysed main module (govulncheck writes
#               "Unknown Product")
#
# govulncheck builds subcomponent purls with url.PathEscape, which turns the
# slashes of a module path into %2F, and passes the stdlib's version through
# with its "v" prefix. Both are rewritten to the form the SBOM uses --
# pkg:golang/golang.org/x/net@v0.61.0, pkg:golang/stdlib@1.27.4 -- so a
# consumer can match a statement to an SBOM component by purl.
#
# The @id is removed here and recomputed by the caller over the result.

def purl:
  gsub("%2[Ff]"; "/")
  | if test("^pkg:golang/stdlib@v[0-9]") then sub("@v"; "@") else . end;

.author = $author
| .timestamp = $timestamp
| .statements = (
    (.statements // [])
    | map(
        (if has("timestamp") then .timestamp = $timestamp else . end)
        | .products = (
            (.products // [])
            | map(
                .["@id"] = $product
                | .subcomponents = (
                    (.subcomponents // [])
                    | map(.["@id"] |= purl)
                    | unique_by(.["@id"])
                  )
              )
          )
      )
    | sort_by(.vulnerability.name // .vulnerability["@id"])
  )
| del(.["@id"])
