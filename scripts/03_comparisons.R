library(dplyr, warn.conflicts = FALSE)
source("R/inputs.R")
source("R/rider.R")
source("R/analysis.R")
out <- "data/derived"
read_tab <- function(name) read.csv(file.path(out, paste0(name, ".csv")), na.strings = c("", "NA"))
save_tab <- function(data, name) readr::write_csv(data, file.path(out, paste0(name, ".csv")), na = "")

# Compare route parts because HCMC uses a single itinerary ID per day.
delhi <- jsonlite::fromJSON("data/rider/readings.json")$readings
hcmc <- jsonlite::fromJSON("data/rider/hcmc/noise.json")
keys <- bind_rows(
  tibble(stop_id = delhi$id, part = delhi$metadata$itinerary,
         time = delhi$timestamp),
  transmute(hcmc, stop_id = id, part = paste(itinerary_id, part, sep = "-"),
            time = format(as.POSIXct(captured_at, format = "%Y-%m-%dT%H:%M:%OS", tz = "UTC"),
                          "%Y-%m-%dT%H:%M:%S", tz = "Asia/Ho_Chi_Minh"))
)
every_stop <- arrow::read_parquet(file.path(out, "city_riders.parquet")) |>
  inner_join(keys, by = "stop_id", relationship = "one-to-one", unmatched = c("error", "drop")) |>
  mutate(period = as.integer(substr(time, 12, 13)) %/% 2,
         group = if_else(distance_m <= 25, group, NA_character_))
stopifnot(all(every_stop$date == substr(every_stop$time, 1, 10)))
all_stops <- filter(every_stop, !traffic)
links <- read_tab("video_stop_links")
frames <- arrow::read_parquet(file.path(out, "field_frames.parquet")) |>
  select(video_id, second, db) |>
  inner_join(links, by = "video_id", relationship = "many-to-one")
# Pool all readable samples from a visit before comparing it with another visit.
linked <- frames |> filter(!is.na(db)) |> group_by(stop_id) |>
  summarize(typical = median(db), average = mean(db), energy = energy_level(db),
            loudest = max(db), readable = n(), at85 = sum(db >= 85), .groups = "drop") |>
  inner_join(all_stops, by = "stop_id", relationship = "one-to-one",
             unmatched = c("error", "drop")) |>
  mutate(excess = max_db - loudest)
save_tab(select(linked, city, day, stop_id, group, typical, average, energy, loudest, max_db,
                readable, at85), "stops")
duration <- bind_rows(
  transmute(read_tab("location_check"), video_id, end = Duration),
  arrow::read_parquet(file.path(out, "hcmc/frames.parquet")) |>
    distinct(video_id, end = video_duration_sec)
)
recordings <- frames |>
  left_join(duration, by = "video_id", relationship = "many-to-one") |>
  arrange(video_id, second)
# A return requires an observed lower reading in the same recording.
time_above <- function(t, db, end) {
  stopifnot(length(t) == length(db), t[1] == 0, all(diff(t) > 0), end >= max(t))
  width <- diff(c(0, (head(t, -1) + tail(t, -1)) / 2, end))
  high <- db >= 85
  observed <- high[!is.na(high)]
  tibble(seconds85 = sum(width[which(high)]), unknown = sum(width[is.na(high)]),
         returns = max(0, sum(rle(observed)$values) - 1), length_s = end)
}
elapsed <- function(data) {
  data |> group_by(stop_id, video_id) |>
    reframe(time_above(second, db, first(end))) |>
    summarize(across(c(seconds85, unknown, returns, length_s), sum), .by = stop_id)
}
exposure <- elapsed(recordings) |>
  inner_join(elapsed(filter(recordings, second %% 1 == 0)), by = "stop_id",
             suffix = c("", "_1s"), relationship = "one-to-one", unmatched = "error") |>
  inner_join(select(linked, stop_id, city, at85), by = "stop_id", relationship = "one-to-one")
stopifnot(nrow(exposure) == nrow(linked), all((exposure$seconds85 > 0) == (exposure$at85 > 0)))
save_tab(exposure, "duration")
duration_summary <- filter(exposure, at85 > 0) |>
  summarize(stops = n(), once = sum(at85 == 1), again = sum(returns > 0), span = median(length_s),
            seconds = median(seconds85), unknown = median(unknown), .by = city)
