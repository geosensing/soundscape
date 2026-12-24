# HCMC stays separate from the Delhi manuscript sample.
library(dplyr, warn.conflicts = FALSE)
source("R/annotations.R")
root <- "data/archives/hcmc"
out <- "data/derived/hcmc"
dir.create(out, recursive = TRUE, showWarnings = FALSE)
load_csv <- function(name) read.csv(file.path(root, paste0(name, ".csv")),
                                    stringsAsFactors = FALSE, na.strings = c("", "NA"))
frames <- load_csv("frames_with_gps")
videos <- load_csv("video_manifest")
exif <- read.csv("data/hcmc/exif_metadata.csv")
report <- read.csv("data/hcmc/extraction_report.csv")
stopifnot(nrow(frames) == 14203, nrow(exif) == 280, nrow(report) == 280,
          nrow(videos) == 280, !anyDuplicated(frames$frame_filename),
          !anyDuplicated(videos$drive_file_id), !anyDuplicated(exif$video_id),
          all(file.exists(file.path(root, "exif", exif$exif_filename))),
          all(is.na(frames$gps_lat) == is.na(frames$gps_lon)))
# Frame video IDs omit the hash suffix used by the EXIF and audit files.
x <- frames |>
  rename(frame_video_id = video_id) |>
  inner_join(select(videos, drive_file_id, video_id, collection, source_path),
             by = "drive_file_id", relationship = "many-to-one") |>
  inner_join(select(exif, drive_file_id, video_id, exif_filename, camera_model,
                    recording_datetime, video_resolution_wxh, video_codec),
             by = c("drive_file_id", "video_id"), relationship = "many-to-one")
stopifnot(nrow(x) == nrow(frames), all(x$frame_video_id == x$base_video_id),
          all(file.exists(file.path(root, "frames", x$collection, x$frame_filename))))
audit <- x |>
  group_by(video_id, original_video_filename) |>
  summarize(observed = n(), missing_gps = sum(is.na(gps_lat)), .groups = "drop") |>
  inner_join(report, by = "video_id", relationship = "one-to-one")
stopifnot(nrow(audit) == 280, all(audit$frames == audit$observed),
          all(audit$missing_gps == audit$unlocated))
write.csv(filter(audit, missing_gps > 0 | invalid_fixes > 0),
          file.path(out, "gps_issues.csv"), row.names = FALSE)
results <- "data/annotations/hcmc/readings.csv"
if (file.exists(results)) {
  y <- read.csv(results, na.strings = c("", "NA"))
  stopifnot(all(y$model == astra), !anyDuplicated(y$frame_filename),
            all(y$frame_filename %in% x$frame_filename),
            all(y$status %in% c("ok", "unreadable", "out_of_range")),
            all((y$status == "ok") == !is.na(y$db)),
            all(is.na(y$db) | between(y$db, 30, 130)))
  x <- left_join(x, y, by = "frame_filename", relationship = "one-to-one")
} else {
  x <- mutate(x, status = NA_character_, db = NA_real_)
}
x <- mutate(x, status = coalesce(status, "pending"))
arrow::write_parquet(x, file.path(out, "frames.parquet"))
print(count(x, status, located = !is.na(gps_lat)))
print(filter(audit, original_video_filename == "GX012738.MP4") |>
        select(original_video_filename, frames, missing_gps, invalid_fixes))
