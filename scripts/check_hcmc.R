# Reconcile completed HCMC batches with the original Delhi response reader.
library(dplyr, warn.conflicts = FALSE)
source("R/meter_readings.R")
base <- "data/annotations/hcmc"
batches <- file.path(base, "batches")
plan <- jsonlite::read_json(file.path(base, "plan.json"), simplifyVector = TRUE)
keys <- unlist(plan$keys, use.names = FALSE)
folders <- c("pilot", sprintf("astra-full-%03d", seq_len(nrow(plan) - 1) - 1))
names_in_plan <- sub("-[0-9a-f]{16}$", ".jpg", keys)
frames <- read.csv("data/archives/hcmc/frames_with_gps.csv")
stopifnot(nrow(frames) == 14203, !anyDuplicated(names_in_plan),
          setequal(names_in_plan, frames$frame_filename))
csv <- read.csv(file.path(base, "readings.csv"), na.strings = c("", "NA"))
stopifnot(!anyDuplicated(csv$custom_id), !anyDuplicated(csv$frame_filename),
          identical(csv$custom_id, paste0(tools::file_path_sans_ext(csv$frame_filename),
                                         "-", substr(csv$sha256, 1, 16))))
done <- which(file.exists(file.path(batches, folders, "usage.json")))
jobs <- lapply(done, function(i) {
  path <- file.path(batches, folders[i], "job.json")
  job <- batch(folders[i])
  stopifnot(jsonlite::read_json(path)$sha256 == plan$sha256[i],
            setequal(job$results$key, plan$keys[[i]]), !length(job$rejected))
  job
})
costs <- bind_rows(lapply(jobs, "[[", "cost"))
raw <- bind_rows(lapply(jobs, "[[", "results"))
stopifnot(all(raw$model == astra), !anyDuplicated(raw$key),
          setequal(raw$key, csv$custom_id), sum(costs$estimated_usd) <= 100)
raw <- raw[match(csv$custom_id, raw$key), ]
expected <- case_when(is.na(raw$db) ~ "unreadable", between(raw$db, 30, 130) ~ "ok",
                      TRUE ~ "out_of_range")
stopifnot(all(csv$batch_id == raw$batch_id), all(csv$model == raw$model),
          all(csv$status == expected), isTRUE(all.equal(csv$raw_db, raw$db)),
          isTRUE(all.equal(csv$db, ifelse(expected == "ok", raw$db, NA_real_))))
write.csv(costs, file.path(base, "costs.csv"), row.names = FALSE)
print(count(csv, status))
cat(nrow(csv), "completed,", nrow(frames)-nrow(csv), "pending, estimated USD",
    sum(costs$estimated_usd), "\n")
if ("--complete" %in% commandArgs(TRUE)) stopifnot(setequal(keys, raw$key))