save_tab(duration_summary, "duration_summary")
# Require one clip per visit to guarantee exactly one 20-second window.
fixed <- read_tab("city_clips") |> filter(schedule == "first20") |>
  select(video_id, video = max_db) |>
  inner_join(filter(links, n() == 1, .by = stop_id), by = "video_id", relationship = "one-to-one") |>
  inner_join(all_stops, by = "stop_id", relationship = "one-to-one") |>
  mutate(video_high = 100 * (video >= 85))
windows <- fixed |> filter(!is.na(group)) |>
  summarize(stops = n(), video = mean(video_high), logged = mean(high), .by = c(city, group))
save_tab(windows, "windows")
roads <- all_stops |> filter(!is.na(group)) |>
  summarize(stops = n(), hits = sum(high > 0), pct = mean(high), .by = c(city, group))
save_tab(roads, "city_roads")
contrast <- function(comparison, fit) bind_cols(tibble(comparison), fit)
sensitivity <- function(z, peak) {
  z <- mutate(z, peak = .data[[peak]], high = 100 * (peak >= 85))
  bind_rows(
    contrast("At least 85 dB", road_fe(z)),
    contrast("Within route parts", road_fe(z, block = "part")),
    contrast("Within two-hour periods", road_fe(z, block = "period")),
    contrast("Two or more stops per class", road_fe(z, minimum = 2)),
    contrast("At least 80 dB", road_fe(mutate(z, high = 100 * (peak >= 80)))),
    contrast("At least 90 dB", road_fe(mutate(z, high = 100 * (peak >= 90)))),
    contrast("Mean minimum (dB)", road_fe(z, "min_db")),
    contrast("Mean maximum (dB)", road_fe(z, "peak"))
  )
}
by_city <- function(z, peak) z |> group_by(city) |> group_modify(~ sensitivity(.x, peak)) |> ungroup()
# The minimum comes from the rider log, so it has no video counterpart.
contrasts <- bind_rows(video = by_city(linked, "loudest") |> filter(comparison != "Mean minimum (dB)"),
                       log = by_city(all_stops, "max_db"), .id = "measure")
save_tab(contrasts, "contrasts")
# A repeated location gets one vote. Never let the loudest visit choose its road class.
sites <- arrow::read_parquet(file.path(out, "site_members.parquet")) |>
  filter(diameter == 25, !traffic) |>
  mutate(road = case_when(distance_m <= 25 & !is.na(group) ~ group, TRUE ~ "other")) |>
  summarize(road = if (n_distinct(road) == 1) first(road) else "other",
            peak = max(max_db), video = max(c(video_max, -Inf), na.rm = TRUE), .by = c(city, site)) |>
  mutate(video = if_else(is.finite(video), video, NA_real_))
filmed <- filter(sites, !is.na(video))
site_counts <- sites |> summarize(n = n(), hits = sum(peak >= 85),
                                 pct = 100 * mean(peak >= 85), .by = c(city, road))
stopifnot(nrow(site_counts) == 6, all(site_counts$n > 0))
save_tab(site_counts, "road_locations")
film_counts <- filmed |> summarize(n = n(), hits = sum(video >= 85), pct = 100 * mean(video >= 85),
                                   log_hits = sum(peak >= 85), log_pct = 100 * mean(peak >= 85),
                                   .by = c(city, road))
stopifnot(nrow(film_counts) == 6)
save_tab(film_counts, "video_locations")
road_class <- function(x) case_when(
  !is.na(road_group(x)) ~ road_group(x),
  x %in% c("tertiary", "service") ~ x,
  TRUE ~ "other"
)

# Weight class shares by mapped length. The lengths are treated as known, so the
# interval reflects only variation in the readings, clustered by survey date.
post_stratify <- function(sites, km) {
  z <- filter(sites, class %in% km$class)
  stopifnot(!anyDuplicated(km$class), setequal(z$class, km$class))
  weight <- km$km[match(sort(km$class), km$class)] / sum(km$km)
  fit <- lm(high ~ 0 + factor(class, levels = sort(km$class)), data = z)
  ci <- clubSandwich::linear_contrast(fit, vcov = "CR2", cluster = z$date,
                                      contrasts = matrix(weight, nrow = 1),
                                      test = "Satterthwaite")
  tibble(locations = nrow(z), estimate = ci$Est, low = ci$CI_L, high = ci$CI_U)
}

