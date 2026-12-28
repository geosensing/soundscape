library(dplyr, warn.conflicts = FALSE)
source("R/inputs.R")
source("R/analysis.R")
out <- "data/derived"
read_tab <- function(name) read.csv(file.path(out, paste0(name, ".csv")), na.strings = c("", "NA"))
save_tab <- function(data, name) readr::write_csv(data, file.path(out, paste0(name, ".csv")), na = "")
u <- read_tab("location_check")
clips <- filter(read_tab("clips"), count > 0)
x <- arrow::read_parquet(file.path(out, "frames.parquet"))
thresholds <- read_tab("thresholds")
d <- na.omit(x$decibel)
air <- arrow::read_parquet("data/rider/rider_stops.parquet") |> filter(field_reading)
r <- arrow::read_parquet(file.path(out, "riders.parquet")) |>
  mutate(high = 100 * peak, route = as.integer(sub("-.*", "", itinerary)),
         date = substr(timestamp, 1, 10), period = as.integer(substr(timestamp, 12, 13)) %/% 2)
reasons <- jsonlite::fromJSON("data/rider/readings.json")$exclusions$reason
pair <- filter(air, noise_id %in% r$stop_id)
models <- arrow::read_parquet("data/annotations/readings.parquet", col_select = "model")
model <- unique(models$model)
review <- arrow::read_parquet("data/annotations/validation.parquet") |> filter(!is.na(review_db))
stopifnot(length(model) == 1, !is.na(model), model %in% names(review))
reviewed <- review[[model]]
z <- filter(u, lat == 0)
good <- filter(u, location_status == "within_50m")
stopifnot(nrow(u) == 192, nrow(clips) == 190, length(d) == 11038, nrow(z) == 25,
          all(thresholds$at_least == vapply(thresholds$dB, function(k) sum(d >= k), 0)),
          nrow(distinct(r, route, day)) == n_distinct(r$route),
          nrow(distinct(r, date, day)) == n_distinct(r$day), n_distinct(r$day) == n_distinct(r$date))

check_plan <- function(r) {
  plan <- jsonlite::fromJSON(source_file("plan"))
  trips <- bind_rows(Map(function(day, trips) mutate(trips, day = day),
                         plan$days$day, plan$days$trips))
  stopifnot(all(paste(r$day, r$itinerary) %in%
                  with(trips, paste(day, paste(itineraryId, part, sep = "-")))))
  points <- read.csv(source_file("points"))
  distance <- function(lat, lon) {
    sqrt((111200 * outer(lat, points$lat, "-"))^2 + (97800 * outer(lon, points$lon, "-"))^2)
  }
  # A split itinerary can repeat its joining waypoint.
  visits <- unique(round(do.call(rbind, trips$coords), 6))
  matched <- distance(visits[, 1], visits[, 2]) < 1
  stopifnot(all(colSums(matched) == 1), all(rowSums(matched) == 1))
  near <- apply(distance(r$latitude, r$longitude), 1, min)
  list(Waypoints = nrow(points), NearPoint = sum(near <= 50), Routes = n_distinct(r$route),
       PlanRoutes = plan$uniqueItineraries, WayMedian = median(near))
}

daily <- paired(r)
counts <- r |> filter(!is.na(group)) |> count(day, date, group) |>
  tidyr::pivot_wider(names_from = group, values_from = n, names_glue = "{group}_n")
save_tab(left_join(daily, counts, by = "day") |> select(day, local, major, gap, local_n, major_n, date), "days")
major <- filter(r, group == "major")
home <- filter(r, group == "local")
values <- c(list(
  Typical = median(d), Lo = quantile(d, .25), Hi = quantile(d, .75),
  Clips = nrow(clips), Total = nrow(u), Frames = nrow(x), Valid = length(d),
  AnyPeak = sum(clips$n85 > 0), Repeated = sum(clips$run85), Loud = sum(clips$median >= 80),
  Peaks = sum(d >= 85), FramePct = thresholds$pct_readable[thresholds$dB == 85],
  RoadN = nrow(major), RoadHits = sum(major$peak), RoadPct = mean(major$high),
  HomeN = nrow(home), HomeHits = sum(home$peak), HomePct = mean(home$high),
  Days = nrow(daily), Higher = sum(daily$gap > 0),
  FilteredRoad = mean(major$high[!major$traffic]), FilteredHome = mean(home$high[!home$traffic]),
  Stops = nrow(r), RiderN = nrow(r) + length(reasons), RiderPeak = sum(r$peak),
  RiderPct = mean(r$high), MaxMed = median(r$max_db), Missing = sum(reasons == "missing"),
  Inverted = sum(reasons == "inverted"), Duplicates = sum(reasons == "duplicate"),
  EqMean = mean(clips$energy_db), EqDrop = mean(clips$energy_without_100),
  EqHigh = 100 * mean(clips$energy_db >= 80),
  EqMiddle = 100 * mean(clips$energy_db >= 70 & clips$energy_db < 80),
  Extreme = sum(d >= 100), ClipLength = median(u$Duration), Minutes = sum(u$Duration) / 60,
  Fast = sum(u$VideoFrameRate == 100), Slow = sum(u$VideoFrameRate == 50),
  Dates = n_distinct(substr(u$ts, 1, 10)), Blanks = sum(x$status == "display_unreadable"),
  Outside = sum(x$status == "out_of_range"), LowBound = median(coalesce(x$decibel, 30)),
  HighBound = median(coalesce(x$decibel, 130)), HighCoverage = sum(clips$coverage >= .8),
  CleanMed = median(clips$median[clips$coverage >= .8]), Review = nrow(review),
  Overlap = sum(!is.na(reviewed)), Close = sum(abs(reviewed - review$review_db) <= 1, na.rm = TRUE),
  AirN = nrow(air), PM = median(air$pm25), Pairs = nrow(pair),
  Rho = sprintf("%.2f", cor(pair$pm25, pair$noise_max_db, method = "spearman")),
  Zeros = nrow(z), Near = sum(z$dist <= 50), Far = sum(z$dist > 50),
  Distance = median(z$dist), Lag = median(z$lag), Matches = sum(!is.na(u$noise_id)),
  Checked = nrow(good), Stadium = sum(round(u$lat, 4) == 28.5799),
  MainMed = median(filter(good, group == "major")$db),
  ResMed = median(filter(good, group == "local")$db),
  MainCount = sum(good$group == "major", na.rm = TRUE), ResCount = sum(good$group == "local", na.rm = TRUE)
), check_plan(r), list(Traffic = sum(r$traffic),
  FilterGap = road_fe(filter(r, !traffic))$gap))
format_value <- function(value) {
  stopifnot(length(value) == 1, !is.na(value))
  if (is.character(value)) return(value)
  formatC(value, format = "f", digits = if (is.integer(value)) 0 else 1, big.mark = ",")
}
writeLines(sprintf("\\newcommand{\\dn%s}{%s}", names(values), vapply(values, format_value, "")),
           "ms/values.tex")
