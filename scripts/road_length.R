# Optional audit of mapped centerlines. These proportions never weight noise readings.
library(dplyr, warn.conflicts = FALSE)
library(sf, warn.conflicts = FALSE)
source("R/rider.R")

delhi <- commandArgs(trailingOnly = TRUE)[1]
stopifnot(file.exists(delhi),
          digest::digest(file = delhi, algo = "sha256") ==
            "809535c3d4eb2bf7fbe43db37ddd90da991c17d09f95b53b62932fb9a6f6b9f1")
# streetsight/src/gsview/sampling.py defines the HCMC field sampling box.
box <- st_bbox(c(xmin = 106.58, ymin = 10.68, xmax = 106.82, ymax = 10.88), crs = 4326)
clip_roads <- function(city, boundary, crs) {
  mask <- st_transform(boundary, crs)
  roads <- read_sf(file.path("data/rider/maps", paste0(city, ".gpkg"))) |>
    filter(highway %in% motor_classes) |> select(highway) |> st_transform(crs)
  # Only lines touching the perimeter require clipping.
  inside <- lengths(st_within(roads, mask)) > 0
  edge <- which(!inside & lengths(st_intersects(roads, mask)) > 0)
  pieces <- st_intersection(st_geometry(roads)[edge], mask)
  indices <- attr(pieces, "idx")[, 1]
  km <- c(as.numeric(st_length(roads[inside, ])), as.numeric(st_length(pieces))) / 1000
  tags <- roads$highway[c(which(inside), edge[indices])]
  stopifnot(length(tags) == length(km), all(is.finite(km)), all(km >= 0))
  tibble(city = city, highway = tags, km = km) |>
    summarize(km = sum(km), .by = c(city, highway))
}
lengths_by_type <- bind_rows(
  clip_roads("delhi", st_geometry(read_sf(delhi)), 32643),
  clip_roads("hcmc", st_as_sfc(box), 32648)
)
dir.create("data/derived", showWarnings = FALSE)
write.csv(lengths_by_type, "data/derived/road_length.csv", row.names = FALSE)
for (drop_service in c(FALSE, TRUE)) {
  print(lengths_by_type |>
    filter(!drop_service | highway != "service") |>
    summarize(total_km = sum(km),
              major_km = sum(km[road_group(highway) %in% "major"]),
              pct = 100 * major_km / total_km, .by = city))
}
