# The one switch for Krater production. Read by ./krater.nix (the units and
# nginx on weft), ../alastor/edge.nix (the public routes) and
# ../central-db-schema.nix (the `krater` role and schema on skein), so the
# three always change together.
#
# With it true and an empty Weave client id in ./krater.nix, the weft build
# fails on purpose.
{
  enable = true;
}
