# Preserve all annotations, including test clips, in the extraction audit.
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
stopifnot(nrow(x) == nrow(frames), all(x$frame_video_id == x$base_video_id))
local_frames <- dir.exists(file.path(root, "frames"))
if (local_frames) {
  stopifnot(all(file.exists(file.path(root, "frames", x$collection, x$frame_filename))))
}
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
# After archival, verify the exact transcription inputs without requiring the JPEGs.
if (!local_frames) {
  manifest <- "data/archives/zenodo-720p/images.csv"
  stopifnot(digest::digest(file = manifest, algo = "sha256") ==
              "de4f735947cd77ab779c1eeb796680c19a5e672a8a70ee74be74ad246488bf6e")
  inputs <- subset(read.csv(manifest), city == "hcmc")
  stopifnot(nrow(inputs) == nrow(x), "sha256" %in% names(x),
            !anyNA(x$sha256), !anyNA(x$status),
            identical(x$sha256, inputs$sha256[match(paste0("hcmc/", x$frame_filename), inputs$member)]))
}
x <- mutate(x, status = coalesce(status, "pending"))
arrow::write_parquet(x, file.path(out, "frames.parquet"))
print(count(x, status, located = !is.na(gps_lat)))
print(filter(audit, original_video_filename == "GX012738.MP4") |>
        select(original_video_filename, frames, missing_gps, invalid_fixes))

if ("--annotations-only" %in% commandArgs(TRUE)) quit(status = 0)

source("R/rider.R")
logs <- jsonlite::fromJSON("data/rider/hcmc/noise.json")
starts <- filter(x, frame_number == 0)
end <- as.numeric(as.POSIXct(starts$frame_datetime, format = "%Y-%m-%d %H:%M:%OS", tz = "UTC")) + starts$video_duration_sec
logged <- as.numeric(as.POSIXct(logs$captured_at, format = "%Y-%m-%dT%H:%M:%OS", tz = "UTC"))
# Screen tests more broadly than the two-minute rule used for positive links.
lag <- outer(logged, end, "-")
test <- is_test(logs$note, logs$title)
pairs <- which(test & lag >= 0 & lag <= 300, arr.ind = TRUE)
stopifnot(!anyDuplicated(pairs[, 1]), !anyDuplicated(pairs[, 2]),
          all(colSums(abs(lag[, pairs[, 2], drop = FALSE]) <= 300) == 1))
omit <- tibble(video_id = starts$video_id[pairs[, 2]], stop_id = logs$id[pairs[, 1]],
               seconds = lag[pairs], reason = "test")
write.csv(omit, file.path(out, "video_exclusions.csv"), row.names = FALSE)
x <- anti_join(x, omit, by = "video_id")
# Match the timing requirement in 03_estimate.R before checking readability.
stopifnot(all(x$elapsed_s == x$frame_number / x$video_fps),
          !anyDuplicated(x[c("video_id", "frame_number")]))
coverage <- x |>
  group_by(video_id) |>
  summarize(images = n(), located = sum(!is.na(gps_lat)),
            complete = all(0:19 %in% elapsed_s), .groups = "drop") |>
  mutate(group = case_when(located == images ~ "Every frame",
                           located == 0 ~ "No frames", TRUE ~ "Some frames"))
tab <- coverage |>
  group_by(group) |>
  summarize(clips = n(), timed = sum(complete), frames = sum(images),
            placed = sum(located), missing = sum(images - located)) |>
  arrange(match(group, c("Every frame", "Some frames", "No frames")))
tab <- bind_rows(tab, summarize(tab, group = "All clips", across(where(is.numeric), sum)))
stopifnot(sum(coverage$images) == nrow(x), sum(coverage$located) == sum(!is.na(x$gps_lat)))
print(tab)
num <- function(n) format(n, big.mark = ",", scientific = FALSE, trim = TRUE)
values <- c(Test = nrow(omit), Clips = nrow(coverage), Frames = nrow(x), Days = n_distinct(substr(x$recording_datetime, 1, 10)),
            Timed = sum(coverage$complete), Both = sum(coverage$complete & coverage$located > 0),
            Lost = sum(coverage$complete & coverage$located == 0),
            Partial = sum(tab$missing[tab$group == "Some frames"]),
            Missing = sum(is.na(x$gps_lat)))
writeLines(sprintf("\\newcommand{\\hc%s}{%s}", names(values), num(values)), "ms/hcmc-values.tex")
rows <- with(tab, paste(group, num(clips), num(timed), num(frames), num(placed), num(missing), sep = " & "))
writeLines(c("\\begin{tabular}{lrrrrr}", "\\toprule",
             "GPS coverage & Clips & Full window & Frames & Located & Missing \\\\",
             "\\midrule", paste0(head(rows, -1), " \\\\"), "\\midrule",
             paste0(tail(rows, 1), " \\\\"), "\\bottomrule", "\\end{tabular}"),
           "tabs/hcmc.tex")
