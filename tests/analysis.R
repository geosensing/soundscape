source("tests/public.R")

# Independently reconstruct the two main denominators and the 20-second
# comparison from annotation records, without the generated clip table.
city_results <- read.csv("data/derived/city_results.csv")
false_peaks <- read.csv("data/annotations/false_peaks.csv")
stopifnot(nrow(false_peaks) == 46, !anyDuplicated(false_peaks[c("video_id", "frame_number")]),
          all(false_peaks$read_db >= 85), all(false_peaks$reason %in% c("changing", "startup")))
corrected <- 0
loud_read <- 0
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
  loud_read <- loud_read + sum(db >= 85, na.rm = TRUE)
  # Match on elapsed time here because the pipeline matches on frame number.
  id <- if (city == "Delhi") key else m$video_id
  wrong <- false_peaks[false_peaks$city == if (city == "Delhi") "delhi" else "hcmc", ]
  if (city != "Delhi") wrong$video_id <- sub("_[0-9a-f]{8}$", "", wrong$video_id)
  for (j in seq_len(nrow(wrong))) {
    at <- which(id == wrong$video_id[j] & abs(seconds - wrong$second[j]) < 1e-6)
    stopifnot(length(at) == 1, db[at] == wrong$read_db[j])
    db[at] <- NA
    corrected <- corrected + 1
  }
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
stopifnot(corrected == nrow(false_peaks),
          all(sprintf("\\newcommand{\\city%s}{%s}", c("LoudRead", "FalsePeaks", "StartUp"),
                      c(loud_read, corrected, sum(false_peaks$reason == "startup"))) %in%
                readLines("ms/cities.tex")))

source("R/inputs.R")
source("R/rider.R")
stopifnot(all(is_test(c("Test 1.4", "1.4 test", "TEST!", "trial"), c("", "", "", "Test"))),
          !any(is_test(c("latest", "contest", "", NA), "")))
# Test rows cannot take priority over a field record with the same photograph.
two <- list(list(id = "t", note = "test", captured_at = "1"),
            list(id = "r", note = "", captured_at = "2", min_db = 60, max_db = 90))
stopifnot(identical(screen_riders(two, function(x) "same")$keep, c(FALSE, TRUE)))
raw <- jsonlite::fromJSON("data/rider/hcmc/noise.json")
used <- arrow::read_parquet("data/derived/city_riders.parquet")
settings <- read.csv("data/annotations/meter_settings.csv")
stopifnot(!anyDuplicated(settings$stop_id),
          all(settings$setting == ifelse(settings$city == "delhi", "slow", "fast")),
          all(settings$stop_id[settings$city == "hcmc"] %in% raw$id))
ex <- read.csv("data/derived/hcmc/rider_exclusions.csv")
test_ids <- raw$id[is_test(raw$note, raw$title)]
stopifnot(length(test_ids) == 15, setequal(test_ids, ex$id[ex$reason == "test"]),
          !any(ex$id %in% used$stop_id), !anyDuplicated(used$stop_id),
          setequal(raw$id, c(ex$id, used$stop_id[used$city == "hcmc"])))
# Recover the marked traffic stops from the original notes, not the saved flag.
del <- jsonlite::fromJSON("data/rider/export-2026-05-24/manifest.json")$noise_logs
notes <- ifelse(is.na(del$note), "", del$note)
flagged <- del$id[grepl("traffic (stop|jam)", notes, ignore.case = TRUE)]
stopifnot(setequal(used$stop_id[used$traffic], intersect(flagged, used$stop_id)),
          sum(used$traffic) == 99, !any(used$traffic[used$city == "hcmc"]))
