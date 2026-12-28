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
paired_table(contrasts, "comparison", c("stops", "gap", "interval"),
             c("Stops", "Gap", "95% interval"), "tabs/contrasts.tex")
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
rows <- expand.grid(weights = c("surveyed", "no_service", "service"), stops = c("main", "every"),
                    city = c("delhi", "hcmc"))
strata <- merge(rows, strata, all.x = TRUE, sort = FALSE)
strata <- strata[order(strata$city, strata$stops, strata$weights), ]
strata$label <- paste0(ifelse(strata$stops == "main", "Main sample", "With traffic stops"), ", ",
                       c(surveyed = "as surveyed", no_service = "weighted, no service roads",
                         service = "weighted, all roads")[as.character(strata$weights)])
strata$interval <- with(strata, ifelse(is.na(estimate), "--", sprintf("[%.1f, %.1f]", low, high)))
strata$estimate <- one(strata$estimate)
paired_table(strata, "label", c("estimate", "interval"), c("Percent", "95% interval"),
             "tabs/post_strata.tex", name = "Estimate", linesep = c("", "", "\\addlinespace"))
