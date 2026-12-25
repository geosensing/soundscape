library(dplyr, warn.conflicts = FALSE)
source("R/analysis.R")
source("R/annotations.R")
for (path in list.files(c("R", "scripts"), "[.]R$", full.names = TRUE)) parse(path)

# Unequal stop counts and a day without residential stops expose accidental pooling.
data <- tibble(day = c(1, 1, 1, 2, 2, 3), group = c("major", "major", "local", "major", "local", "major"),
               high = c(100, 100, 0, 0, 100, 100))
toy <- road_fe(mutate(data, date = day))
stopifnot(toy$stops == 5, toy$days == 2, abs(toy$gap - 100/7) < 1e-8)
by_day <- paired(data)
stopifnot(identical(by_day$gap, c(100, -100)), estimate(by_day)$gap == 0,
          abs(estimate(by_day)$high - 100 * qt(.975, 1)) < 1e-8,
          is.na(energy_level(NA_real_)), abs(energy_level(c(60, 70)) - 67.40363) < 1e-5)
stopifnot(vote(c(70, 70, NA))["majority"] == 70,
          is.na(vote(c(70, 72, NA))["consensus"]),
          vote(c(70, 71, 72))["consensus"] == 71)