kept <- subset(used, !stop_id %in% flagged)
reported <- read.csv("data/derived/city_road_results.csv")
for (i in seq_len(nrow(reported))) {
  z <- reported[i, ]
  a <- subset(kept, city == z$city & distance_m <= z$cutoff_m)
  gaps <- sapply(split(a, a$date), function(k) {
    major <- k$road_type %in% c("trunk", "primary", "secondary")
    residential <- k$road_type == "residential"
    100 * (mean(k$max_db[major] >= 85) - mean(k$max_db[residential] >= 85))
  })
  weights <- sapply(split(a, a$date), function(k) {
    m <- sum(k$road_type %in% c("trunk", "primary", "secondary"))
    h <- sum(k$road_type == "residential")
    m * h / (m + h)
  })
  stopifnot(sum(is.finite(gaps)) == z$days,
            abs(weighted.mean(gaps, weights, na.rm = TRUE) - z$gap) < 1e-8)
}

members <- arrow::read_parquet("data/derived/site_members.parquet")
locations <- read.csv("data/derived/locations.csv")
for (k in c(0, 10, 25, 50)) {
  m <- subset(members, diameter == k)
  stopifnot(!anyDuplicated(m$stop_id), setequal(m$stop_id, used$stop_id),
            !anyNA(m$site), !anyNA(m$latitude), !anyNA(m$longitude))
  m <- subset(m, !stop_id %in% flagged)
  for (s in split(m, interaction(m$city, m$site, drop = TRUE))) {
    row <- subset(locations, diameter == k & city == s$city[1] & site == s$site[1])
    stopifnot(nrow(row) == 1, row$peak == max(s$max_db), row$visits == nrow(s))
    if (nrow(s) > 1) {
      stopifnot(k > 0, max(geodist::geodist(s[c("longitude", "latitude")],
                                           measure = "geodesic")) <= k)
    }
  }
}
stopifnot(sum(locations$diameter == 0) == nrow(kept),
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
on_video <- aggregate(max_db ~ stop_id, merge(links, clips[c("video_id", "max_db")], by = "video_id"), max)
for (measure in c("video", "log")) for (code in c("delhi", "hcmc")) {
  records <- if (code == "delhi") del else raw
  z <- subset(kept, city == code & distance_m <= 25 & !is.na(group))
  if (measure == "video") z <- subset(z, stop_id %in% on_video$stop_id)
  a <- records[match(z$stop_id, records$id), ]
  peak <- if (measure == "video") on_video$max_db[match(z$stop_id, on_video$stop_id)] else a$max_db
  hour <- as.integer(substr(a$captured_at, 12, 13))
  minute <- as.integer(substr(a$captured_at, 15, 16))
  local_minutes <- hour * 60 + minute + if (code == "delhi") 330 else 420
  blocks <- list(rep(1, nrow(z)), paste(a$itinerary_id, a$part), local_minutes %/% 120)
  table <- comparisons[comparisons$city == code & comparisons$measure == measure, ]
  rows <- if (measure == "video") c(1:6, 8) else 1:8
  stopifnot(nrow(table) == length(rows), all(z$max_db == a$max_db), all(z$min_db == a$min_db))
  for (r in seq_along(rows)) {
    i <- rows[r]
    y <- if (i == 7) a$min_db else if (i == 8) peak else
      100 * (peak >= c(85, 85, 85, 85, 80, 90)[i])
    # Remove stratum means directly. With strata nested in dates, the CR2
    # adjustment for each date uses its share of the residual road variation.
    block <- blocks[[if (i %in% 2:3) i else 1]]
    g <- interaction(z$date, block, drop = TRUE)
    major <- as.numeric(z$road_type %in% c("trunk", "primary", "secondary"))
    k <- pmin(ave(major, g, FUN = sum), ave(1 - major, g, FUN = sum)) >= 1 + (i == 4)
    x <- (major - ave(major, g))[k]
    residual <- (y - ave(y, g))[k]
    beta <- sum(x * residual) / sum(x^2)
    weight <- tapply(x^2, z$date[k], sum) / sum(x^2)
    score <- tapply(x * (residual - x * beta), z$date[k], sum) / sum(x^2)
    se <- sqrt(sum(score^2 / (1 - weight)))
    projection <- (diag(as.vector(weight)) - outer(weight, weight)) /
      sqrt(outer(1 - weight, 1 - weight))
    df <- 1 / sum(projection^2)
    margin <- qt(.975, df) * se
    stopifnot(length(weight) == table$days[r], sum(k) == table$stops[r],
              abs(beta - table$gap[r]) < 1e-8, abs(se - table$se[r]) < 1e-8,
              abs(df - table$df[r]) < 1e-8,
              abs(beta - margin - table$low[r]) < 1e-8,
              abs(beta + margin - table$high[r]) < 1e-8)
  }
}
field <- arrow::read_parquet("data/derived/field_frames.parquet")
# Cross-check pooled stop counts against the full-clip summaries, including repeat clips.
counts <- aggregate(cbind(readable, high) ~ stop_id, merge(links, clips, by = "video_id"), sum)
stops <- read.csv("data/derived/stops.csv")
stopifnot(!anyDuplicated(stops$stop_id), setequal(stops$stop_id, counts$stop_id[counts$readable > 0]))
counts <- counts[match(stops$stop_id, counts$stop_id), ]
stopifnot(all(stops$readable == counts$readable), all(stops$at85 == counts$high),
          all((stops$at85 > 0) == (stops$loudest >= 85)))
values <- readLines("ms/comparisons.tex")
samples <- merge(links, subset(field, !is.na(db)), by = "video_id")
for (code in c("delhi", "hcmc")) {
  z <- subset(stops, city == code & loudest >= 85)
  raw <- subset(samples, stop_id %in% z$stop_id)
  db <- split(raw$db, raw$stop_id)
  centers <- vapply(db, median, numeric(1))
  rates <- vapply(db, function(x) mean(x >= 85), numeric(1))
  check <- c(PeakTypical = sprintf("%.1f", median(centers)),
             PeakShare = sprintf("%.1f", 100 * median(rates)),
             OnceCount = sum(counts$high[stops$city == code] == 1),
             HighCount = sum(centers >= 85))
  stopifnot(length(db) == nrow(z),
            all(sprintf("\\newcommand{\\both%s%s}{%s}", code, names(check), check) %in% values))
}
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

# Reconstruct both panels from the original mapped visits and site identifiers.
curves <- read.csv("data/derived/road_curves.csv")
counts <- read.csv("data/derived/road_locations.csv")
stopifnot(nrow(curves) == 328, nrow(counts) == 6)
films <- read.csv("data/derived/video_locations.csv")
for (code in c("delhi", "hcmc")) {
  a <- subset(members, city == code & diameter == 25 & !stop_id %in% flagged)
  by_site <- split(a, a$site)
  classes <- vapply(by_site, function(s) {
    if (any(s$distance_m > 25)) return("other")
    if (all(s$road_type == "residential")) return("local")
    if (all(s$road_type %in% c("trunk", "primary", "secondary"))) return("major")
    "other"
  }, "")
  maxima <- vapply(by_site, function(s) max(s$max_db), 0)
  seen <- vapply(by_site, function(s) max(-Inf, on_video$max_db[on_video$stop_id %in% s$stop_id]), 0)
  for (g in c("local", "major", "other")) {
    v <- maxima[classes == g]
    row <- subset(counts, city == code & road == g)
    stopifnot(nrow(row) == 1, length(v) == row$n, sum(v >= 85) == row$hits)
    film <- subset(films, city == code & road == g)
    s <- seen[classes == g]
    stopifnot(nrow(film) == 1, sum(is.finite(s)) == film$n, sum(s >= 85) == film$hits,
              sum(v[is.finite(s)] >= 85) == film$log_hits)
    if (g == "other") next
    for (measure in c("log", "video")) {
      w <- if (measure == "log") v else s[is.finite(s)]
      pts <- curves[curves$city == code & curves$road == g & curves$measure == measure, ]
      stopifnot(identical(pts$level, 65:105),
                max(abs(pts$share - sapply(65:105, function(k) 100 * mean(w >= k)))) < 1e-8)
    }
  }
}

# Every surveyed location contributes once, including other and unmatched roads.
for (code in c("delhi", "hcmc")) {
  z <- subset(counts, city == code)
  raw_sites <- subset(locations, city == code & diameter == 25)
  stopifnot(sum(z$n) == nrow(raw_sites), sum(z$hits) == sum(raw_sites$peak >= 85))
  command <- sprintf("\\newcommand{\\loc%sSitePct}{%.1f}", code, 100 * sum(z$hits) / sum(z$n))
  stopifnot(command %in% readLines("ms/locations.tex"))
}

# Reweight individual locations to the mapped mix without the class table or model.
km <- read.csv("data/derived/road_length.csv")
strata <- read.csv("data/derived/post_strata.csv")
major_tags <- c("trunk", "primary", "secondary")
collapse <- function(tag) ifelse(tag %in% major_tags, "major",
  ifelse(tag %in% c("residential", "tertiary", "service"), tag, "rest"))
stopifnot(nrow(strata) == 15)
for (i in seq_len(nrow(strata))) {
  row <- strata[i, ]
  a <- subset(members, city == row$city & diameter == 25)
  if (row$stops != "every") a <- subset(a, !stop_id %in% flagged)
  if (row$stops == "video") {
    a <- subset(a, stop_id %in% on_video$stop_id)
    a$max_db <- on_video$max_db[match(a$stop_id, on_video$stop_id)]
  }
  a <- a[order(-a$max_db), ]
  a <- a[!duplicated(a$site), ]
  weight <- rep(1, nrow(a))
  if (row$weights != "surveyed") {
    roads <- subset(km, city == row$city & (row$weights == "service" | highway != "service"))
    a <- subset(a, distance_m <= 25 & collapse(road_type) %in% collapse(roads$highway))
    lengths_km <- tapply(roads$km, collapse(roads$highway), sum)
    weight <- as.vector(lengths_km[collapse(a$road_type)] / table(collapse(a$road_type))[collapse(a$road_type)])
  }
  stopifnot(nrow(a) == row$locations, row$low < row$estimate, row$estimate < row$high,
            abs(100 * sum(weight * (a$max_db >= 85)) / sum(weight) - row$estimate) < 1e-8)
}

# Recount Delhi with the marked traffic stops for the appendix.
a <- subset(members, city == "delhi" & diameter == 25)
peaks <- tapply(a$max_db, a$site, max)
for (g in c("", "major", "local")) {
  tags <- if (g == "major") major_tags else "residential"
  p <- if (nzchar(g)) peaks[tapply(a$distance_m <= 25 & a$road_type %in% tags, a$site, all)] else peaks
  check <- c(Sites = length(p), Hits = sum(p >= 85), Pct = sprintf("%.1f", 100 * mean(p >= 85)))
  stopifnot(all(sprintf("\\newcommand{\\bothdelhiEvery%s%s}{%s}", g, names(check), check) %in%
                  readLines("ms/comparisons.tex")))
}

# Riders in Ho Chi Minh City never logged more stops in a day than the plan listed.
listed <- jsonlite::fromJSON(source_file("hcmc_plan"))$days
logged <- table(arrow::read_parquet("data/derived/city_riders.parquet") |> subset(city == "hcmc", day))
stopifnot(all(logged <= listed$stopCount[match(names(logged), listed$day)]))

# Match the appendix counter to the section containing each labeled exhibit.
tex <- readLines("ms/soundscape.tex")
aux <- readLines("ms/soundscape.aux")
appendix <- tex[seq.int(match("\\appendix", tex), length(tex))]
section_id <- cumsum(startsWith(appendix, "\\section{"))
for (i in which(grepl("\\\\label\\{(fig|tab):", appendix))) {
  label <- sub(".*\\\\label\\{([^}]+)\\}.*", "\\1", appendix[i])
  prefix <- sprintf("\\newlabel{%s}{{%s", label, LETTERS[section_id[i]])
  stopifnot(sum(startsWith(aux, prefix)) == 1)
}

# Integrate from each adjacent pair independently of the midpoint implementation.
elapsed <- read.csv("data/derived/duration.csv")
lengths_s <- c(setNames(read.csv("data/derived/location_check.csv")$Duration,
                        read.csv("data/derived/location_check.csv")$video_id))
hc <- unique(as.data.frame(arrow::read_parquet("data/derived/hcmc/frames.parquet"))[
  c("video_id", "video_duration_sec")])
lengths_s <- c(lengths_s, setNames(hc$video_duration_sec, hc$video_id))
for (suffix in c("", "_1s")) {
  x <- merge(field, links, by = "video_id")
  if (nzchar(suffix)) x <- subset(x, second %% 1 == 0)
  verify <- lapply(split(x, x$video_id), function(v) {
    v <- v[order(v$second), ]
    end <- lengths_s[[v$video_id[1]]]
    integrate_flag <- function(y) {
      sum(diff(v$second) * (head(y, -1) + tail(y, -1)) / 2) +
        (end - max(v$second)) * tail(y, 1)
    }
    flags <- na.omit(v$db) >= 85
    data.frame(stop_id = v$stop_id[1], length_s = end,
               seconds85 = integrate_flag(!is.na(v$db) & v$db >= 85),
               unknown = integrate_flag(is.na(v$db)),
               returns = max(0, sum(diff(c(FALSE, flags)) == 1) - 1))
  })
  sums <- aggregate(. ~ stop_id, do.call(rbind, verify), sum)
  sums <- sums[match(elapsed$stop_id, sums$stop_id), ]
  for (k in names(sums)[-1]) {
    stopifnot(all(abs(sums[[k]] - elapsed[[paste0(k, suffix)]]) < 1e-7))
  }
}

# Check what the text says in words about the results.
video <- subset(comparisons, measure == "video" & city == "delhi")
steady <- subset(comparisons, !(measure == "video" & city == "delhi"))
stopifnot(all(video$low < 0), all(video$high > 0), all(steady$low > 0))
for (z in split(comparisons, comparisons$measure)) {
  z <- z[z$city == "delhi", ]
  stopifnot(all(z$gap[2:3] > z$gap[1]))
}
shares <- setNames(films$pct, paste(films$city, films$road))
stopifnot(abs(shares[["hcmc major"]] - 75) < 5, abs(shares[["hcmc local"]] - 25) < 5)
on_film <- subset(strata, stops == "video")
base <- subset(on_film, weights == "surveyed")
stopifnot(all(abs(on_film$estimate - base$estimate[match(on_film$city, base$city)]) < 4))
stops <- read.csv("data/derived/stops.csv")
for (code in c("delhi", "hcmc")) {
  z <- subset(stops, city == code)
  loud <- elapsed$stop_id %in% z$stop_id[z$loudest >= 85]
  stopifnot(median(z$loudest) < 85, abs(mean(elapsed$returns[loud] > 0) - .5) < .1,
            median(locations$peak[locations$city == code & locations$diameter == 25]) < 85)
}
stopifnot(abs(mean(stops$loudest[stops$city == "delhi"] >= 85) - .4) < .02)
ahead <- with(subset(curves, measure == "video"), tapply(share, list(level, city, road), sum))
stopifnot(all(ahead[, "hcmc", "major"] > ahead[, "hcmc", "local"]),
          max(abs(ahead[as.character(85:105), "delhi", "major"] - ahead[as.character(85:105), "delhi", "local"])) < 10.5)

# Every table in the paper is generated.
stopifnot(!any(grepl("begin{tabular}", readLines("ms/soundscape.tex"), fixed = TRUE)))
rounded <- readLines("tabs/duration.tex")
for (k in list(c("Median time at or above", "seconds85"), c("Median recording length", "length_s"))) {
  mid <- sapply(c("delhi", "hcmc"), function(code) median(elapsed[elapsed$city == code & elapsed$at85 > 0, k[2]]))
  stopifnot(sum(startsWith(rounded, k[1]) &
                  grepl(paste(sprintf("%.1f", mid), collapse = " & "), rounded, fixed = TRUE)) == 1)
}
