# Street Noise in Delhi

[Manuscript](ms/soundscape.pdf) · [LaTeX](ms/soundscape.tex) · [References](ms/references.bib)

How often does a meter reach a high level during a visit, and how often
does it display that level at an individual moment? The paper compares
major and residential roads on the same field days in Delhi. Rider logs
supply visit maxima. GoPro recordings let us compare visits over the
same sampling window. Some records describe the same stop.

## Build the paper

From the repository root with uv, XeLaTeX, BibTeX and latexmk installed,
run `make` to compile the paper using saved exhibits or
`make paper` to regenerate the analysis first. Neither command submits
inference jobs. `make check` builds the paper and runs tests and lint.

Summaries use R with `arrow` and `dplyr`. The paper uses PDF figures.
Run `Rscript --vanilla scripts/04_figures.R --png` for local PNG copies.

Figures use `ggplot2` and `patchwork`. Tables use `knitr` and `kableExtra`. [R/theme.R](R/theme.R)
provides the shared paper theme used by `quota_spending` and `know_hidden`.

The full analysis needs the local annotations and neighboring project
data listed in [the data and methods guide](scripts/DELHI.md#noise-summaries-and-location-checks).
A checkout without those local inputs can still compile the saved exhibits.

| Step | Output |
|---|---|
| [00 Prepare rider records](scripts/00_prepare_rider.py) | Deduplicated noise readings, an exclusion log and [air matches](scripts/DELHI.md#include-the-rider-air-measurements) |
| [01 Prepare data](scripts/01_prepare_data.py) | Checked rider readings, corrected sample times and candidate locations under `data/derived/` |
| [02 Summarize](scripts/02_summarize.R) | Clip, threshold and road summaries under `data/derived/` |
| [03 Estimate](scripts/03_estimate.py) | Day pairs, contrasts, stop summaries and matched windows under `data/derived/`, plus [manuscript values](ms/values.tex) |
| [04 Figures](scripts/04_figures.R) | [Paired differences](figs/days.pdf), [stop estimates](figs/stop_gaps.pdf) and [reading distributions](figs/readings.pdf) |
| [05 Tables](scripts/05_tables.R) | [Road contrasts](tabs/contrasts.tex) and [stop summaries](tabs/stop_summary.tex) |

The original export assumed 50 frames per second for every clip.
Use the frame rates from the camera metadata and check the location
flags before geographic analysis.

## Data and image recovery

| Location | Contents |
|---|---|
| `data/frames/` | Original JPEGs extracted from the GoPro recordings, stored locally |
| `data/exif/` and `data/gps/` | Camera metadata and telemetry for 192 videos |
| `data/samples/` | Sample membership and seed, with references to the source images |
| `data/annotations/human/` and `data/annotations/batches/` | Original human reviews and batch records grouped by model family |
| `data/annotations/` | Verified meter readings in `readings.parquet`, matched reviews in `validation.parquet` and estimated OpenAI spending in `costs.csv` |
| `data/rider/` | Rider observations, fixed road labels and local air measurements |
| `data/derived/` | Rebuildable intermediate files |

The paper uses the two saved Parquet files. Human exports, OpenAI jobs and
generated datasets stay local. The [annotation guide](scripts/DELHI.md#meter-annotation)
covers offline reconstruction, blind review and recovery of interrupted jobs.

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
| `create-archives` | Create tar.gz for Dataverse |

## Rider data

[The rider export](data/rider/readings.json) contains 459 usable stops from 465 submissions.
Run `uv run scripts/00_prepare_rider.py` to rebuild it offline and match air
measurements. The local `data/rider/rider_stops.parquet` preserves unmatched
observations from both sources. `make paper` runs this step before video matching.
See [rider provenance](scripts/DELHI.md#rider-noise-records)
and [air measurements](scripts/DELHI.md#include-the-rider-air-measurements).

## License

MIT
