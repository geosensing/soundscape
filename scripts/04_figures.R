library(ggplot2)
library(patchwork)
source("R/theme.R")

read_tab <- function(name) read.csv(file.path("data/derived", paste0(name, ".csv")))
thresholds <- subset(read_tab("thresholds"), dB >= 65 & dB <= 85)
roads <- subset(read_tab("roads"), stops >= 20)
roads <- roads[order(-roads$pct), ]

# Make both denominators visible and keep the two percentage scales identical.
share_panel <- function(title, labels, share) {
  panel <- data.frame(title, label = factor(labels, levels = rev(labels)), share)
  ggplot(panel, aes(share, label)) +
    geom_point(shape = 16, size = 1.9, color = paper_palette["ink"]) +
    geom_text(aes(label = sprintf("%.1f", share)), nudge_x = 5, hjust = 0,
              size = 3, color = paper_palette["ink"]) +
    scale_x_continuous(limits = c(0, 100), breaks = seq(0, 100, 25)) +
    facet_wrap(~title) +
    labs(x = NULL, y = NULL) +
    theme_paper() +
    theme(strip.text = element_text(hjust = 0))
}
frames <- share_panel("Frames reaching each level (%)",
                      paste(thresholds$dB, "dB"), thresholds$pct_readable)
stops <- share_panel("Stops reaching 85 dB (%)",
                     sprintf("%s (%d)", tools::toTitleCase(roads$road_type), roads$stops),
                     roads$pct)
save_figure(frames + stops, "figs/readings", width = 7.1, height = 2.4, png = TRUE)

days <- read_tab("days")
days <- days[order(days$date), ]
main <- read_tab("contrasts")[1, ]
stopifnot(all.equal(mean(days$gap), main$gap), nrow(days) == main$days)
labels <- sprintf("%s  (%d / %d)", format(as.Date(days$date), "%b %d"),
                  days$major_n, days$local_n)
days$row <- factor(labels, levels = rev(c(labels, "Mean across days")))
summary_row <- data.frame(row = "Mean across days", gap = main$gap,
                          lower = main$low, upper = main$high)
# Only the mean has a repeated-day sampling interpretation.
daily <- ggplot(days, aes(gap, row)) +
  geom_zero() +
  geom_point(shape = 16, size = 1.8, color = paper_palette["ink"]) +
  geom_estimate(data = summary_row, color = paper_palette["accent"]) +
  scale_y_discrete(limits = levels(days$row)) +
  scale_x_continuous(breaks = seq(0, 80, 20), limits = c(-2, 80)) +
  labs(x = "Share reaching 85 dB, major minus residential (percentage points)", y = NULL) +
  theme_paper()
save_figure(daily, "figs/days", width = 7, height = 4.1, png = TRUE)

stops <- read_tab("stop_summary")
stops$row <- factor(stops$summary, levels = rev(stops$summary))
stops$lower <- stops$low
stops$upper <- stops$high
road_gaps <- ggplot(stops, aes(gap, row, color = summary == "Video median")) +
  geom_zero() +
  geom_estimate() +
  scale_color_manual(values = c(paper_palette["ink"], paper_palette["accent"]) |> unname(),
                      guide = "none") +
  scale_x_continuous(breaks = seq(-5, 25, 5), limits = c(-5, 25)) +
  labs(x = "Major minus residential roads (dB)", y = NULL) +
  theme_paper()
save_figure(road_gaps, "figs/stop_gaps", width = 6.5, height = 2.1, png = TRUE)
