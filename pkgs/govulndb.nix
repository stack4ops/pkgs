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
# The pin is the flake input `govulndb`, i.e. a node in flake.lock, so Renovate
# moves it like any other input (see renovate.json for its daily schedule) and
# no script of our own is involved. `src` is that input as the flake hands it
# over: a store path of the repository at the locked commit.
#
# Passed through as it is, not copied into a derivation of its own: the
# database is tens of thousands of small files, and every *-vex derivation
# reads it in place. That also means it is not a package -- the flake exports
# it from the overlay only.
{ lib, src }:

# Fail at evaluation, with a message, rather than inside govulncheck with
# "no such file": the input pointing at something that is not a snapshot is
# the one mistake this file can catch.
assert lib.assertMsg (builtins.pathExists "${src}/db/index/db.json")
  "govulndb: ${toString src} has no db/index/db.json -- is the `govulndb` input a stack4ops/govulndb snapshot?";

src
