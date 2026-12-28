library(knitr)
library(kableExtra)

# Keep the same outcome on each row so the two cities can be read across.
paired_table <- function(data, key, fields, labels, file, name = "Measure", ...) {
  a <- subset(data, city == "delhi")
  b <- subset(data, city == "hcmc")
  stopifnot(!anyDuplicated(a[[key]]), identical(a[[key]], b[[key]]))
  tab <- cbind(a[key], a[fields], b[fields])
  tab |> kable(format = "latex", booktabs = TRUE, align = paste0("l", strrep("r", 2 * length(fields))),
               col.names = c(name, labels, labels), digits = 1, row.names = FALSE,
               format.args = list(nsmall = 1), ...) |>
    add_header_above(c(" " = 1, "Delhi" = length(fields), "Ho Chi Minh City" = length(fields))) |>
    writeLines(file)
}
contrasts <- read.csv("data/derived/contrasts.csv")
contrasts$stops <- as.character(contrasts$stops)
contrasts$interval <- with(contrasts, sprintf("[%.1f, %.1f]", low, high))
for (measure in c("video", "log")) {
  paired_table(contrasts[contrasts$measure == measure, ], "comparison", c("stops", "gap", "interval"),
               c("Stops", "Gap", "95% interval"), sprintf("tabs/contrasts_%s.tex", measure))
}
stops <- read.csv("data/derived/stop_summary.csv")
stops$reached <- as.character(stops$reached)
paired_table(stops, "summary", c("median", "reached", "percent"),
             c("Median", "Count", "Percent"), "tabs/stop_summary.tex")

one <- function(x) ifelse(is.na(x), "--", sprintf("%.1f", x))
classes <- c(major = "Major", tertiary = "Tertiary", local = "Residential",
             service = "Service", other = "Other mapped", unmatched = "Unmatched")
mix <- read.csv("data/derived/road_mix.csv")
mix$class <- factor(mix$class, names(classes), classes)
stopifnot(!anyNA(mix$class))
mix <- mix[order(mix$class), ]
mix$class <- as.character(mix$class)
mix$n <- as.character(mix$n)
mix[c("sample_pct", "km_pct", "pct")] <- lapply(mix[c("sample_pct", "km_pct", "pct")], one)
paired_table(mix, "class", c("n", "sample_pct", "km_pct", "pct"),
             c("Count", "Sites %", "Km %", "Loud %"), "tabs/road_mix.tex",
             name = "Road class", linesep = "")
strata <- read.csv("data/derived/post_strata.csv")
rows <- expand.grid(weights = c("surveyed", "no_service", "service"), stops = c("video", "main", "every"),
                    city = c("delhi", "hcmc"))
strata <- merge(rows, strata, all.x = TRUE, sort = FALSE)
strata <- strata[order(strata$city, strata$stops, strata$weights), ]
strata$label <- paste0(c(video = "Video", main = "Rider log", every = "Log with traffic stops")[
  as.character(strata$stops)], ", ",
                       c(surveyed = "as surveyed", no_service = "weighted, no service roads",
                         service = "weighted, all roads")[as.character(strata$weights)])
strata$interval <- with(strata, ifelse(is.na(estimate), "--", sprintf("[%.1f, %.1f]", low, high)))
strata$estimate <- one(strata$estimate)
paired_table(strata, "label", c("estimate", "interval"), c("Percent", "95% interval"),
             "tabs/post_strata.tex", name = "Estimate", linesep = c("", "", "\\addlinespace"))

# Main text: locations reaching 85 dB, with the two measures side by side.
road_names <- c(major = "Major roads", local = "Residential streets", other = "Other or unmatched")
reached <- function(name) {
  x <- read.csv(file.path("data/derived", paste0(name, ".csv")))
  x <- x[order(match(x$city, c("hcmc", "delhi")), match(x$road, names(road_names))), ]
  data.frame(key = paste(x$city, x$road), road = unname(road_names[x$road]),
             count = paste(x$hits, "of", x$n), percent = one(x$pct))
}
video <- reached("video_locations")
logs <- reached("road_locations")
stopifnot(identical(video$key, logs$key), nrow(video) == 6)
kable(cbind(video[-1], logs[c("count", "percent")]), format = "latex", booktabs = TRUE, align = "lrrrr",
      col.names = c("Road class", rep(c("Reached", "Percent"), 2)), row.names = FALSE, linesep = "") |>
  add_header_above(c(" " = 1, "Video" = 2, "Rider log" = 2)) |>
  pack_rows("Ho Chi Minh City", 1, 3, bold = FALSE, italic = TRUE) |>
  pack_rows("Delhi", 4, 6, bold = FALSE, italic = TRUE) |>
  writeLines("tabs/locations.tex")

duration <- read.csv("data/derived/duration_summary.csv")
duration <- duration[match(c("delhi", "hcmc"), duration$city), ]
rows <- c(stops = "Stops reaching 85 dB on camera", once = "Stops with a single reading at or above 85 dB",
          again = "Stops reaching 85 dB again after a lower reading", span = "Median recording length (seconds)",
          seconds = "Median time at or above 85 dB (seconds)", unknown = "Median time with no readable value (seconds)")
counts <- c("stops", "once", "again")
cells <- t(sapply(names(rows), function(k) if (k %in% counts) as.character(duration[[k]]) else one(duration[[k]])))
kable(data.frame(unname(rows), cells), format = "latex", booktabs = TRUE, align = "lrr", row.names = FALSE,
      col.names = c("Measure", "Delhi", "Ho Chi Minh City"), linesep = c("", "", "\\addlinespace", "", "", "")) |>
  writeLines("tabs/duration.tex")

schedules <- c(full = "Full recording", per_second = "Full recording, once per second",
               selected = "Eligible clips, all samples", selected_seconds = "Eligible clips, once per second",
               first20 = "First 20 seconds, at least 16 readable", complete = "First 20 seconds, all readable")
clips <- read.csv("data/derived/city_results.csv")
pick <- function(place) {
  z <- clips[clips$city == place, ]
  z <- z[match(names(schedules), z$schedule), ]
  data.frame(hits = paste0(z$hits, "/", z$clips), percent = one(z$clip_pct))
}
delhi <- pick("Delhi")
hcmc <- pick("Ho Chi Minh City")
kable(data.frame(unname(schedules), delhi$hits, hcmc$hits, delhi$percent, hcmc$percent), format = "latex",
      booktabs = TRUE, align = "lrrrr", col.names = c("Schedule", rep(c("Delhi", "HCMC"), 2)),
      linesep = c("", "\\addlinespace", "", "", "\\addlinespace", "")) |>
  add_header_above(c(" " = 1, "Clips with a peak" = 2, "Clips (%)" = 2)) |>
  writeLines("tabs/cities.tex")

coverage <- read.csv("data/derived/hcmc/coverage.csv")
kable(coverage, format = "latex", booktabs = TRUE, align = "lrrrrr", linesep = "", format.args = list(big.mark = ","),
      col.names = c("GPS coverage", "Clips", "Full window", "Frames", "Located", "Missing")) |>
  row_spec(nrow(coverage) - 1, hline_after = TRUE) |>
  writeLines("tabs/hcmc.tex")
