archive <- "data/annotations"
batches <- file.path(archive, "batches")
models <- c(mini = "gpt-5.4-mini-2026-03-17", full = "gpt-5.4-2026-03-05",
            sol = "gpt-6.2-sol", astra = "gpt-6.3-astra")
sol <- models[["sol"]]
astra <- models[["astra"]]

# Historical batch prices per million tokens. Cache reads and writes are
# already included in the provider's input count.
cost <- function(model, usage) {
  i <- match(model, models)
  input <- usage$input_tokens
  output <- usage$output_tokens
  stopifnot(input > 0, input <= 2048, output > 0, output <= c(64, 64, 1024, 512)[i])
  if (i >= 3) {
    details <- usage$input_tokens_details
    writes <- details$cache_write_tokens_details
    input <- input + .25 * writes$ttl_30m_tokens + 1.5 * writes$ttl_12h_tokens -
      .95 * details$cached_tokens
  }
  (input * c(.375, 1.25, 1, 4)[i] + output * c(2.25, 7.5, 5, 20)[i]) / 1e6
}

batch <- function(folder) {
  path <- file.path(batches, folder)
  job <- jsonlite::read_json(file.path(path, "job.json"))
  status <- jsonlite::read_json(file.path(path, "status.json"))
  stopifnot(identical(job$id, status$id), status$status == "completed")
  counts <- status$request_counts
  errors <- file.path(path, "errors.jsonl")
  rejected <- if (file.exists(errors)) {
    vapply(readLines(errors), function(line) jsonlite::parse_json(line)$custom_id, "", USE.NAMES = FALSE)
  } else character()
  filename <- if (length(rejected)) "output.jsonl" else "results.jsonl"
  lines <- readLines(file.path(path, filename), warn = FALSE)
  ids <- character(length(lines))
  db <- numeric(length(lines))
  total <- 0
  for (i in seq_along(lines)) {
    obj <- jsonlite::parse_json(lines[i])
    body <- obj$response$body
    if (i == 1) model <- body$model
    stopifnot(is.null(obj$error), obj$response$status_code == 200, body$status == "completed",
              body$model == model, model %in% models)
    messages <- Filter(function(item) item$type == "message", body$output)
    parts <- Filter(function(p) p$type == "output_text", do.call(c, lapply(messages, "[[", "content")))
    stopifnot(length(parts) == 1)
    value <- jsonlite::parse_json(parts[[1]]$text)
    stopifnot("tenths" %in% names(value), is.null(value$tenths) || is.integer(value$tenths))
    ids[i] <- obj$custom_id
    db[i] <- (value$tenths %||% NA_real_) / 10
    total <- total + cost(model, body$usage)
  }
  stopifnot(length(ids) == counts$completed, length(rejected) == counts$failed,
            length(ids) + length(rejected) == counts$total, !anyDuplicated(c(ids, rejected)))
  ledger <- file.path(path, "usage.json")
  if (file.exists(ledger) && abs(jsonlite::read_json(ledger)$estimated_usd - total) >= 1e-6) stop(folder, " ", total)
  list(results = tibble(key = ids, db, model, batch_id = job$id, folder),
       rejected = rejected,
       cost = tibble(batch_id = job$id, model, folder, frames = length(ids),
                     failed = length(rejected), estimated_usd = round(total, 8)))
}

review_answers <- function(panel, path) {
  answers <- read.csv(path)
  answers$frame_path <- file.path("data/frames_720p", basename(answers$frame_path))
  ok <- answers$second_status == "ok"
  db <- answers$second_db
  stopifnot(nrow(answers) > 0, !anyDuplicated(answers$frame_path),
            all(answers$frame_path %in% panel$frame_path),
            all(answers$second_status %in% c("ok", "unreadable")),
            all(ok == !is.na(db)), all(between(db[ok], 30, 130)), all(round(db[ok], 1) == db[ok]))
  panel$second_db <- panel$second_status <- NULL
  left_join(panel, answers, by = "frame_path", relationship = "one-to-one")
}

agreement <- function(panel) {
  panel$first_db <- panel$review_db
  bind_rows(lapply(c(0, 5, 10, 16), function(skip) {
    reviewed <- filter(panel, position > skip, !is.na(second_status))
    x <- filter(reviewed, !is.na(second_db))
    bind_rows(lapply(c("first_db", models[1:3]), function(k) {
      e <- round(abs(x[[k]] - x$second_db), 1)
      tibble(skip_first = skip, source = k, reviewed = nrow(reviewed), readable = nrow(x),
             missing = sum(is.na(e)), exact = sum(e == 0, na.rm = TRUE),
             within_1 = sum(e <= 1, na.rm = TRUE), over_5 = sum(e > 5, na.rm = TRUE))
    }))
  }))
}