# Correct the mix of road classes using each city's own mapped kilometers.
mapped <- read_tab("road_length") |> mutate(class = road_class(highway)) |>
  summarize(km = sum(km), .by = c(city, class))
class_sites <- function(visits, reading = "max_db") {
  visits |> mutate(class = if_else(distance_m <= 25, road_class(road_type), "unmatched")) |>
    summarize(class = if (n_distinct(class) == 1) first(class) else "unmatched",
              dates = n_distinct(date), date = first(date),
              peak = max(c(.data[[reading]], -Inf), na.rm = TRUE), high = 100 * (peak >= 85),
              .by = c(city, site)) |>
    filter(is.finite(peak))
}
visits <- arrow::read_parquet(file.path(out, "site_members.parquet")) |> filter(diameter == 25)
main_sites <- class_sites(filter(visits, !traffic))
every_site <- class_sites(filter(visits, city == "delhi"))
film_sites <- class_sites(filter(visits, !traffic), "video_max")
stopifnot(all(main_sites$dates == 1), all(every_site$dates == 1), all(film_sites$dates == 1))
road_mix <- main_sites |> summarize(n = n(), pct = mean(high), .by = c(city, class)) |>
  mutate(sample_pct = 100 * n / sum(n), .by = city) |>
  left_join(mutate(mapped, km_pct = 100 * km / sum(km), .by = city),
            by = c("city", "class"), relationship = "one-to-one")
save_tab(road_mix, "road_mix")
weighted <- function(sites) {
  bind_rows(lapply(split(sites, sites$city), function(z) {
    km <- filter(mapped, city == z$city[1])
    raw <- clubSandwich::conf_int(lm(high ~ 1, data = z), vcov = "CR2", cluster = z$date)
    bind_rows(surveyed = tibble(locations = nrow(z), estimate = raw$beta,
                                low = raw$CI_L, high = raw$CI_U),
              no_service = post_stratify(z, filter(km, class != "service")),
              service = post_stratify(z, km), .id = "weights") |> mutate(city = z$city[1])
  }))
}
post_strata <- bind_rows(video = weighted(film_sites), main = weighted(main_sites), every = weighted(every_site), .id = "stops")
save_tab(post_strata, "post_strata")
curves <- bind_rows(lapply(65:105, function(k) {
  bind_rows(video = transmute(filmed, city, road, peak = video), log = sites, .id = "measure") |>
    filter(road != "other") |>
    summarize(share = 100 * mean(peak >= k), .by = c(measure, city, road)) |> mutate(level = k)
}))
save_tab(curves, "road_curves")
labels <- c(typical = "Video median", average = "Video mean", energy = "Video energy average",
            loudest = "Video maximum", max_db = "Rider maximum")
