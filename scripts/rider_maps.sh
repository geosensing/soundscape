#!/bin/sh
# Use full road geometries. Sampling-frame midpoints omit unsampled classes.
set -eu
maps=data/rider/maps
mkdir -p "$maps"
case "$1" in
  delhi) source="../mw_bikecam_india/osrm-data/india-latest.osm.pbf"
         set -- delhi 76.8 28.3 77.6 29.0 ;;
  hcmc) source="$maps/vietnam.osm.pbf"
        set -- hcmc 106.4 10.5 107.0 11.0 ;;
  *) exit 2 ;;
esac
dest="$maps/$1.gpkg"
test ! -e "$dest"
ogr2ogr -f GPKG "$maps/$1.partial.gpkg" "$source" lines -spat "$2" "$3" "$4" "$5" \
  -select osm_id,highway -where "highway IS NOT NULL" -nln roads
mv "$maps/$1.partial.gpkg" "$dest"
shasum -a 256 "$source" > "$maps/$1.sha256"
