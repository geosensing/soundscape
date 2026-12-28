# Street Noise in Delhi and Ho Chi Minh City

[Manuscript](ms/soundscape.pdf) · [LaTeX](ms/soundscape.tex) · [References](ms/references.bib) · [Image archive](https://doi.org/10.5281/zenodo.25619874)

The main result is the share of filmed locations where the meter reached
85 dB on video, on major roads and on residential streets. We show the
riders' logged maxima beside it, which cover more locations. Each location
counts once, using its highest reading across visits. We compare streets
within each city. The meters were set to FAST in Delhi and SLOW in Ho Chi
Minh City, so levels are not comparable between them.

At filmed stops that reached 85 dB, we estimate total time at or above that
level and count returns after an intervening lower reading. The 99 Delhi stops
marked as traffic stops or jams are left out, and the appendix reports Delhi
with them. The appendix fits stop-level regressions with date fixed effects
and CR2 intervals clustered by date.

## Build the paper

From the repository root with XeLaTeX, BibTeX and latexmk installed,
run `make` to compile the paper using saved exhibits or
`make paper` to regenerate the analysis first. Neither command submits
inference jobs. `make check` builds the paper and runs the analysis checks.
GitHub runs the public subset with `Rscript --vanilla tests/public.R`.
The full checks require the local annotations and field records.

The analysis runs in R (4.4 or newer). Install its dependencies once.

```r
install.packages(c("arrow", "data.table", "digest", "dplyr", "geodist",
                   "ggplot2", "jsonlite", "kableExtra", "knitr", "clubSandwich",
                   "R.utils", "readr", "sf", "stringr", "tidyr"))
```

Run the scripts in the order specified by the Makefile. Shared functions live in [R/](R/).
Run `Rscript --vanilla scripts/04_figures.R --png` for local PNG copies.

The full analysis needs both cities' local annotations, the HCMC extraction metadata and neighboring project
data listed in [the data and methods guide](scripts/DELHI.md#noise-summaries-and-location-checks).
A checkout without those local inputs can still compile the saved exhibits.

| Step | Output |
|---|---|
| [00 Prepare rider records](scripts/00_prepare_rider.R) | Deduplicated noise readings, an exclusion log and [air matches](scripts/DELHI.md#include-the-rider-air-measurements) |
| [01 Match roads](scripts/01_roads.R) | Both cities' screened stops, daily comparisons and alternative road distances |
| [01 Prepare data](scripts/01_prepare_data.R) | Checked rider readings, corrected sample times and candidate locations under `data/derived/` |
| [02 Summarize](scripts/02_summarize.R) | Clip, threshold and road summaries under `data/derived/` |
| [Prepare HCMC](scripts/hcmc.R) | Frame annotations, extraction audit and test exclusions |
| [06 Compare video schedules](scripts/06_cities.R) | Per-clip maxima and schedule comparisons |
| [07 Group locations](scripts/07_locations.R) | Location maxima, visit counts and linked video results |
| [03 Estimate](scripts/03_estimate.R) | Delhi summaries by day and [manuscript values](ms/values.tex) |
| [03 Compare cities](scripts/03_comparisons.R) | Road contrasts, stop summaries, matched windows and post-stratified shares under `data/derived/`, plus [manuscript values](ms/comparisons.tex) |
| [04 Figures](scripts/04_figures.R) | [Road distributions](figs/road_curves.pdf) and [stop estimates](figs/stop_gaps.pdf) |
| [05 Tables](scripts/05_tables.R) | Road contrasts on [video](tabs/contrasts_video.tex) and in the [logs](tabs/contrasts_log.tex), [stop summaries](tabs/stop_summary.tex), [road mix](tabs/road_mix.tex), [weighted shares](tabs/post_strata.tex) and every other table in the paper |

Code in `R/` is shared by at least two scripts. Everything else lives in the script that uses it.

The original export assumed 50 frames per second for every clip.
Use the frame rates from the camera metadata and check the location
flags before geographic analysis.

## Data and Image Recovery

[Zenodo](https://doi.org/10.5281/zenodo.25619874) holds all 26,931 JPEGs
used to transcribe the meters. The [archive README](scripts/ZENODO_INPUTS.md)
explains how to match a frame to a reading and verify both ZIPs. The record
is public. Access to the images is restricted to protect bystanders' privacy.

The analysis uses the saved readings. After removing the extracted JPEGs,
keep the verified `images.csv` in `data/archives/zenodo-720p/`, the HCMC
extraction metadata and the separate rider records, including their photos.
The pipeline checks the archived inventory against the HCMC annotations
when the extracted frame directory is absent. A partial frame directory
still fails the local inventory check.

| Location | Contents |
|---|---|
| `data/frames/` | Optional working copies of the original Delhi frames |
| `data/exif/` and `data/gps/` | Camera metadata and telemetry for 192 videos |
| `data/samples/` | Sample membership and seed, with references to the source images |
| `data/annotations/human/` and `data/annotations/batches/` | Original human reviews and batch records grouped by model family |
| `data/annotations/` | Verified meter readings in `readings.parquet`, matched reviews in `validation.parquet` and estimated OpenAI spending in `costs.csv` |
| `data/annotations/false_peaks.csv` | Frames wrongly read as 85 dB or more, which `scripts/06_cities.R` treats as unreadable |
| `data/annotations/meter_settings.csv` | Stops whose photo shows SLOW in Delhi or FAST in Ho Chi Minh City |
| `data/rider/` | Rider observations, fixed road labels and local air measurements |
| `data/derived/` | Rebuildable intermediate files |

The paper uses the saved readings and validation tables. Human exports, OpenAI jobs and
generated datasets stay local. The [annotation guide](scripts/DELHI.md#meter-annotation)
covers offline reconstruction, blind review and archived jobs.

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

## Shared data and project boundaries

[The input manifest](data/sources.csv) records paths and SHA-256 checksums.
[R/inputs.R](R/inputs.R) verifies each upstream file before use. By default
these projects are siblings of Soundscape. To use another checkout, set the
environment variable in the second column to its root.

| Producer | Environment variable | Inputs |
|---|---|---|
| [mw_bikecam_india](https://github.com/geosensing/mw_bikecam_india) | `MW_BIKECAM_INDIA` | Delhi GPS index, day 8 track and sampled points |
| [mw_rider_routes](https://github.com/Arun3107/missing-women-rider-route-tool) | `MW_RIDER_ROUTES` | Planned itineraries |
| [streetaqi](https://github.com/geosensing/streetaqi) | `STREETAQI` | Air readings, photo hashes and field flags |

Some field files are local. A Git checkout alone cannot restore them.
Soundscape owns meter interpretation, linkage rules, exclusions, estimates
and exhibits. The [historical collection tools](https://github.com/geosensing/soundscape/tree/d7f42e9)
cover raw video processing, paid submissions and uploads. The current
workflow starts from saved observations and never submits a job.

## Rider data

[The rider export](data/rider/readings.json) contains 459 usable stops from 465 submissions.
Run `Rscript --vanilla scripts/00_prepare_rider.R` to rebuild it offline and match air
measurements. The local `data/rider/rider_stops.parquet` preserves unmatched
observations from both sources. `make paper` runs this step before video matching.
See [rider provenance](scripts/DELHI.md#rider-noise-records)
and [air measurements](scripts/DELHI.md#include-the-rider-air-measurements).

## License

MIT

## Ho Chi Minh City meter frames

Run `Rscript --vanilla scripts/hcmc.R` with the verified Drive metadata
in `data/archives/hcmc`. The video EXIF summary and extraction
audit live in `data/hcmc`. The original compressed EXIF files stay in the
download. The script matches videos by Drive ID, checks counts per video
and writes `data/derived/hcmc/frames.parquet` and `gps_issues.csv`. Missing
coordinates do not disqualify a frame. Use --annotations-only for the raw audit without rider logs.

With Python 3.13+, Pillow 12 and OpenAI SDK 2, use the Delhi protocol from
`c309b66`. Run `python3 scripts/downsample.py` for 1280 × 720 JPEGs at quality
85 under `data/frames_720p/hcmc`. Then `python3 scripts/hcmc_batch.py` writes an
offline plan with image IDs, payload sizes and hashes. It keeps only one
request group in memory. The ten pilot frames span the ordered inventory.
The remaining groups contain at most 600 images each and at most 190 MB after encoding.

The options `--submit-pilot` and `--submit-full-usd LIMIT` incur charges.
The latter requires completed pilot results and includes pilot cost in the
limit. It checks one group first, allows three active jobs through four completed
groups, then targets eight after the fifth passes. The budget can limit this further.
The file `data/annotations/hcmc/throughput.jsonl` tracks cumulative completed
requests and active jobs at each poll. It collects ready
jobs in any order. All outstanding jobs still count against the budget. Verify authorization
and rates first. The budget uses historical Delhi rates. Inspect any partial
job before retrying. Job tickets, responses and usage stay in the pilot and production folders
under `data/annotations/hcmc/batches/`. Run `Rscript --vanilla scripts/check_hcmc.R`
to reconcile saved results. Add `--complete` to require every planned frame.
Run `Rscript --vanilla scripts/hcmc.R --annotations-only` to refresh frame data.
A completed null means absent, hidden, ambiguous or unreadable. Missing results
stay pending. Out-of-range values stay in raw_db only. Check all ten against
the originals and review cost and errors before expanding. Run
`PYTHONPATH=scripts python3 -m unittest discover -s tests -p test_hcmc.py`
to replay a local Delhi batch.

To verify the publication as a depositor, run `python3 scripts/check_zenodo.py`
with the Zenodo token configured in `~/.config/zenodo.ini`. It checks the DOI,
file access and five published checksums. It also checks local copies when
present. To verify downloaded images against the annotation inputs, put the
two ZIPs in `data/archives/zenodo-720p/` and run `python3 scripts/zenodo_inputs.py`
with Python 3.14, Pillow and the local transcription inventories. With no ZIPs,
that command needs the original Delhi frames and the 720p Ho Chi Minh City frames.

For local [original-resolution packaging](scripts/ZENODO.md), run
`python3 scripts/zenodo_images.py` with both cities' original images and
the Delhi inventory available. It checks archive members against originals
and writes the ZIPs and checksums in `data/archives/zenodo`. Review image
privacy, permissions, access settings and license before upload.

The HCMC preparation command also writes the manuscript counts in
`ms/hcmc-values.tex` and the coverage counts that `scripts/05_tables.R` turns into `tabs/hcmc.tex`.
Run `make manuscript` to rebuild the PDF from the saved exhibits.

The video analysis in scripts/06_cities.R writes city_clips.csv and
city_results.csv under data/derived and generates the manuscript values.
scripts/05_tables.R makes the table. A clip contributes to the peak denominator when it has at least
one usable observation under that schedule. The paired sensitivity rows
keep the same clips while varying the sampling schedule.

## Stops and locations

Run python3 scripts/hcmc_rider.py with requests, Pillow and the configured
mw_rider_routes checkout next door. The saved snapshot and photos stay in
data/rider/hcmc. The shared R/rider.R screen drops whole-word test labels
in notes or titles before validation and photo matching. Inspect each city's
rider_exclusions.csv under data/derived. The video_exclusions.csv file
identifies HCMC clips ending up to five minutes before a test submission.
The transcription archive includes the 720p images from all ten test recordings.

Use GDAL with OSM support. Put the [Vietnam extract](https://download.geofabrik.de/asia/vietnam.html)
in data/rider/maps/vietnam.osm.pbf and use the bikecam India extract
at the path in scripts/rider_maps.sh. Run sh scripts/rider_maps.sh delhi
and sh scripts/rider_maps.sh hcmc once. Check the source files against
scripts/rider_maps.sha256 with shasum -a 256 -c scripts/rider_maps.sha256.
Rolling extracts change over time. Retain the original local copies.
Maps © [OpenStreetMap contributors](https://www.openstreetmap.org/copyright).

Each stop receives the nearest motor road within 25 meters. For the
separate location analysis, complete-linkage clustering limits the distance
between any two stops at a site to 25 meters. Both analyses also run with
10 and 50 meters. A diameter of zero in location_results.csv denotes
separate visits. Inspect locations.csv for one maximum per site and
site_members.parquet for the contributing stops. The latter also holds the
marked Delhi traffic stops, which locations.csv leaves out. These files and raw
rider coordinates stay local.

### Study-area road lengths

Run `Rscript --vanilla scripts/road_length.R ../mw_bikecam_india/sampling/delhi/boundaries/delhi_boundary.geojson`
after building the two local map layers. The script checks the Delhi boundary
hash and uses the HCMC urban-core rectangle from StreetSight's sampling
configuration. It clips mapped roads to each footprint and writes kilometers
by OpenStreetMap class to `data/derived/road_length.csv`. Major roads include
trunk, primary and secondary ways. Divided roads can have separate mapped
lines for each direction. The script reports results with and without
service roads.

The footprints have different geographic definitions. These road lengths
describe the sampling areas only. Run this step before `make paper`, which uses
them to post-stratify the appendix estimates. Each city is weighted by its own
road kilometers. The results are in road_mix.csv and post_strata.csv under data/derived.
