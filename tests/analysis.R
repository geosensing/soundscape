library(dplyr, warn.conflicts = FALSE)
source("R/analysis.R")
source("R/annotations.R")
for (path in list.files(c("R", "scripts"), "[.]R$", full.names = TRUE)) parse(path)

# Unequal stop counts and a day without residential stops expose accidental pooling.
data <- tibble(day = c(1, 1, 1, 2, 2, 3), group = c("major", "major", "local", "major", "local", "major"),
               high = c(100, 100, 0, 0, 100, 100))
by_day <- paired(data)
stopifnot(identical(by_day$gap, c(100, -100)), estimate(by_day)$gap == 0,
          abs(estimate(by_day)$high - 100 * qt(.975, 1)) < 1e-8,
          is.na(energy_level(NA_real_)), abs(energy_level(c(60, 70)) - 67.40363) < 1e-5)
stopifnot(vote(c(70, 70, NA))["majority"] == 70,
          is.na(vote(c(70, 72, NA))["consensus"]),
          vote(c(70, 71, 72))["consensus"] == 71)

# Independently reconstruct the two main denominators and the 20-second
# comparison from annotation records, without the generated clip table.
city_results <- read.csv("data/derived/city_results.csv")
for (city in c("Delhi", "Ho Chi Minh City")) {
  if (city == "Delhi") {
    u <- arrow::read_parquet("data/annotations/readings.parquet")
    fps <- vapply(unique(u$video_id), function(id) {
      jsonlite::read_json(file.path("data/exif", paste0(id, "_exif.json")))$VideoFrameRate
    }, numeric(1))
    seconds <- u$frame_number / fps[u$video_id]
    key <- u$video_id
    db <- u$raw_db
  } else {
    u <- read.csv("data/annotations/hcmc/readings.csv")
    m <- read.csv("data/archives/hcmc/frame_metadata.csv")
    stopifnot(setequal(u$frame_filename, m$frame_filename))
    m <- m[match(u$frame_filename, m$frame_filename), ]
    excluded <- paste0("GX", c("012716", "012718", "012720", "012722", "012724",
                               "012727", "012730", "012732", "012736", "012738"))
    keep <- !m$video_name %in% excluded
    stopifnot(setequal(m$video_name[!keep], excluded))
    u <- u[keep, ]
    m <- m[keep, ]
    seconds <- m$timestamp_sec
    key <- m$drive_file_id
    db <- u$raw_db
  }
  db[!is.na(db) & (db < 30 | db > 130)] <- NA
  clips <- split(seq_along(db), key)
  eligible <- lapply(clips, function(idx) idx[match(0:19, seconds[idx])])
  for (schedule in c("full", "first20", "complete")) {
    idx <- if (schedule == "full") clips else Filter(function(j) {
      !anyNA(j) && sum(!is.na(db[j])) >= if (schedule == "complete") 20 else 16
    }, eligible)
    values <- lapply(idx, function(j) db[j][!is.na(db[j])])
    obs <- unlist(values)
    check <- city_results[city_results$city == city & city_results$schedule == schedule, ]
    stopifnot(nrow(check) == 1, check$clips == sum(lengths(values) > 0),
              check$hits == sum(vapply(values, function(v) any(v >= 85), logical(1))),
              check$loud == sum(obs >= 85), check$displays == length(obs))
  }
}

source("R/rider.R")
stopifnot(all(is_test(c("Test 1.4", "1.4 test", "TEST!", "trial"), c("", "", "", "Test"))),
          !any(is_test(c("latest", "contest", "", NA), "")))
# Test rows cannot take priority over a field record with the same photograph.
two <- list(list(id = "t", note = "test", captured_at = "1"),
            list(id = "r", note = "", captured_at = "2", min_db = 60, max_db = 90))
stopifnot(identical(screen_riders(two, function(x) "same")$keep, c(FALSE, TRUE)))
raw <- jsonlite::fromJSON("data/rider/hcmc/noise.json")
used <- arrow::read_parquet("data/derived/city_riders.parquet")
ex <- read.csv("data/derived/hcmc/rider_exclusions.csv")
test_ids <- raw$id[is_test(raw$note, raw$title)]
stopifnot(length(test_ids) == 15, setequal(test_ids, ex$id[ex$reason == "test"]),
          !any(ex$id %in% used$stop_id), !anyDuplicated(used$stop_id),
          setequal(raw$id, c(ex$id, used$stop_id[used$city == "hcmc"])))
reported <- read.csv("data/derived/city_road_results.csv")
for (i in seq_len(nrow(reported))) {
  z <- reported[i, ]
  a <- subset(used, city == z$city & distance_m <= z$cutoff_m)
  gaps <- sapply(split(a, a$date), function(k) {
    major <- k$road_type %in% c("trunk", "primary", "secondary")
    residential <- k$road_type == "residential"
    100 * (mean(k$max_db[major] >= 85) - mean(k$max_db[residential] >= 85))
  })
  stopifnot(sum(is.finite(gaps)) == z$days, abs(mean(gaps, na.rm = TRUE) - z$gap) < 1e-8)
}

