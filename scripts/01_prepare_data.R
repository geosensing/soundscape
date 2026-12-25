library(dplyr, warn.conflicts = FALSE)
source("R/inputs.R")
out <- "data/derived"
dir.create(out, showWarnings = FALSE)
source("R/rider.R")
source_data <- jsonlite::fromJSON("data/rider/readings.json")
stopifnot(source_data$source == "rider_form")
r <- source_data$readings
riders <- tibble(
  stop_id = r$id, timestamp = r$timestamp, latitude = r$gps$latitude,
  longitude = r$gps$longitude, min_db = r$reading$min_db, max_db = r$reading$max_db,
  day = r$metadata$day, itinerary = r$metadata$itinerary,
  is_traffic_stop = r$metadata$is_traffic_stop, is_traffic_jam = r$metadata$is_traffic_jam,
  road_type = r$metadata$road_type, peak = max_db >= 85, group = road_group(road_type),
  traffic = is_traffic_stop | is_traffic_jam
)
matched <- arrow::read_parquet(file.path(out, "city_riders.parquet")) |>
  filter(city == "delhi")
stopifnot(!anyDuplicated(matched$stop_id), setequal(matched$stop_id, riders$stop_id))
matched <- matched[match(riders$stop_id, matched$stop_id), ]
riders$road_type <- ifelse(matched$distance_m <= 25, matched$road_type, NA_character_)
riders$group <- road_group(riders$road_type)
noise <- arrow::read_parquet("data/rider/rider_stops.parquet") |> filter(!is.na(noise_id))
stopifnot(!anyDuplicated(noise$noise_id), setequal(riders$stop_id, noise$noise_id),
          all(riders$min_db <= riders$max_db))
idx <- match(riders$stop_id, noise$noise_id)
for (key in c("latitude", "longitude", "min_db", "max_db")) {
  stopifnot(isTRUE(all.equal(riders[[key]], noise[[paste0("noise_", key)]][idx])))
}

frames <- arrow::read_parquet("data/annotations/readings.parquet")
camera_time <- function(x) as.POSIXct(x, format = "%Y:%m:%d %H:%M:%OS", tz = "UTC")
metadata <- function(path) {
  x <- jsonlite::read_json(path)
  tibble(video_id = sub("_exif.json$", "", basename(path)),
         ts = camera_time(x$CreateDate), VideoFrameRate = x$VideoFrameRate,
         Duration = x$TrackDuration, GPSDateTime = x$GPSDateTime %||% NA_character_,
         GPSMeasureMode = x$GPSMeasureMode %||% NA_real_, GPSDOP = x$GPSDOP %||% NA_real_)
}
exif <- list.files("data/exif", "_exif.json$", full.names = TRUE)
clips <- frames |>
  summarize(lat = first(latitude), lon = first(longitude), db = median(decibel, na.rm = TRUE),
            last_frame = max(frame_number), .by = video_id) |>
  inner_join(bind_rows(lapply(exif, metadata)), by = "video_id", relationship = "one-to-one",
             unmatched = "error") |>
  arrange(ts) |>
  mutate(day = as.Date(ts), offset = round(as.numeric(ts) - as.numeric(camera_time(GPSDateTime)), 3))
remaining <- with(clips, Duration * VideoFrameRate - last_frame)
stopifnot(nrow(clips) == 192, all(remaining > 0 & remaining <= 50 + 1e-7))

# The GPS clock reverted to 2021 on May 6. Interpolate between adjacent recording days.
drift <- clips |> summarize(lag = median(offset[which(offset < 300)]), .by = day)
drift$lag <- approx(seq_len(nrow(drift)), drift$lag, xout = seq_len(nrow(drift)))$y
clips <- left_join(clips, drift, by = "day") |>
  mutate(start = ts - lag, finish = start + Duration, center = start + Duration / 2)
