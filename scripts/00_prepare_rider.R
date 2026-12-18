library(dplyr, warn.conflicts = FALSE)
library(arrow, warn.conflicts = FALSE)

source("R/inputs.R")
root <- "data/rider"
field <- file.path(root, "export-2026-05-24")
manifest <- jsonlite::read_json(file.path(field, "manifest.json"))
cache <- jsonlite::read_json(file.path(root, "location_cache.json"))
logs <- manifest$noise_logs
ids <- vapply(logs, function(x) x$id, character(1))
stopifnot(length(ids) == 465, !anyDuplicated(ids), all(nzchar(ids)))

# Preserve fractional seconds from the field clock when converting UTC to Indian Standard Time.
as_local <- function(stamp) {
  time <- as.POSIXct(substr(stamp, 1, 19), format = "%Y-%m-%dT%H:%M:%S", tz = "UTC")
  fraction <- sub("^.*[.]([0-9]+)[+]00:00$", "\\1", stamp)
  stopifnot(grepl("^[0-9]{1,6}$", fraction))
  paste0(format(time, "%Y-%m-%dT%H:%M:%S", tz = "Asia/Kolkata"),
         ".", substr(paste0(fraction, "000000"), 1, 6), "+05:30")
}

reading <- function(x) {
  location <- cache[[sprintf("%.6f,%.6f", x$latitude, x$longitude)]]
  stopifnot(!is.null(location))
  note <- x$note %||% ""
  path <- x$image$local_path
  list(
    id = x$id, timestamp = as_local(x$captured_at), timestamp_utc = x$captured_at,
    gps = x[c("latitude", "longitude")],
    reading = list(min_db = x$min_db, max_db = x$max_db, status = "ok"),
    frame_path = if (!is.null(path)) file.path(field, path),
    image = x$image,
    metadata = c(list(
      day = x$day, itinerary = paste(x$itinerary_id, x$part, sep = "-"),
      title = x$title, stop_id = if (nzchar(note)) sub("\\s.*", "", trimws(note)),
      is_traffic_stop = grepl("traffic stop", note, ignore.case = TRUE),
      is_traffic_jam = grepl("traffic jam", note, ignore.case = TRUE),
      note_raw = x$note
    ), location)
  )
}

records <- lapply(logs, reading)
hash <- function(path) digest::digest(file = path, algo = "sha256")
# Missing photographs cannot establish duplication. Reject invalid readings first.
seen <- list()
excluded <- list()
for (i in order(vapply(logs, function(x) x$captured_at, ""), ids)) {
  x <- records[[i]]
  db <- x$reading
  reject <- list(id = x$id)
  if (is.null(db$min_db) || is.null(db$max_db)) {
    reject$reason <- "missing"
  } else if (db$min_db > db$max_db) {
    reject$reason <- "inverted"
  } else {
    if (is.null(x$frame_path)) next
    key <- hash(x$frame_path)
    first <- seen[[key]]
    if (is.null(first)) {
      seen[[key]] <- x
      next
    }
    fields <- c("day", "itinerary", "note_raw", "road_type")
    if (!identical(first$reading, db) || !identical(first$metadata[fields], x$metadata[fields])) {
      stop("Conflicting records for photo ", key)
    }
    reject <- c(reject, list(reason = "duplicate", retained_id = first$id, sha256 = key))
  }
  excluded[[x$id]] <- reject
}
keep <- !ids %in% names(excluded)
stopifnot(sum(keep) == 459)
export <- list(source = "rider_form", export_date = manifest$export_date,
               reading_count = sum(keep), readings = records[keep], exclusions = unname(excluded))

noise <- read.csv(file.path(field, "noise_logs.csv"), colClasses = c(note = "character"))
stopifnot(!anyDuplicated(noise$id), setequal(noise$id, ids))
noise <- filter(noise, id %in% ids[keep]) |>
  select(id, min_db, max_db, day, itinerary_id, part, captured_at, latitude, longitude, local_image_path)

raw <- dirname(source_file("field"))
air <- read_parquet(source_file("air"))
original <- read.csv(file.path(raw, "pollution_logs.csv"))
stopifnot(nrow(air) == 98, nrow(original) == 98, !anyDuplicated(air$id), setequal(original$id, air$id))
original <- original[match(air$id, original$id), ]
utc <- function(x) as.POSIXct(x, format = "%Y-%m-%dT%H:%M:%OS", tz = "UTC")
photos <- function(dir) vapply(file.path(dir, air$image_local_path), hash, "", USE.NAMES = FALSE)
stopifnot(
  all(air$pm25 == original$pm25), all(air$co2 == original$co),
  all(abs(as.numeric(air$captured_at) - as.numeric(utc(original$captured_at))) < 1e-6),
  all(air$image_local_path == original$local_image_path),
  identical(photos(raw), photos(file.path(Sys.getenv("STREETAQI", "../streetaqi"), field)))
)
air$exclude_laptop_photo <- air$image_local_path == "images/pollution/day-01/001_itinerary-11-part-1.jpg"

# Score candidates before dropping ambiguous matches. Never reuse a noise stop.
keys <- c("day", "itinerary_id", "part")
candidates <- inner_join(air, noise, by = keys, suffix = c("", "_noise"), relationship = "many-to-many") |>
  mutate(
    air_minus_noise_seconds = round(as.numeric(captured_at) - as.numeric(utc(captured_at_noise)), 3),
    distance_m = geodist::geodist(cbind(longitude, latitude), cbind(longitude_noise, latitude_noise),
                                   paired = TRUE, measure = "geodesic")
  ) |>
  filter(abs(air_minus_noise_seconds) <= 120, distance_m <= 50)
pairs <- candidates |>
  filter(n() == 1, !exclude_laptop_photo, .by = id) |>
  select(id, noise_id = id_noise, air_minus_noise_seconds, distance_m)
stopifnot(!anyDuplicated(pairs$noise_id))
stops <- air |>
  mutate(noise_candidates = as.integer(table(factor(candidates$id, levels = id)))) |>
  left_join(pairs, by = "id", relationship = "one-to-one") |>
  full_join(rename_with(noise, ~ paste0("noise_", .x)), by = "noise_id", relationship = "one-to-one")
stopifnot(nrow(stops) == nrow(air) + nrow(noise) - nrow(pairs))

save_rider <- function() {
  tmp <- tempfile(tmpdir = root)
  dir.create(tmp)
  on.exit(unlink(tmp, recursive = TRUE))
  files <- c("readings.json", "rider_stops.parquet")
  paths <- file.path(tmp, files)
  jsonlite::write_json(export, paths[1], auto_unbox = TRUE, null = "null", digits = NA, pretty = TRUE)
  write_parquet(stops, paths[2])
  stopifnot(all(file.rename(paths, file.path(root, files))))
}
save_rider()
print(table(air = !is.na(stops$id), noise = !is.na(stops$noise_id)))
