# Street Noise in Delhi

[Manuscript](ms/soundscape.pdf) · [LaTeX](ms/soundscape.tex) · [References](ms/references.bib)

How often does a meter reach a high level during a visit, and how often
does it display that level at an individual moment? The paper compares
major and residential roads on the same field days in Delhi. Rider logs
supply visit maxima. GoPro recordings let us compare visits over the
same sampling window. Some records describe the same stop.

## Build the paper

From the repository root with uv, XeLaTeX, BibTeX and latexmk installed,
run `make manuscript` to compile the paper using saved exhibits or
`make paper` to regenerate the analysis first. Neither command submits
inference jobs. `make check` builds the paper and runs tests and lint.

Figures use `ggplot2` and `patchwork`. Tables use `knitr` and `kableExtra`. [R/theme.R](R/theme.R)
provides the shared paper theme used by `quota_spending` and `know_hidden`.

The full analysis needs the local annotations and neighboring project
data listed in [the data and methods guide](scripts/DELHI.md#noise-summaries-and-location-checks).
A checkout without those local inputs can still compile the saved exhibits.

| Step | Output |
|---|---|
| [01 Prepare data](scripts/01_prepare_data.py) | Corrected sample times and candidate locations under `data/derived/` |
| [02 Summarize](scripts/02_summarize.py) | Clip, threshold and road summaries under `data/derived/` |
| [03 Estimate](scripts/03_estimate.py) | Day pairs, contrasts, stop summaries and matched windows under `data/derived/`, plus [manuscript values](ms/values.tex) |
| [04 Figures](scripts/04_figures.R) | [Paired differences](figs/days.pdf), [stop estimates](figs/stop_gaps.pdf) and [reading distributions](figs/readings.pdf) |
| [05 Tables](scripts/05_tables.R) | [Road contrasts](tabs/contrasts.tex) and [stop summaries](tabs/stop_summary.tex) |

The original export assumed 50 frames per second for every clip.
Use the frame rates from the camera metadata and check the location
flags before geographic analysis. Older results under `output/analysis*`
and `output/comparison/` predate the corrected transcription.

### Raw Video (Harvard Dataverse)

Raw GoPro recordings with embedded GPS telemetry:

| Archive | Size | Videos |
|---------|------|--------|
| `delhi_04_30_2026.tar.gz` | 1.9 GB | 8 |
| `delhi_05_01_2026.tar.gz` | 618 MB | 4 |
| `delhi_05_03_2026.tar.gz` | 2.0 GB | 18 |
| `delhi_05_04_2026.tar.gz` | 2.0 GB | 20 |
| `delhi_05_05_2026.tar.gz` | 2.0 GB | 22 |
| `delhi_05_06_2026.tar.gz` | 2.0 GB | 24 |
| `delhi_05_07_2026.tar.gz` | 416 MB | 3 |
| `delhi_05_08_2026.tar.gz` | 1.9 GB | 22 |
| `delhi_05_09_2026.tar.gz` | 1.9 GB | 24 |
| `delhi_05_13_2026.tar.gz` | 1.6 GB | 27 |
| `delhi_05_14_2026.tar.gz` | 1.9 GB | 17 |
| **Total** | **18 GB** | **192** |

---

## Pipeline Commands

| Command | Description |
|---------|-------------|
| `extract-frames` | Extract JPEG frames from video |
| `downsample` | Resize frames to 720p |
| `extract-exif` | Extract video metadata |
| `extract-gps` | Extract GPS from GoPro telemetry |
| `build-manifest` | Combine metadata into manifest.json |
| `ocr-readings` | OCR sound meter values |
| `viewer` | Generate HTML viewer for QC |
| `analyze` | Generate GoPro analysis tables and figures |
| `analyze-rider` | Generate rider data analysis with road type breakdown |
| `compare-locations` | Compare rider and GoPro locations for overlap |
| `create-archives` | Create tar.gz for Dataverse |

## Rider Data Pipeline

For data collected via the [rider route tool](https://github.com/soodoku/missing-women-rider-route-tool), conversion scripts are in that repo:

```bash
cd ../missing-women-rider-route-tool

# Sound data -> soundscape
python3 export_sound.py \
    --manifest exports/2026-05-24/manifest.json \
    --output ../../geosensing/soundscape/output/rider \
    --geocode

# Pollution data -> streetaqi
python3 export_pollution.py \
    --manifest exports/2026-05-24/manifest.json \
    --output ../../geosensing/streetaqi/data/rider \
    --city delhi \
    --geocode
```

### Analyze Rider Data

```bash
# Generate rider-specific analysis (by road type, traffic conditions)
uv run soundscape analyze-rider --readings output/rider/readings.json

# Compare rider and GoPro locations for spatial overlap
uv run soundscape compare-locations \
    --rider output/rider/readings.json \
    --gopro "output/readings/delhi_full_*.json"
```

## License

MIT
