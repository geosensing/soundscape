library(ggplot2)

paper_palette <- c(
  muted = "grey55",
  ink = "grey20",
  accent = "#08519C"
)

theme_paper <- function(base_size = 11) {
  ggplot2::theme_minimal(base_size = base_size, base_family = "sans") +
    ggplot2::theme(
      panel.grid.minor = ggplot2::element_blank(),
      panel.grid.major.y = ggplot2::element_blank(),
      strip.text = ggplot2::element_text(face = "bold"),
      plot.caption = ggplot2::element_text(hjust = 0),
      plot.title.position = "plot"
    )
}

geom_zero <- function(xintercept = 0) {
  ggplot2::geom_vline(xintercept = xintercept, color = "grey60", linewidth = 0.3)
}

geom_estimate <- function(...) {
  ggplot2::geom_pointrange(
    ggplot2::aes(xmin = .data$lower, xmax = .data$upper), # nolint: object_usage_linter.
    shape = 16,
    size = 0.3,
    linewidth = 0.45,
    ...
  )
}

save_figure <- function(plot, stem, width = 7, height = 4.5, dpi = 180) {
  dir.create(dirname(stem), showWarnings = FALSE, recursive = TRUE)
  ggplot2::ggsave(paste0(stem, ".pdf"), plot, width = width, height = height)
  if ("--png" %in% commandArgs(trailingOnly = TRUE)) {
    ggplot2::ggsave(paste0(stem, ".png"), plot, width = width, height = height, dpi = dpi)
  }
  invisible(paste0(stem, ".pdf"))
}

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

roads <- read_tab("road_curves")
roads$road <- factor(roads$road, levels = c("local", "major"),
                     labels = c("Residential streets", "Major roads"))
roads$city <- factor(roads$city, levels = c("delhi", "hcmc"),
                     labels = c("Delhi", "Ho Chi Minh City"))
road_plot <- ggplot(roads, aes(level, share, color = city, linetype = city)) +
  geom_vline(xintercept = 85, linewidth = .3, color = "grey65") +
  geom_line(linewidth = .8) +
  geom_point(data = subset(roads, level == 85), size = 2.1) +
  facet_wrap(~road) +
  scale_color_manual(values = unname(paper_palette[c("accent", "ink")])) +
  scale_linetype_manual(values = c("solid", "dashed")) +
  scale_x_continuous(breaks = seq(65, 105, 10)) +
  scale_y_continuous(limits = c(0, 100), breaks = seq(0, 100, 25)) +
  labs(x = "Threshold (dB)", y = "Locations reaching threshold (%)", color = NULL, linetype = NULL) +
  theme_paper() + theme(legend.position = "top")
save_figure(road_plot, "figs/road_curves", width = 7, height = 3.4)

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
