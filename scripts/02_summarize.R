library(dplyr, warn.conflicts = FALSE)

out <- "data/derived"
frames <- arrow::read_parquet(file.path(out, "frames.parquet"))
riders <- arrow::read_parquet(file.path(out, "riders.parquet"))

stopifnot(
  nrow(frames) == 12728,
  !anyDuplicated(frames$frame_path),
  !anyNA(frames$video_id),
  all((frames$status == "ok") == !is.na(frames$decibel)),
  all(frames$VideoFrameRate > 0)
)

# Each frame represents the same duration within a clip. Average energy before
# converting back to dB, leaving clips without readable displays in the inventory.
energy_level <- function(db) {
  if (all(is.na(db))) return(NA_real_)
  10 * log10(mean(10^(db / 10), na.rm = TRUE))
}

five_loud <- function(db) {
  runs <- rle(!is.na(db) & db >= 85)
  any(runs$values & runs$lengths >= 5)
}

clips <- frames |>
  group_by(video_id) |>
  summarize(
    size = n(),
    count = sum(!is.na(decibel)),
    median = median(decibel, na.rm = TRUE),
    max = if (count > 0) max(decibel, na.rm = TRUE) else NA_real_,
    energy_db = energy_level(decibel),
    energy_without_100 = energy_level(decibel[decibel < 100]),
    interval_s = 50 / first(VideoFrameRate),
    l10 = quantile(decibel, 0.9, na.rm = TRUE),
    l90 = quantile(decibel, 0.1, na.rm = TRUE),
    n85 = sum(decibel >= 85, na.rm = TRUE),
    run85 = five_loud(decibel),
    coverage = count / size,
    valid = all(diff(frame_number) == 50) & n_distinct(VideoFrameRate) == 1
  ) |>
  arrange(desc(median), video_id)
stopifnot(all(clips$valid))
clips <- select(clips, -valid)

readable <- filter(frames, !is.na(decibel))
db <- readable$decibel
seconds <- 50 / readable$VideoFrameRate
# Bound the share by assigning all missing displays below or above each cutoff.
thresholds <- tibble(dB = c(55, 65, seq(70, 100, 5))) |>
  mutate(
    at_least = vapply(dB, function(k) sum(db >= k), integer(1)),
    pct_readable = 100 * at_least / length(db),
    pct_low = 100 * at_least / nrow(frames),
    pct_high = 100 * (at_least + nrow(frames) - length(db)) / nrow(frames),
    pct_time = 100 * vapply(dB, function(k) sum(seconds[db >= k]), numeric(1)) / sum(seconds)
  )

roads <- riders |>
  filter(!is.na(road_type)) |>
  group_by(road_type) |>
  summarize(
    stops = n(),
    median_min = median(min_db, na.rm = TRUE),
    median_max = median(max_db, na.rm = TRUE),
    peaks = sum(peak),
    pct = 100 * peaks / stops
  )

write.csv(clips, file.path(out, "clips.csv"), row.names = FALSE, na = "")
write.csv(thresholds, file.path(out, "thresholds.csv"), row.names = FALSE)
write.csv(roads, file.path(out, "roads.csv"), row.names = FALSE)

print(summary(select(clips, energy_db, energy_without_100, l10, l90)))
print(quantile(db, c(.1, .25, .5, .75, .9, .95, .99)))
print(c(frames = nrow(frames), readable = length(db), clips = nrow(clips)))
print(c(
  energy_db = energy_level(db),
  excluding_100 = energy_level(db[db < 100]),
  energy_share_100 = sum(10^(db[db >= 100] / 10)) / sum(10^(db / 10))
))
usable <- filter(clips, count > 0)
print(c(
  at_least_70 = sum(usable$energy_db >= 70),
  from_70_to_below_80 = sum(usable$energy_db >= 70 & usable$energy_db < 80),
  at_least_80 = sum(usable$energy_db >= 80)
))
for (sample in list(usable, filter(usable, coverage >= 0.8))) {
  print(summarize(sample,
    clips = n(), typical = median(median), any_85 = sum(n85 > 0),
    five_loud = sum(run85), median_75 = sum(median >= 75), median_80 = sum(median >= 80)
  ))
}
print(thresholds)
print(roads)
