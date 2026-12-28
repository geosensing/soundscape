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

estimate <- function(by) {
  stopifnot(!anyDuplicated(by$day), nrow(by) > 1)
  fit <- t.test(by$gap)
  tibble(gap = mean(by$gap), low = fit$conf.int[1], high = fit$conf.int[2])
}

check_plan <- function(r) {
  plan <- jsonlite::fromJSON(source_file("plan"))
  trips <- bind_rows(Map(function(day, trips) mutate(trips, day = day),
                         plan$days$day, plan$days$trips))
  stopifnot(all(paste(r$day, r$itinerary) %in%
                  with(trips, paste(day, paste(itineraryId, part, sep = "-")))))
  points <- read.csv(source_file("points"))
  distance <- function(lat, lon) {
    sqrt((111200 * outer(lat, points$lat, "-"))^2 + (97800 * outer(lon, points$lon, "-"))^2)
  }
  # A split itinerary can repeat its joining waypoint.
  visits <- unique(round(do.call(rbind, trips$coords), 6))
  matched <- distance(visits[, 1], visits[, 2]) < 1
  stopifnot(all(colSums(matched) == 1), all(rowSums(matched) == 1))
  near <- apply(distance(r$latitude, r$longitude), 1, min)
  list(Waypoints = nrow(points), NearPoint = sum(near <= 50), Routes = n_distinct(r$route),
       PlanRoutes = plan$uniqueItineraries, WayMedian = median(near))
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

# Weight class shares by mapped length. The lengths are treated as known, so the
# interval reflects only variation in the readings, clustered by survey date.
post_stratify <- function(sites, km) {
  z <- filter(sites, class %in% km$class)
  stopifnot(!anyDuplicated(km$class), setequal(z$class, km$class))
  weight <- km$km[match(sort(km$class), km$class)] / sum(km$km)
  fit <- lm(high ~ 0 + factor(class, levels = sort(km$class)), data = z)
  ci <- clubSandwich::linear_contrast(fit, vcov = "CR2", cluster = z$date,
                                      contrasts = matrix(weight, nrow = 1),
                                      test = "Satterthwaite")
  tibble(locations = nrow(z), estimate = ci$Est, low = ci$CI_L, high = ci$CI_U)
}

# A return requires an observed lower reading in the same recording.
time_above <- function(t, db, end) {
  stopifnot(length(t) == length(db), t[1] == 0, all(diff(t) > 0), end >= max(t))
  width <- diff(c(0, (head(t, -1) + tail(t, -1)) / 2, end))
  high <- db >= 85
  observed <- high[!is.na(high)]
  tibble(seconds85 = sum(width[which(high)]), unknown = sum(width[is.na(high)]),
         returns = max(0, sum(rle(observed)$values) - 1), length_s = end)
}
