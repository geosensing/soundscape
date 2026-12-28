library(dplyr, warn.conflicts = FALSE)
source("R/meter_readings.R")
args <- commandArgs(trailingOnly = TRUE)
stopifnot(length(args) <= 1)
panel <- arrow::read_parquet(file.path(archive, "validation.parquet")) |> arrange(position)
out <- "data/derived"
dir.create(out, showWarnings = FALSE)
if (length(args)) {
  answers <- review_answers(panel, args[1])
  hash <- digest::digest(file = args[1], algo = "sha256")
  stem <- paste0("review-", substr(hash, 1, 12))
  target <- file.path(archive, "human", paste0(stem, ".csv"))
  if (!file.exists(target)) stopifnot(file.copy(args[1], target))
  stopifnot(digest::digest(file = target, algo = "sha256") == hash)
  readr::write_csv(agreement(answers), file.path(out, paste0(stem, "-agreement.csv")))
} else {
  rows <- panel |>
    mutate(explicit_review = if_else(is.na(review_db), "false", "true")) |>
    select(position, frame_path, explicit_review, review_db, all_of(models[1:3]))
  images <- file.path("data/frames", basename(rows$frame_path))
  stopifnot(all(file.exists(images)))
  template <- readLines("scripts/review.html")
  writeLines(sub("__ROWS__", jsonlite::toJSON(rows, na = "null"), template, fixed = TRUE),
             file.path(out, "review.html"))
}
