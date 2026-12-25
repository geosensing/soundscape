library(dplyr, warn.conflicts = FALSE)
library(sf, warn.conflicts = FALSE)
source("R/rider.R")
source("R/analysis.R")
out <- "data/derived"
dir.create(file.path(out, "hcmc"), recursive = TRUE, showWarnings = FALSE)
field <- "data/rider/hcmc"
logs <- jsonlite::read_json(file.path(field, "noise.json"))
screen <- screen_riders(logs, function(x) {
  if (is.null(x$photo_sha256)) return(NULL)
  path <- file.path(field, "photos", paste0(x$id, ".jpg"))
  stopifnot(x$photo_sha256 == digest::digest(file = path, algo = "sha256"))
  x$photo_sha256
})
exclusions <- bind_rows(screen$excluded)
write.csv(exclusions, file.path(out, "hcmc/rider_exclusions.csv"), row.names = FALSE)
print(count(exclusions, reason))
h <- bind_rows(logs[screen$keep]) |>
  transmute(stop_id = id, day, date = format(as.POSIXct(captured_at, format = "%Y-%m-%dT%H:%M:%S",
                          tz = "UTC"), "%Y-%m-%d", tz = "Asia/Ho_Chi_Minh"), latitude, longitude,
            min_db, max_db, photo_sha256)
delhi <- jsonlite::fromJSON("data/rider/readings.json")$readings
d <- tibble(stop_id = delhi$id, day = delhi$metadata$day,
            date = substr(delhi$timestamp, 1, 10), latitude = delhi$gps$latitude,
            longitude = delhi$gps$longitude, min_db = delhi$reading$min_db,
            max_db = delhi$reading$max_db, original_type = delhi$metadata$road_type)
stopifnot(nrow(h) + nrow(exclusions) == length(logs), !anyDuplicated(h$stop_id),
          all(h$longitude > 106 & h$longitude < 107), all(h$latitude > 10 & h$latitude < 11))
# Match to the nearest motor road before grouping classes. A nearby service
# road must be allowed to win even though it is outside the contrast.
match_roads <- function(r, city, crs) {
  stopifnot(n_distinct(r$day) == n_distinct(r$date),
            nrow(distinct(r, date, day)) == n_distinct(r$day))
  roads <- read_sf(file.path("data/rider/maps", paste0(city, ".gpkg"))) |>
    filter(highway %in% c("motorway", "trunk", "primary", "secondary", "tertiary",
                          "residential", "living_street", "service", "unclassified",
                          "road", "motorway_link", "trunk_link", "primary_link",
                          "secondary_link", "tertiary_link")) |>
    st_transform(crs)
  pts <- st_transform(st_as_sf(r, coords = c("longitude", "latitude"), crs = 4326), crs)
  near <- st_nearest_feature(pts, roads)
  distance <- as.numeric(st_distance(pts, roads[near, ], by_element = TRUE))
  mutate(r, city = city, osm_id = roads$osm_id[near], road_type = roads$highway[near],
         distance_m = distance, group = road_group(road_type), high = 100 * (max_db >= 85))
}
r <- bind_rows(match_roads(d, "delhi", 32643), match_roads(h, "hcmc", 32648))
arrow::write_parquet(r, file.path(out, "city_riders.parquet"))
print(count(r, city, road_type), n = 50)
print(r |> summarize(n = n(), med = median(distance_m), far = max(distance_m),
                     beyond = sum(distance_m > 25), .by = city))
daily <- function(data, cutoff) {
  data |> filter(distance_m <= cutoff) |> group_by(city) |>
    group_modify(function(.x, .y) paired(.x)) |> ungroup() |> mutate(cutoff_m = cutoff)
}
days <- bind_rows(lapply(c(10, 25, 50), function(k) daily(r, k)))
sizes <- r |> filter(distance_m <= 25, !is.na(group)) |>
  count(city, day, date, group) |> tidyr::pivot_wider(names_from = group, values_from = n,
                                                      names_prefix = "n_")
plot_days <- days |> filter(cutoff_m == 25) |>
  inner_join(sizes, by = c("city", "day"), relationship = "one-to-one", unmatched = c("error", "drop"))
write.csv(plot_days, file.path(out, "city_road_plot.csv"), row.names = FALSE)
write.csv(days, file.path(out, "city_road_days.csv"), row.names = FALSE)
stats <- days |> group_by(city, cutoff_m) |>
  group_modify(function(.x, .y) bind_cols(
    tibble(days = nrow(.x), major = mean(.x$major), local = mean(.x$local),
           positive = sum(.x$gap > 0)), estimate(.x))) |> ungroup()
print(stats)
write.csv(stats, file.path(out, "city_road_results.csv"), row.names = FALSE)
v <- c(Input = length(logs), Test = sum(exclusions$reason == "test"),
       Outside = sum(exclusions$reason == "out_of_range"), Kept = nrow(h),
       NoPhoto = sum(is.na(h$photo_sha256)), Dates = n_distinct(h$date),
       Legacy = mean(paired(mutate(filter(r, city == "delhi"), group = road_group(original_type)))$gap))
for (code in c("delhi", "hcmc")) {
  s <- filter(stats, city == code)
  p <- filter(s, cutoff_m == 25)
  stops <- filter(r, city == code, distance_m <= 25)
  values <- c(Days = p$days, Major = p$major, Local = p$local, Positive = p$positive,
              Gap = p$gap, Low = p$low, High = p$high,
              Near = s$gap[s$cutoff_m == 10], Far = s$gap[s$cutoff_m == 50],
              MajorN = sum(stops$group == "major", na.rm = TRUE),
              LocalN = sum(stops$group == "local", na.rm = TRUE))
  v <- c(v, setNames(values, paste0(code, names(values))))
}
num <- ifelse(grepl("Days$|N$|Positive$|^(Input|Test|Outside|Kept|NoPhoto|Dates)$", names(v)),
              sprintf("%.0f", v), sprintf("%.1f", v))
writeLines(sprintf("\\newcommand{\\rr%s}{%s}", names(v), num), "ms/roads.tex")
