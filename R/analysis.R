# First compare road classes inside each block. Give each eligible field day
# the same weight, even when more stops or more blocks were observed that day.
paired <- function(data, outcome = "high", block = NULL, minimum = 1) {
  data |>
    filter(!is.na(group)) |>
    group_by(across(all_of(c("day", block, "group")))) |>
    summarize(value = mean(.data[[outcome]]), count = n(), .groups = "drop") |>
    filter(count >= minimum) |>
    select(-count) |>
    tidyr::pivot_wider(names_from = group, values_from = value) |>
    filter(!is.na(local), !is.na(major)) |>
    summarize(local = mean(local), major = mean(major), .by = day) |>
    mutate(gap = major - local) |>
    arrange(day)
}

# Each frame represents the same duration within a clip. Average energy before
# converting back to dB, leaving clips without readable displays in the inventory.
energy_level <- function(db) {
  if (all(is.na(db))) return(NA_real_)
  10 * log10(mean(10^(db / 10), na.rm = TRUE))
}

# Single-class strata have no within-stratum variation in the road indicator.
# Keep their stops out of the sample counts and small-sample corrections.
road_fe <- function(data, outcome = "high", block = NULL, minimum = 1) {
  z <- data |>
    filter(!is.na(group)) |>
    mutate(major = as.integer(group == "major"), y = .data[[outcome]]) |>
    group_by(across(all_of(c("date", block)))) |>
    filter(sum(major) >= minimum, sum(1 - major) >= minimum) |>
    mutate(stratum = cur_group_id()) |> ungroup()
  stopifnot(n_distinct(z$date) > 1, !anyNA(z$date), all(is.finite(z$y)))
  fit <- lm(y ~ major + factor(stratum), data = z, na.action = na.fail)
  ci <- clubSandwich::conf_int(fit, vcov = "CR2", cluster = z$date,
                               coefs = "major", test = "Satterthwaite")
  tibble(stops = nrow(z), days = n_distinct(z$date), strata = n_distinct(z$stratum),
         gap = ci$beta, se = ci$SE, df = ci$df, low = ci$CI_L, high = ci$CI_U)
}