members <- arrow::read_parquet("data/derived/site_members.parquet")
locations <- read.csv("data/derived/locations.csv")
for (k in c(0, 10, 25, 50)) {
  m <- subset(members, diameter == k)
  stopifnot(!anyDuplicated(m$stop_id), setequal(m$stop_id, used$stop_id),
            !anyNA(m$site), !anyNA(m$latitude), !anyNA(m$longitude))
  for (s in split(m, interaction(m$city, m$site, drop = TRUE))) {
    row <- subset(locations, diameter == k & city == s$city[1] & site == s$site[1])
    stopifnot(nrow(row) == 1, row$peak == max(s$max_db), row$visits == nrow(s))
    if (nrow(s) > 1) {
      stopifnot(k > 0, max(geodist::geodist(s[c("longitude", "latitude")],
                                           measure = "geodesic")) <= k)
    }
  }
}
stopifnot(sum(locations$diameter == 0) == nrow(used),
          !any(read.csv("data/derived/delhi/rider_exclusions.csv")$reason == "test"))
links <- read.csv("data/derived/video_stop_links.csv")
clips <- subset(read.csv("data/derived/city_clips.csv"), schedule == "full")
stopifnot(!anyDuplicated(links$video_id), all(links$stop_id %in% used$stop_id),
          all(links$video_id %in% clips$video_id))
matched <- merge(links, subset(members, diameter == 25), by = "stop_id")
linked <- merge(matched, clips[c("video_id", "max_db")], by = "video_id")
peaks <- aggregate(max_db.y ~ city + site, linked, max)
observed <- subset(locations, diameter == 25 & !is.na(video))
compared <- merge(observed, peaks, by = c("city", "site"))
stopifnot(nrow(compared) == nrow(observed), nrow(compared) == nrow(peaks),
          all(compared$video == compared$max_db.y))

# Rebuild the contrasts from dates and raw form fields without paired().
comparisons <- read.csv("data/derived/contrasts.csv")
del <- jsonlite::fromJSON("data/rider/export-2026-05-24/manifest.json")$noise_logs
for (code in c("delhi", "hcmc")) {
  records <- if (code == "delhi") del else raw
  z <- subset(used, city == code & distance_m <= 25 & !is.na(group))
  a <- records[match(z$stop_id, records$id), ]
  hour <- as.integer(substr(a$captured_at, 12, 13))
  minute <- as.integer(substr(a$captured_at, 15, 16))
  local_minutes <- hour * 60 + minute + if (code == "delhi") 330 else 420
  blocks <- list(rep(1, nrow(z)), paste(a$itinerary_id, a$part), local_minutes %/% 120)
  table <- subset(comparisons, city == code)
  stopifnot(nrow(table) == 8, all(z$max_db == a$max_db), all(z$min_db == a$min_db))
  for (i in 1:8) {
    y <- if (i == 7) a$min_db else if (i == 8) a$max_db else
      100 * (a$max_db >= c(85, 85, 85, 85, 80, 90)[i])
    idx <- split(seq_len(nrow(z)), z$date)
    day <- sapply(idx, function(j) {
      block <- blocks[[if (i %in% 2:3) i else 1]]
      gaps <- sapply(split(j, block[j]), function(k) {
        major <- z$road_type[k] %in% c("trunk", "primary", "secondary")
        if (min(sum(major), sum(!major)) < 1 + (i == 4)) return(NA_real_)
        mean(y[k[major]]) - mean(y[k[!major]])
      })
      mean(gaps, na.rm = TRUE)
    })
    day <- day[is.finite(day)]
    margin <- qt(.975, length(day) - 1) * sd(day) / sqrt(length(day))
    stopifnot(length(day) == table$days[i], abs(mean(day) - table$gap[i]) < 1e-8,
              abs(mean(day) - margin - table$low[i]) < 1e-8,
              abs(mean(day) + margin - table$high[i]) < 1e-8)
  }
}
# Check the direction claimed in Figure 1 over the displayed range only.
peaks <- subset(locations, diameter == 25)
for (k in 65:105) {
  rates <- tapply(peaks$peak >= k, peaks$city, mean)
  stopifnot(rates["delhi"] > rates["hcmc"])
}
field <- arrow::read_parquet("data/derived/field_frames.parquet")
win <- read.csv("data/derived/windows.csv")
single <- subset(links, !duplicated(stop_id) & !duplicated(stop_id, fromLast = TRUE))
timed <- merge(subset(field, second %in% 0:19), single, by = "video_id")
peaks <- sapply(split(timed$db, timed$stop_id), function(v) {
  if (length(v) == 20 && sum(!is.na(v)) >= 16) max(v, na.rm = TRUE) else NA_real_
})
for (i in seq_len(nrow(win))) {
  row <- win[i, ]
  z <- subset(used, city == row$city & group == row$group & distance_m <= 25)
  video <- peaks[z$stop_id]
  stopifnot(sum(!is.na(video)) == row$stops,
            abs(mean(video >= 85, na.rm = TRUE) * 100 - row$video) < 1e-8,
            abs(mean(z$max_db[!is.na(video)] >= 85) * 100 - row$logged) < 1e-8)
}
