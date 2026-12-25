library(knitr)
library(kableExtra)

# Keep the same outcome on each row so the two cities can be read across.
paired_table <- function(data, key, fields, labels, file) {
  a <- subset(data, city == "delhi")
  b <- subset(data, city == "hcmc")
  stopifnot(!anyDuplicated(a[[key]]), identical(a[[key]], b[[key]]))
  tab <- cbind(a[key], a[fields], b[fields])
  tab |> kable(format = "latex", booktabs = TRUE, align = "lrrrrrr",
               col.names = c("Measure", labels, labels), digits = 1,
               format.args = list(nsmall = 1)) |>
    add_header_above(c(" " = 1, "Delhi" = 3, "Ho Chi Minh City" = 3)) |>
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
