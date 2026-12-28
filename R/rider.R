# Use the raw label before joining to any route, map or photo.
is_test <- function(note, title) {
  grepl("\\btest\\b", paste(note, title), ignore.case = TRUE, perl = TRUE)
}

screen_riders <- function(logs, photo_hash) {
  ids <- vapply(logs, function(x) x$id, "")
  stopifnot(!anyDuplicated(ids), all(nzchar(ids)))
  excluded <- seen <- list()
  for (i in order(vapply(logs, function(x) x$captured_at, ""), ids)) {
    x <- logs[[i]]
    reject <- list(id = x$id)
    if (is_test(x$note, x$title)) {
      reject$reason <- "test"
    } else if (is.null(x$min_db) || is.null(x$max_db)) {
      reject$reason <- "missing"
    } else if (x$min_db > x$max_db) {
      reject$reason <- "inverted"
    } else if (x$min_db < 30 || x$max_db > 130) {
      reject$reason <- "out_of_range"
    } else {
      key <- photo_hash(x)
      if (is.null(key)) next
      first <- seen[[key]]
      if (is.null(first)) {
        seen[[key]] <- x
        next
      }
      fields <- c("day", "itinerary_id", "part", "note", "min_db", "max_db")
      if (!identical(first[fields], x[fields])) stop("Conflicting photo records: ", key)
      reject <- c(reject, list(reason = "duplicate", retained_id = first$id, sha256 = key))
    }
    excluded[[x$id]] <- reject
  }
  list(keep = !ids %in% names(excluded), excluded = excluded)
}

road_group <- function(x) case_when(
  x %in% c("primary", "secondary", "trunk") ~ "major",
  x == "residential" ~ "local"
)

road_class <- function(x) case_when(
  !is.na(road_group(x)) ~ road_group(x),
  x %in% c("tertiary", "service") ~ x,
  TRUE ~ "other"
)

motor_classes <- c("motorway", "trunk", "primary", "secondary", "tertiary",
                          "residential", "living_street", "service", "unclassified",
                          "road", "motorway_link", "trunk_link", "primary_link",
                          "secondary_link", "tertiary_link")