stamp <- as.POSIXct(noise$noise_captured_at, format = "%Y-%m-%dT%H:%M:%OS", tz = "UTC")
gap <- round(outer(as.numeric(clips$finish), as.numeric(stamp), function(x, y) y - x), 6)
possible <- gap >= 0 & gap <= 120
clips$candidates <- rowSums(possible)
pick <- max.col(possible, ties.method = "first")
pick[clips$candidates != 1] <- NA_integer_
selected <- noise[pick, ]
meters <- function(lat, lon) sqrt((111200 * lat)^2 + (97800 * lon)^2)
clips <- clips |>
  mutate(noise_id = selected$noise_id, gap = gap[cbind(seq_along(pick), pick)],
         rd = selected$noise_itinerary_id, r_lat = selected$noise_latitude,
         r_lon = selected$noise_longitude,
         meters = if_else(between(lat, 28, 29) & between(lon, 76, 78),
                          meters(r_lat - lat, r_lon - lon), NA_real_),
         mid = (selected$noise_min_db + selected$noise_max_db) / 2)

# Some May 6 fixes also appear under day 7 IDs. Prefer the day 8 source
# for an identical fix. Retain distinct fixes even at the same timestamp.
dms <- function(x) {
  parts <- stringr::str_match(x, "([0-9]+) deg ([0-9]+)' ([.0-9]+)")
  as.numeric(parts[, 2]) + as.numeric(parts[, 3]) / 60 + as.numeric(parts[, 4]) / 3600
}
extra <- data.table::fread(source_file("day8"), data.table = FALSE) |>
  filter(startsWith(gps_measure_mode, "3-"), startsWith(video_id, "day_8_")) |>
  transmute(video_id, gps_datetime = camera_time(gps_datetime),
            lat = dms(gps_latitude), lon = dms(gps_longitude))
index <- arrow::read_parquet(source_file("gps"), col_select = c("video_id", "gps_datetime", "lat", "lon"))
gps <- bind_rows(extra, index) |>
  distinct(gps_datetime, lat, lon, .keep_all = TRUE) |>
  filter(between(lat, 28, 29), between(lon, 76, 78)) |>
  arrange(gps_datetime)
times <- as.numeric(gps$gps_datetime)
center <- as.numeric(clips$center)
left <- pmax(1, findInterval(center, times))
right <- pmin(length(times), left + 1)
near <- ifelse(abs(center - times[left]) <= abs(times[right] - center), left, right)
near[abs(times[near] - center) > 180] <- NA_integer_
u <- clips |>
  mutate(scope_id = gps$video_id[near], gps_datetime = gps$gps_datetime[near],
         slat = gps$lat[near], slon = gps$lon[near],
         dt = round(as.numeric(gps_datetime) - as.numeric(center), 6),
         dist = meters(slat - r_lat, slon - r_lon),
         location_status = case_when(candidates != 1 ~ "unmatched", is.na(dist) ~ "rider_only",
                                     dist <= 50 ~ "within_50m", TRUE ~ "review"),
         road_class = riders$road_type[match(noise_id, riders$stop_id)], group = road_group(road_class)) |>
  select(video_id, ts, lag, start, finish, VideoFrameRate, Duration, GPSDateTime, GPSMeasureMode,
         GPSDOP, lat, lon, candidates, noise_id, gap, rd, r_lat, r_lon, meters, scope_id,
         gps_datetime, slat, slon, dt, dist, location_status, road_class, group, db, mid)
stopifnot(!anyDuplicated(na.omit(u$noise_id)))
y <- frames |>
  select(video_id, frame_path, frame_number, decibel, status) |>
  left_join(select(u, video_id, VideoFrameRate, location_status, noise_id, r_lat, r_lon, road_class),
            by = "video_id", relationship = "many-to-one") |>
  mutate(elapsed_s = frame_number / VideoFrameRate)
print(table(u$lat == 0, u$location_status))
arrow::write_parquet(riders, file.path(out, "riders.parquet"))
arrow::write_parquet(y, file.path(out, "frames.parquet"))
# Keep subsecond timestamps in the audit export.
timestamp <- function(x) {
  us <- round(as.numeric(x) * 1e6)
  seconds <- as.POSIXct(us %/% 1e6, origin = "1970-01-01", tz = "UTC")
  ifelse(is.na(x), NA_character_, sprintf("%s.%06d", format(seconds, "%Y-%m-%d %H:%M:%S"), us %% 1e6))
}
u <- mutate(u, across(c(ts, start, finish, gps_datetime), timestamp))
readr::write_csv(u, file.path(out, "location_check.csv"), na = "")
