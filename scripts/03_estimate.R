library(dplyr, warn.conflicts = FALSE)
source("R/inputs.R")
source("R/analysis.R")
out <- "data/derived"
read_tab <- function(name) read.csv(file.path(out, paste0(name, ".csv")), na.strings = "")
save_tab <- function(data, name) readr::write_csv(data, file.path(out, paste0(name, ".csv")), na = "")
u <- read_tab("location_check")
clips <- filter(read_tab("clips"), count > 0)
x <- arrow::read_parquet(file.path(out, "frames.parquet"))
thresholds <- read_tab("thresholds")
d <- na.omit(x$decibel)
air <- arrow::read_parquet("data/rider/rider_stops.parquet") |> filter(!exclude_laptop_photo)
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

daily <- paired(r)
counts <- r |> filter(!is.na(group)) |> count(day, date, group) |>
  tidyr::pivot_wider(names_from = group, values_from = n, names_glue = "{group}_n")
save_tab(left_join(daily, counts, by = "day") |> select(day, local, major, gap, local_n, major_n, date), "days")
loo <- (sum(daily$gap) - daily$gap) / (nrow(daily) - 1)
contrast <- function(comparison, by) {
  bind_cols(tibble(comparison, days = nrow(by), major = mean(by$major), local = mean(by$local)),
            estimate(by))
}
contrasts <- bind_rows(
  contrast("Maximum at least 85 dB", daily),
  contrast("Exclude traffic stops and jams", paired(filter(r, !traffic))),
  contrast("Compare within itineraries", paired(r, block = "route")),
  contrast("Within two-hour periods", paired(r, block = "period")),
  contrast("At least two stops per class", paired(r, minimum = 2)),
  contrast("Maximum at least 80 dB", paired(mutate(r, high = 100 * (max_db >= 80)))),
  contrast("Maximum at least 90 dB", paired(mutate(r, high = 100 * (max_db >= 90)))),
  contrast("Mean minimum (dB)", paired(r, "min_db")),
  contrast("Mean maximum (dB)", paired(r, "max_db"))
)
save_tab(contrasts, "contrasts")
print(contrasts)

linked <- filter(x, location_status == "within_50m")
join_stops <- function(data) {
  inner_join(data, select(r, stop_id, max_db, group, day), by = c("noise_id" = "stop_id"),
             relationship = "one-to-one", unmatched = c("error", "drop"))
}
stops <- linked |>
  group_by(noise_id, video_id) |>
  summarize(samples = n(), valid = sum(!is.na(decibel)), typical = median(decibel, na.rm = TRUE),
            average = mean(decibel, na.rm = TRUE), loudest = max(decibel, na.rm = TRUE),
            energy = energy_level(decibel), .groups = "drop") |>
  join_stops()
stopifnot(nrow(stops) == nrow(good), all(stops$valid > 0))
save_tab(stops, "stops")
labels <- c(typical = "Video median", average = "Video mean", energy = "Video energy average",
            loudest = "Video maximum", max_db = "Rider maximum")
stop_summary <- bind_rows(lapply(names(labels), function(key) {
  values <- stops[[key]]
  bind_cols(tibble(summary = labels[[key]], mean = mean(values), median = median(values),
                   reached = sum(values >= 85)), estimate(paired(stops, key)))
})) |> mutate(percent = 100 * reached / nrow(stops))
save_tab(stop_summary, "stop_summary")
extra <- estimate(paired(mutate(stops, excess = max_db - loudest), "excess"))

# Compare the first 20 seconds at one sample per second for either frame rate.
windows <- linked |>
  filter(elapsed_s < 20, elapsed_s %% 1 == 0) |>
  group_by(video_id, noise_id) |>
  filter(n() == 20, sum(!is.na(decibel)) >= 16) |>
  summarize(typical = median(decibel, na.rm = TRUE), video = max(decibel, na.rm = TRUE) >= 85,
            .groups = "drop") |>
  join_stops() |>
  mutate(logged = max_db >= 85)
window_summary <- windows |>
  filter(!is.na(group)) |>
  group_by(group) |>
  summarize(video = mean(video), n = n(), logged = mean(logged), typical = median(typical))
save_tab(window_summary, "windows")

major <- filter(r, group == "major")
home <- filter(r, group == "local")
mw <- filter(window_summary, group == "major")
hw <- filter(window_summary, group == "local")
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
), check_plan(r), list(
  VideoHigher = sum(stops$loudest > stops$max_db), VideoFive = sum(stops$loudest > stops$max_db + 5),
  TypicalGap = stop_summary$gap[1], AverageGap = stop_summary$gap[2], EnergyGap = stop_summary$gap[3],
  LoudestGap = stop_summary$gap[4], MaxdbGap = stop_summary$gap[5],
  Extra = extra$gap, ExtraLow = extra$low, ExtraHigh = extra$high,
  StopDays = nrow(paired(stops, "typical")), TypicalStop = median(stops$typical),
  AverageStop = mean(stops$average), MeanLoudest = mean(stops$loudest),
  TypicalLoudest = median(stops$loudest), FullStopMax = sum(stops$loudest >= 85),
  FullStopMed = sum(stops$typical >= 85), FullStopLogged = sum(stops$max_db >= 85),
  LOMin = min(loo), LOMax = max(loo), Gap = mean(daily$gap),
  MajorDay = mean(daily$major), LocalDay = mean(daily$local),
  Mixed = length(intersect(major$route, home$route)), Traffic = sum(r$traffic),
  Lower = contrasts$low[1], Upper = contrasts$high[1],
  MajorLogged = 100 * mw$logged, MajorWindow = mw$n, MajorTypical = mw$typical, MajorHigh = 100 * mw$video,
  HomeLogged = 100 * hw$logged, HomeWindow = hw$n, HomeTypical = hw$typical, HomeHigh = 100 * hw$video,
  PairWindows = nrow(windows), Discordant = sum(windows$video != windows$logged),
  ClipOnly = sum(windows$video & !windows$logged), RiderOnly = sum(!windows$video & windows$logged)
))
format_value <- function(value) {
  stopifnot(length(value) == 1, !is.na(value))
  if (is.character(value)) return(value)
  formatC(value, format = "f", digits = if (is.integer(value)) 0 else 1, big.mark = ",")
}
writeLines(sprintf("\\newcommand{\\dn%s}{%s}", names(values), vapply(values, format_value, "")),
           "ms/values.tex")
