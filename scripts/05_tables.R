library(knitr)
library(kableExtra)

contrasts <- read.csv("data/derived/contrasts.csv")
contrasts$days <- as.character(contrasts$days)
contrasts$interval <- with(contrasts, sprintf("[%.1f, %.1f]", low, high))
contrasts[c("comparison", "days", "major", "local", "gap", "interval")] |>
  kable(format = "latex", booktabs = TRUE, align = "lrrrrr",
        col.names = c("Comparison", "Days", "Major", "Residential", "Gap", "95% interval"),
        digits = 1, format.args = list(nsmall = 1)) |>
  writeLines("tabs/contrasts.tex")

stops <- read.csv("data/derived/stop_summary.csv")
stops$reached <- as.character(stops$reached)
stops[c("summary", "mean", "median", "reached", "percent")] |>
  kable(format = "latex", booktabs = TRUE, align = "lrrrr",
        col.names = c("Within a stop", "Mean (dB)", "Median (dB)", "Stops", "Percent"),
        digits = 1, format.args = list(nsmall = 1)) |>
  add_header_above(c(" " = 3, "At least 85 dB" = 2)) |>
  writeLines("tabs/stop_summary.tex")
