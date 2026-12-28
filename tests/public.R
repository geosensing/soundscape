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

# Class shares of 50 and 0 percent, weighted 1:3, give 12.5 whatever the sample mix.
toy <- tibble(class = rep(c("a", "b", "unmatched"), c(4, 2, 1)), date = c(1, 1, 2, 2, 1, 2, 1),
              high = c(100, 0, 100, 0, 0, 0, 100))
fit <- post_stratify(toy, tibble(class = c("b", "a"), km = c(3, 1)))
stopifnot(fit$locations == 6, abs(fit$estimate - 12.5) < 1e-8)

# The unknown interval cannot by itself separate two loud episodes.
a <- time_above(c(0, .5, 1, 1.5, 2), c(85, NA, 87, 80, 90), 2.4)
stopifnot(abs(a$seconds85 - 1.4) < 1e-9, a$unknown == .5, a$returns == 1)
b <- time_above(c(0, .52, 1), c(NA, NA, NA), 1.25)
stopifnot(b$seconds85 == 0, b$unknown == 1.25, b$returns == 0)
