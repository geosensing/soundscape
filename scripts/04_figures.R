library(ggplot2)
library(patchwork)
source("R/theme.R")

read_tab <- function(name) read.csv(file.path("data/derived", paste0(name, ".csv")))
locations <- subset(read_tab("locations"), diameter == 25)
curves <- do.call(rbind, lapply(split(locations, locations$city), function(z) {
  data.frame(city = z$city[1], level = 65:105,
             share = vapply(65:105, function(k) 100 * mean(z$peak >= k), 0))
}))
peak_plot <- ggplot(curves, aes(level, share, color = city, linetype = city)) +
  geom_vline(xintercept = 85, linewidth = .3, color = "grey65") +
  geom_line(linewidth = .8) +
  geom_point(data = subset(curves, level %in% c(80, 85, 90)), size = 2) +
  scale_x_continuous(breaks = seq(65, 105, 5)) +
  scale_y_continuous(limits = c(0, 100), breaks = seq(0, 100, 25)) +
  scale_color_manual(values = unname(paper_palette[c("accent", "ink")]),
                     labels = c("Delhi", "Ho Chi Minh City")) +
  scale_linetype_manual(values = c("solid", "dashed"), labels = c("Delhi", "Ho Chi Minh City")) +
  labs(x = "Threshold (dB)", y = "Locations reaching threshold (%)", color = NULL, linetype = NULL) +
  theme_paper() + theme(legend.position = "top")
save_figure(peak_plot, "figs/readings", width = 7, height = 3.1)

observed <- read_tab("city_road_plot")
results <- read_tab("city_road_results")
day_panel <- function(code, title) {
  days <- subset(observed, city == code)
  days <- days[order(days$date), ]
  main <- subset(results, city == code & cutoff_m == 25)
  stopifnot(all.equal(mean(days$gap), main$gap), nrow(days) == main$days)
  labels <- sprintf("%s  (%d / %d)", format(as.Date(days$date), "%b %d"),
                    days$n_major, days$n_local)
  days$row <- factor(labels, levels = rev(c(labels, "Mean across days")))
  summary_row <- data.frame(row = "Mean across days", gap = main$gap,
                            lower = main$low, upper = main$high)
  # Only the mean has a repeated-day sampling interpretation.
  ggplot(days, aes(gap, row)) +
    geom_zero() +
    geom_point(shape = 16, size = 1.8, color = paper_palette["ink"]) +
    geom_estimate(data = summary_row, color = paper_palette["accent"]) +
    scale_y_discrete(limits = levels(days$row)) +
    scale_x_continuous(breaks = seq(0, 100, 25), limits = c(-10, 100)) +
    labs(title = title, x = "Gap (percentage points)", y = NULL) +
    theme_paper(10)
}
daily <- day_panel("delhi", "Delhi") + day_panel("hcmc", "Ho Chi Minh City")
save_figure(daily, "figs/days", width = 7.1, height = 3.9)

stops <- read_tab("stop_summary")
stops$row <- factor(stops$summary, levels = rev(unique(stops$summary)))
stops$lower <- stops$low
stops$upper <- stops$high
road_gaps <- ggplot(stops, aes(gap, row, color = summary == "Video median")) +
  geom_zero() +
  geom_estimate() +
  facet_wrap(~city, labeller = as_labeller(c(delhi = "Delhi", hcmc = "Ho Chi Minh City"))) +
  scale_color_manual(values = c(paper_palette["ink"], paper_palette["accent"]) |> unname(),
                      guide = "none") +
  scale_x_continuous(breaks = seq(-5, 25, 5), limits = range(-5, 25, stops$low, stops$high)) +
  labs(x = "Major minus residential roads (dB)", y = NULL) +
  theme_paper()
save_figure(road_gaps, "figs/stop_gaps", width = 7, height = 2.5)