stop_summary <- linked |> group_by(city) |> group_modify(function(z, key) {
  bind_rows(lapply(names(labels), function(k) {
    values <- z[[k]]
    bind_cols(tibble(summary = labels[[k]], mean = mean(values), median = median(values),
                     reached = sum(values >= 85), percent = 100 * mean(values >= 85)),
              contrast(k, road_fe(z, k)))
  }))
}) |> ungroup()
save_tab(stop_summary, "stop_summary")
full <- read_tab("city_clips") |> filter(schedule == "full", readable > 0)
# Photos whose display shows the setting that was unusual for the city.
settings <- read_tab("../annotations/meter_settings")
v <- c()
for (code in c("delhi", "hcmc")) {
  z <- filter(every_stop, city == code)
  m <- filter(linked, city == code)
  t <- filter(exposure, city == code, at85 > 0)
  loud <- filter(m, at85 > 0)
  w <- filter(fixed, city == code)
  f <- filter(full, city == if (code == "delhi") "Delhi" else "Ho Chi Minh City")
  plan <- jsonlite::fromJSON(source_file(if (code == "delhi") "plan" else "hcmc_plan"))
  trips <- bind_rows(Map(function(day, trips) mutate(trips, day = day),
                         plan$days$day, plan$days$trips))
  stopifnot(all(paste(z$day, z$part) %in% with(trips, paste(day, paste(itineraryId, part, sep = "-")))))
  points <- unique(do.call(rbind, trips$coords))
  near <- apply(geodist::geodist(z[c("longitude","latitude")], points[, 2:1],
                                 measure = "geodesic"), 1, min)
  extra <- road_fe(m, "excess")
  film_gap <- filter(contrasts, city == code, measure == "video", comparison == "At least 85 dB")
  log_gap <- road_fe(m)
  typical <- filter(stop_summary, city == code, summary == "Video median")
  peaks <- read_tab("locations") |> filter(city == code, diameter == 25) |> pull(peak)
  vals <- c(Band = sum(peaks >= 90 & peaks < 95), Next = sum(peaks >= 95 & peaks < 100),
            Near = sum(near[!z$traffic] <= 50), Distance = median(near[!z$traffic]), PointCount = sum(trips$stopCount),
            MarkedNearCount = sum(near[z$traffic] <= 50),
            Linked = nrow(m), Days = road_fe(m)$days, Video = sum(m$loudest >= 85),
            OnceCount = sum(loud$at85 == 1), PeakShare = median(100 * loud$at85 / loud$readable),
            Seconds = median(t$seconds85), Unknown = median(t$unknown), Span = median(t$length_s),
            ReturnCount = sum(t$returns > 0), UpperTime = median(t$seconds85 + t$unknown),
            SlowCount = sum(t$seconds85_1s > 0), SlowSeconds = median(t$seconds85_1s),
            SlowReturnCount = sum(t$returns_1s > 0),
            PeakTypical = median(loud$typical), HighCount = sum(loud$typical >= 85),
            FilmGap = film_gap$gap, FilmLow = film_gap$low, FilmHigh = film_gap$high,
            TypicalGap = typical$gap, TypicalLow = typical$low, TypicalHigh = typical$high,
            FilmLogGap = log_gap$gap, BothCount = sum(m$loudest >= 85 & m$max_db >= 85),
            FilmOnlyCount = sum(m$loudest >= 85 & m$max_db < 85),
            LogOnlyCount = sum(m$loudest < 85 & m$max_db >= 85),
            OddSettingCount = sum(settings$city == code & settings$stop_id %in% z$stop_id),
            Rider = sum(m$max_db >= 85), Above = sum(m$excess < -5),
            Gap = extra$gap, Low = extra$low, High = extra$high,
            Fixed = nrow(w), VideoOnly = sum(w$video_high > w$high),
            RiderOnly = sum(w$video_high < w$high), Energy = mean(f$energy),
            Trim = mean(f$trimmed, na.rm = TRUE), Middle = 100 * mean(f$energy >= 70 & f$energy < 80),
            Upper = 100 * mean(f$energy >= 80))
  for (g in c("major", "local")) {
    a <- filter(roads, city == code, group == g)
    b <- filter(windows, city == code, group == g)
    numbers <- c(Stops = a$stops, Hits = a$hits, Pct = a$pct,
                 Count = b$stops, VideoPct = b$video, LogPct = b$logged)
    vals <- c(vals, setNames(numbers, paste0(g, names(numbers))))
  }
  stopifnot(all(is.finite(vals)))
  for (g in c("major", "local", "other")) {
    row <- filter(site_counts, city == code, road == g)
    vals <- c(vals, setNames(c(row$n, row$hits, row$pct),
                             paste0(g, c("SiteCount", "SiteHits", "SitePct"))))
    row <- filter(film_counts, city == code, road == g)
    vals <- c(vals, setNames(c(row$n, row$hits, row$pct, row$log_hits, row$log_pct),
                             paste0(g, c("FilmCount", "FilmHits", "FilmPct", "FilmLogHits", "FilmLogPct"))))
  }
  major <- filter(road_mix, city == code, class == "major")
  vals <- c(vals, majorSampleShare = major$sample_pct, majorKmShare = major$km_pct)
  ints <- grepl("^(Band|Next|Near|Linked|Days|Video|Rider|Above|Fixed|VideoOnly|RiderOnly)$|Stops$|Hits$|Count$", names(vals))
  v <- c(v, setNames(ifelse(ints, sprintf("%.0f", vals), sprintf("%.1f", vals)), paste0(code, names(vals))))
}
every_values <- function(z) c(Sites = nrow(z), Hits = sum(z$peak >= 85),
                              Pct = sprintf("%.1f", mean(z$high)))
for (g in c("", "major", "local")) {
  a <- every_values(if (nzchar(g)) filter(every_site, class == g) else every_site)
  v <- c(v, setNames(a, paste0("delhiEvery", g, names(a))))
}
writeLines(sprintf("\\newcommand{\\both%s}{%s}", names(v), v), "ms/comparisons.tex")
