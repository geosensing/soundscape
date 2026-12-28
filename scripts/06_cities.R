library(dplyr, warn.conflicts = FALSE)

root <- "data/derived"
delhi <- arrow::read_parquet(file.path(root, "frames.parquet"))
hcmc <- arrow::read_parquet(file.path(root, "hcmc/frames.parquet"))
stopifnot(nrow(delhi) == 12728, nrow(hcmc) == 14203, !any(hcmc$status == "pending"),
          all(hcmc$model == "gpt-6.3-astra"))
omit <- read.csv(file.path(root, "hcmc/video_exclusions.csv"))
hcmc <- anti_join(hcmc, omit, by = "video_id")
x <- bind_rows(
  transmute(delhi, city = "Delhi", video_id, frame_number, fps = VideoFrameRate, db = decibel),
  transmute(hcmc, city = "Ho Chi Minh City", video_id, frame_number, fps = video_fps, db)
)
stopifnot(!anyDuplicated(x[c("city", "video_id", "frame_number")]),
          all(x$fps > 0), all(is.na(x$db) | between(x$db, 30, 130)))
x <- mutate(x, second = frame_number / fps)
# Some frames caught the display between two numbers, or in its start-up test, and
# were read as loud. The true level is unknown, so treat them as unreadable.
false_peaks <- read.csv("data/annotations/false_peaks.csv")
hit <- match(paste(false_peaks$video_id, false_peaks$frame_number), paste(x$video_id, x$frame_number))
stopifnot(!anyNA(hit), !anyDuplicated(hit), abs(x$db[hit] - false_peaks$read_db) < 1e-6,
          false_peaks$read_db >= 85)
loud_read <- sum(x$db >= 85, na.rm = TRUE)
x$db[hit] <- NA
source("R/analysis.R")
arrow::write_parquet(x, file.path(root, "field_frames.parquet"))
summarize_clips <- function(data) {
  data |>
    group_by(city, video_id) |>
    summarize(samples = n(), readable = sum(!is.na(db)), high = sum(db >= 85, na.rm = TRUE),
              max_db = if (any(!is.na(db))) max(db, na.rm = TRUE) else NA_real_,
              typical = median(db, na.rm = TRUE), energy = energy_level(db),
              trimmed = energy_level(db[!is.na(db) & db < 100]), .groups = "drop")
}
all_clips <- summarize_clips(x)
seconds <- summarize_clips(filter(x, second %% 1 == 0))
first20 <- summarize_clips(filter(x, second %in% 0:19))
stopifnot(nrow(all_clips) == 472 - nrow(omit), all(seconds$samples > 0),
          nrow(first20) == nrow(all_clips), all(first20$samples <= 20))
fixed <- filter(first20, samples == 20, readable >= 16)
strict <- filter(fixed, readable == 20)
# Reuse the same clips to distinguish selection, sampling interval and length.
same <- function(data) semi_join(data, fixed, by = c("city", "video_id"))
clip_sets <- list(full = all_clips, per_second = seconds, selected = same(all_clips),
                  selected_seconds = same(seconds), first20 = fixed, complete = strict)
summarize_schedule <- function(data) {
  data |>
    filter(readable > 0) |>
    group_by(city) |>
    summarize(clips = n(), hits = sum(high > 0), clip_pct = 100 * hits / clips,
              displays = sum(readable), loud = sum(high), display_pct = 100 * loud / displays,
              equal_pct = 100 * mean(high / readable), per_hit = loud / hits,
              typical_db = median(typical), .groups = "drop")
}
tab <- bind_rows(lapply(clip_sets, summarize_schedule), .id = "schedule")
write.csv(bind_rows(clip_sets, .id = "schedule"), file.path(root, "city_clips.csv"), row.names = FALSE)
write.csv(tab, file.path(root, "city_results.csv"), row.names = FALSE)
print(as.data.frame(tab))

fmt <- function(x) format(x, big.mark = ",", trim = TRUE, scientific = FALSE)
one <- function(x) sprintf("%.1f", x)
values <- c()
for (i in seq_len(nrow(tab))) {
  r <- tab[i, ]
  tag <- paste0(if (r$city == "Delhi") "Delhi" else "Hcmc",
                c(full="Full", per_second="Seconds", selected="Selected",
                  selected_seconds="Matched", first20="Fixed", complete="Clear")[[r$schedule]])
  v <- with(r, c(N = fmt(clips), Hits = fmt(hits), Pct = one(clip_pct),
                 Read = fmt(displays), High = fmt(loud), Share = one(display_pct),
                 PerHit = one(per_hit), Equal = one(equal_pct), Median = one(typical_db)))
  values <- c(values, setNames(v, paste0(tag, names(v))))
}
d <- read.csv("data/derived/location_check.csv")
h <- anti_join(read.csv("data/hcmc/exif_metadata.csv"), omit, by = "video_id")
stopifnot(setequal(d$video_id, delhi$video_id), setequal(h$video_id, hcmc$video_id))
# Count unreadable frames first as quiet and then as loud.
bound <- function(place, missing) {
  db <- x$db[x$city == place]
  one(100 * mean(ifelse(is.na(db), missing, db >= 85)))
}
values <- c(values, HcValid = fmt(sum(!is.na(hcmc$db))),
            HcBlank = fmt(sum(hcmc$status == "unreadable")),
            HcOutside = fmt(sum(hcmc$status == "out_of_range")),
            HcLocated = fmt(sum(!is.na(hcmc$db) & !is.na(hcmc$gps_lat))),
            HcMedian = one(median(hcmc$db, na.rm = TRUE)),
            HcLength = one(median(h$video_duration_sec)),
            HcMin = one(min(h$video_duration_sec)), HcMax = one(max(h$video_duration_sec)),
            HcLow = bound("Ho Chi Minh City", FALSE), HcHigh = bound("Ho Chi Minh City", TRUE),
            DelhiLow = bound("Delhi", FALSE), DelhiHigh = bound("Delhi", TRUE),
            LoudRead = fmt(loud_read), FalsePeaks = nrow(false_peaks),
            StartUp = sum(false_peaks$reason == "startup"),
            DelhiTimed = fmt(sum(first20$city == "Delhi" & first20$samples == 20)))
writeLines(sprintf("\\newcommand{\\city%s}{%s}", names(values), values), "ms/cities.tex")
