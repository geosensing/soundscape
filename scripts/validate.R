library(dplyr, warn.conflicts = FALSE)
source("R/annotations.R")
out <- "data/derived"
dir.create(out, showWarnings = FALSE)
inv <- arrow::read_parquet(file.path(archive, "inventory.parquet"))
base <- file.path(batches, "gemini/delhi_full_12728_3-flash-preview_20260523_190001")
frames <- jsonlite::fromJSON(paste0(base, ".json"))$readings
geo <- jsonlite::fromJSON(paste0(base, "_geocoded.json"))$readings
fields <- c("frame_path", "video_id", "frame_number", "timestamp_seconds", "gps")
stopifnot(identical(frames[fields], geo[fields]), identical(inv$frame_path, frames$frame_path),
          nrow(inv) == 12728, !anyDuplicated(inv$frame_path), all(grepl("^[a-f0-9]{64}$", inv$sha256)))
inv$key <- paste0(tools::file_path_sans_ext(basename(inv$frame_path)), "-", substr(inv$sha256, 1, 16))
folders <- dirname(list.files(batches, "^job[.]json$", recursive = TRUE))
jobs <- setNames(lapply(folders, batch), folders)
costs <- bind_rows(lapply(jobs, "[[", "cost")) |> arrange(folder)
results <- bind_rows(lapply(jobs, "[[", "results"))
stopifnot(!anyDuplicated(costs$batch_id), nrow(costs) == 31)
pilot <- filter(results, grepl("-(smoke|review)$", folder))
stopifnot(all(endsWith(sub("-(smoke|review)$", "", pilot$folder), pilot$model)),
          !anyDuplicated(pilot[c("key", "model")]))
pilot_ids <- pilot$key[pilot$model == astra]
remaining <- inv$key[!inv$key %in% pilot_ids]
groups <- split(remaining, (seq_along(remaining) - 1) %/% 600)
rejected <- character()
for (i in seq_along(groups)) {
  job <- jobs[[sprintf("astra/astra-full-%03d", i - 1)]]
  stopifnot(setequal(groups[[i]], c(job$results$key, job$rejected)))
  rejected <- c(rejected, job$rejected)
}
retry <- jobs[["astra/astra-retry-001"]]
stopifnot(setequal(rejected, retry$results$key), !length(retry$rejected),
          sum(costs$failed) == length(rejected))
production <- filter(results, model == astra)
stopifnot(setequal(production$key, inv$key), !anyDuplicated(production$key), length(pilot_ids) == 345)
production <- production[match(inv$key, production$key), ]
readings <- bind_cols(frames[fields[1:4]], frames$gps, geo$metadata) |>
  mutate(raw_db = production$db, status = case_when(is.na(raw_db) ~ "display_unreadable",
         between(raw_db, 30, 130) ~ "ok", TRUE ~ "out_of_range"),
         decibel = if_else(status == "ok", raw_db, NA_real_), sha256 = inv$sha256,
         batch_id = production$batch_id, model = astra) |>
  relocate(decibel, .before = raw_db)

draw <- inv |> filter(!is.na(draw_order)) |> arrange(draw_order)
first <- read.csv(file.path(archive, "human/first_review.csv"))
idx <- match(draw$key, inv$key)
stopifnot(all(draw$draw_order == 1:500), all(sort(draw$position) == 1:500),
          identical(basename(first$frame_path), basename(draw$frame_path)),
          isTRUE(all.equal(first$ocr_decibel, frames$reading$decibel[idx])))
panel <- draw |> transmute(frame_path, draw_order, position,
                            review_db = ifelse(first$was_corrected == "true", first$final_decibel, NA_real_))
panel <- review_answers(panel, file.path(archive, "human/second_review.csv"))
panel$astra_pilot <- draw$key %in% pilot_ids
for (m in models[1:3]) {
  p <- filter(pilot, model == m)
  stopifnot(setequal(draw$key, p$key))
  panel[[m]] <- p$db[match(draw$key, p$key)]
}
panel[[astra]] <- readings$decibel[idx]
panel$astra_status <- readings$status[idx]
repeat_ids <- head(which(panel$astra_pilot & !is.na(panel$review_db)), 100)
panel$sol_repeated <- seq_len(nrow(panel)) %in% repeat_ids
reps <- filter(results, folder == "sol/sol-repeat")
stopifnot(nrow(reps) == 200, all(reps$model == sol), !anyDuplicated(reps$key),
          sum(!is.na(panel$review_db)) == 468, sum(panel$astra_pilot) == 345)
for (k in c("draw2", "draw3")) {
  ids <- paste0(k, "-", draw$key)
  stopifnot(all(ids[repeat_ids] %in% reps$key))
  panel[[paste0("sol_", k)]] <- reps$db[match(ids, reps$key)]
}
print(table(readings$status))
print(sum(costs$estimated_usd))
comparison <- filter(panel, astra_pilot)
scores <- bind_rows(
  model_scores(comparison, "original", "review_db"),
  model_scores(comparison, "repeat", "second_db"),
  model_scores(filter(comparison, position > 16), "repeat_after_16", "second_db")
)
original <- filter(scores, sample == "original", model == astra)
samples <- bind_rows(lapply(c(25, 50, 100, 150, 200), function(n) subsets(original, n)))
votes <- bind_rows(vote_scores(panel, "review_db"), vote_scores(panel, "second_db"))
readr::write_csv(scores, file.path(out, "astra_scores.csv"))
readr::write_csv(samples, file.path(out, "astra_subsamples.csv"))
readr::write_csv(votes, file.path(out, "sol_vote_scores.csv"))
readr::write_csv(agreement(panel), file.path(out, "review_agreement.csv"))

save_parquet <- function(table, name) {
  path <- file.path(archive, name)
  tmp <- tempfile(tmpdir = archive)
  on.exit(unlink(tmp))
  arrow::write_parquet(table, tmp)
  stopifnot(isTRUE(all.equal(table, arrow::read_parquet(tmp), check.attributes = FALSE)),
            file.rename(tmp, path))
}
save_parquet(readings, "readings.parquet")
save_parquet(panel, "validation.parquet")
readr::write_csv(costs, file.path(archive, "costs.csv"))
