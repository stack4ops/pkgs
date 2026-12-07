# A snapshot of the Go vulnerability database (vuln.go.dev), as the input
# every *-vex derivation is checked against.
#
# vuln.go.dev publishes the whole database as one zip (vulndb.zip), but under a
# fixed URL whose content changes daily -- unpinnable as a fixed-output fetch,
# since yesterday's hash fails tomorrow and an old snapshot cannot be fetched
# again. The snapshot repository (stack4ops/govulndb) fixes that: a scheduled
# job unpacks vulndb.zip into db/ and commits when the database's own
# `modified` moved, so every state is a commit -- pinnable, refetchable, and an
# audit trail of which database a VEX was checked against.
#
# The pin lives in govulndb.json, written by scripts/update-govulndb rather
# than by hand. `modified` there is informational; the VEX reads the value from
# the snapshot itself.
{ lib, fetchFromGitHub }:

let
  pin = lib.importJSON ./govulndb.json;
in
fetchFromGitHub {
  inherit (pin)
    owner
    repo
    rev
    hash
    ;
  # The default name, "source", says nothing in a store listing or a build log.
  name = "govulndb-${lib.substring 0 12 pin.rev}";
}
