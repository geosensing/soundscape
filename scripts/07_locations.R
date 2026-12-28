library(dplyr, warn.conflicts = FALSE)
root <- "data/derived"
r <- arrow::read_parquet(file.path(root, "city_riders.parquet"))
frames <- arrow::read_parquet(file.path(root, "hcmc/frames.parquet"))
logs <- jsonlite::fromJSON("data/rider/hcmc/noise.json")
# EXIF times here are UTC. Require a unique rider within two minutes of the end.
frames <- anti_join(frames, read.csv(file.path(root, "hcmc/video_exclusions.csv")),
                    by = "video_id")
logs <- filter(logs, id %in% r$stop_id)
h <- frames |> filter(frame_number == 0) |>
  transmute(video_id, finish = as.numeric(as.POSIXct(frame_datetime, tz = "UTC",
            format = "%Y-%m-%d %H:%M:%OS")) + video_duration_sec)
times <- as.numeric(as.POSIXct(logs$captured_at, format = "%Y-%m-%dT%H:%M:%OS", tz = "UTC"))
stopifnot(!anyNA(times), !anyNA(h$finish), !anyDuplicated(h$video_id))
gaps <- abs(outer(h$finish, times, "-"))
idx <- max.col(-gaps, ties.method = "first")
median_gps <- frames |> group_by(video_id) |>
  summarize(lat = median(gps_lat, na.rm = TRUE), lon = median(gps_lon, na.rm = TRUE))
h <- h |> mutate(stop_id = logs$id[idx], candidates = rowSums(gaps <= 120)) |>
  left_join(median_gps, by = "video_id", relationship = "one-to-one")
h$distance <- geodist::geodist(cbind(h$lon, h$lat),
                               cbind(logs$longitude[idx], logs$latitude[idx]),
                               paired = TRUE, measure = "geodesic")
links <- bind_rows(
  read.csv(file.path(root, "location_check.csv")) |>
    filter(location_status == "within_50m") |> transmute(video_id, stop_id = noise_id),
  h |> filter(candidates == 1, distance <= 50) |> select(video_id, stop_id)
)
write.csv(links, file.path(root, "video_stop_links.csv"), row.names = FALSE)
clips <- read.csv(file.path(root, "city_clips.csv")) |> filter(schedule == "full")
linked <- clips |> filter(readable > 0) |> inner_join(links, by = "video_id",
                                                       relationship = "one-to-one") |>
  group_by(stop_id) |> summarize(video_max = max(max_db), clips = n())
r <- left_join(r, linked, by = "stop_id", relationship = "one-to-one", unmatched = "error")
# Complete linkage bounds the diameter. A chain of nearby stops cannot merge a street.
sites <- function(x) {
  x <- arrange(x, stop_id)
  tree <- hclust(as.dist(geodist::geodist(x[c("longitude", "latitude")],
                                         measure = "geodesic")), method = "complete")
  bind_rows(lapply(c(0, 10, 25, 50), function(k) {
    group <- if (k == 0) seq_len(nrow(x)) else cutree(tree, h = k)
    mutate(x, diameter = k, site = .env$group)
  }))
}
members <- r |> group_by(city) |> group_modify(~ sites(.x)) |> ungroup()
arrow::write_parquet(members, file.path(root, "site_members.parquet"))
# Keep marked traffic stops in the members for the appendix, but not in the locations.
locations <- members |> filter(!traffic) |> group_by(city, diameter, site) |>
  summarize(visits = n(), peak = max(max_db), clips = sum(clips, na.rm = TRUE),
            video = if (any(!is.na(video_max))) max(video_max, na.rm = TRUE) else NA_real_,
            .groups = "drop")
write.csv(locations, file.path(root, "locations.csv"), row.names = FALSE)
a <- locations |> group_by(city, diameter) |>
  summarize(n = n(), hits = sum(peak >= 85), pct = 100 * hits / n,
            median = median(peak), repeated = sum(visits > 1),
            rider_hits = sum(!is.na(video) & peak >= 85),
            linked = sum(!is.na(video)), video_hits = sum(video >= 85, na.rm = TRUE),
            video_pct = 100 * video_hits / linked, .groups = "drop")
print(as.data.frame(a))
write.csv(a, file.path(root, "location_results.csv"), row.names = FALSE)
sites25 <- filter(locations, diameter == 25)
v <- c()
for (code in unique(a$city)) {
  peaks <- filter(sites25, city == code)$peak
  alt <- vapply(c(80, 90), function(level) sprintf("%.1f", 100 * mean(peaks >= level)), "")
  v <- c(v, setNames(alt, paste0(code, c("Eighty", "Ninety"))))
  b <- filter(a, city == code)
  for (i in seq_len(nrow(b))) {
    item <- b[i, ]
    val <- with(item, c(N = n, Hits = hits, Pct = sprintf("%.1f", pct),
                        Median = sprintf("%.1f", median), Repeat = repeated,
                        Linked = linked, Rider = rider_hits, Video = video_hits, Share = sprintf("%.1f", video_pct)))
    v <- c(v, setNames(val, paste0(code, c("Stop", "Near", "Site", "Far")[i], names(val))))
  }
}
writeLines(sprintf("\\newcommand{\\loc%s}{%s}", names(v), v), "ms/locations.tex")
