# Delhi sound meter audit

Run from the soundscape root. For the paper, start with
[Noise summaries and location checks](#noise-summaries-and-location-checks).

## Meter annotation

The paper uses the completed Delhi archive. No separate annotation step
is required. To reproduce the transcription and validation results from
the saved responses, run `Rscript --vanilla scripts/validate.R` from the
project root. It matches the hash prefix on each request to the archived
image inventory, checks job IDs, model names, counts and costs, and rebuilds
the tables offline. It does not re-encode or rehash photographs.
All paths below are under `data/annotations/`.

| Path | Contents |
|---|---|
| `human/first_review.csv` and `human/second_review.csv` | Unedited exports. Join the historical paths by the unique JPEG filename. |
| `batches/astra/`, `batches/sol/`, `batches/gpt54/` | Provider responses, request digests, tickets, status and usage for 31 jobs |
| `batches/gemini/` | 192-image pilot, full frame inventory and its geocoded copy |
| `batches/haiku/` | 192-image Haiku pilot, earlier 74-image Claude pilot and both ID maps |
| `inventory.parquet` | Local input frozen at migration from the verified image paths and SHA-256 hashes in the old readings and the two order columns in validation. Preserve it with the human exports. |
| `readings.parquet` | One verified Astra result for each of 12,728 frames, including abstentions |
| `validation.parquet` | One row per image in the 500-frame human draw, in original draw order |
| `costs.csv` | One row per OpenAI batch. Join on `batch_id`. The folder is relative to `batches/`. |

The 74-image `sample_readings.json` and `sample_id_mapping.json` are filed
under Haiku provisionally. The export identifies an Anthropic batch but
omits the model. The [original CLI](https://github.com/geosensing/soundscape/blob/b6667a5/src/soundscape/cli.py#L250-L252)
defaulted to Haiku and also allowed Sonnet. Exclude that pilot from
model-specific comparisons unless the batch metadata confirms the model.

The ledger estimates spending using the historical rates and token usage.
It excludes earlier non-OpenAI jobs. The original Gemini export had frame
assignment errors. Only its frame identities and metadata enter the new
transcription. See the [archived diagnostic](https://github.com/geosensing/soundscape/blob/c309b66/scripts/delhi_recovery.py).

In `validation.parquet`, `review_db` is blank for the 32 untouched entries.
A blank `second_status` means no second review. An explicit unreadable
response has status `unreadable`. Model columns use the exact model IDs.
`astra_pilot` identifies the 345 images in the original comparison even
though Astra eventually read the full sample. `sol_repeated` identifies
the 100 images assigned two additional draws. A blank draw in that subset
indicates abstention. The comparison summaries go to `data/derived/`.

### Collection history

The original [batch script and transcription prompt](https://github.com/geosensing/soundscape/blob/c309b66/scripts/delhi_batch.py),
[full Astra run](https://github.com/geosensing/soundscape/blob/c309b66/scripts/delhi_astra.py)
and [two additional Sol draws](https://github.com/geosensing/soundscape/blob/c309b66/scripts/delhi_repeat.py)
document how the predictions were collected. The [blind review script](https://github.com/geosensing/soundscape/blob/c309b66/scripts/delhi_review.py)
records the historical ordering procedure. To inspect those scripts with
their original imports, run `git archive c309b66 scripts | tar -x -C /path/to/empty-directory`
from a full clone. These scripts use historical paths and can incur API
charges. Rebuild the analysis from saved responses using the R command above.

The [collection revision](https://github.com/geosensing/soundscape/tree/d7f42e9)
preserves JPEG preparation, batch planning, submission and recovery.
The completed archive includes the 345-image pilot, production groups of
up to 600 and one retry of rejected requests. A null is a completed response.

## Rider noise records

The route tool's [field exporter](https://github.com/Arun3107/missing-women-rider-route-tool/blob/ab575f0/export_data.py)
wrote the May 24 manifest and noise logs. The local copies under
`data/rider/export-2026-05-24/` match the route tool's
`exports/export-2026-05-24-174933/` byte for byte for both files.
The manifest SHA-256 is `9207aa34024b7c5f1389c3d546d53274487df35ae97ea969a94398dc9302a969`.

The [sound exporter](https://github.com/Arun3107/missing-women-rider-route-tool/blob/a3983ea/export_sound.py)
and its [successor](https://github.com/Arun3107/missing-women-rider-route-tool/blob/18068c6/export.py)
both reproduce the original 465 submissions from the manifest and the saved
location cache. The plain and geocoded exports agree on all IDs, times,
coordinates and meter readings. Only the geocoded export provides road labels.

Run `Rscript --vanilla scripts/00_prepare_rider.R` to rebuild
`data/rider/readings.json` directly from the field manifest and location cache.
The R script applies the shared rider screen before matching. The
manifest, logs and photographs remain unchanged.

1. Drop test labels first (none in Delhi). Exclude missing minima or maxima (two submissions) and minima above
   maxima (two more). These categories take precedence over photo duplicates.
2. Compare the SHA-256 hashes of the remaining photos. For the same image,
   require agreement on the meter values, day, itinerary, part and note.
   Stop for review if they conflict. Keep the earliest timestamp, breaking
   ties by ID. Keep records without photos when their readings are valid.
3. Pass the 459 retained IDs to air and video matching. The JSON's
   `exclusions` array records each rejected ID and reason. For repeats it
   also includes the retained ID and photo hash.

The two repeated photos came from stops 15.8 and 42.4 on May 14. With the original map labels, counting
the repeated entries separately would give a 44.44 percentage point gap
across days. Counting each once gives 44.15. Filtering before matching also
resolves one previously ambiguous video match and two air matches.

The manuscript uses local centerlines for both cities. The original
exporter uses the OpenStreetMap Nominatim reverse lookup at zoom 18.
It takes the returned type only for features in the highway category.
The 464 cached coordinate pairs cover 465 submissions because two stops shared
coordinates. Of the 459 usable stops, 29 lack a road type. That missingness applies only to the original-label sensitivity check. The shared analysis assigns roads independently from local maps.

## Include the rider air measurements

Run `make paper` from the project root with the neighboring
StreetAQI release available. This is an offline join. StreetAQI verifies
the original log and records a hash for each photograph. Soundscape checks
the release checksum, unique IDs and unique photo hashes before matching. The raw field called co contains the values stored
as CO2 in streetaqi. The monitor has distinct CO and CO2 fields. For example,
day 9 photo 001 shows CO of 0 and CO2 of 414. The spot readings are PM2.5 in
micrograms per cubic meter and CO2 in parts per million. No AQI is calculated.

Stage 00 writes one linked table, `data/rider/rider_stops.parquet`. Its
463 rows include 94 pairs, 365 noise-only stops and four air-only readings.
Select rows with a nonmissing `id` for all 98 air readings or a nonmissing
`noise_id` for all 459 retained noise stops. Noise measurements and location
fields use the `noise_` prefix. The separate `readings.json` keeps the
road labels, traffic flags and exclusion history.

A pair requires the same day, itinerary and part, a
time difference of at most 120 seconds and a distance of at most 50 meters.
These are working thresholds. A positive time difference means air was
recorded later. Zero or multiple candidates leave noise fields empty.
Check noise_candidates for ambiguous stops. This links rider measurements
only. GoPro frames belong to a different collection.

Exclude the laptop photo from field summaries. Retain the two raw CO2
values below 350 ppm but use co2_qc_pass for CO2 summaries. The day 9
photo numbered 021 displays 49 despite failing that check. Missing noise
values remain missing. No air photos leave the machine.

## Verify the sample and read disagreements blind

Run `Rscript --vanilla scripts/review.R` with the original JPEGs in
`data/frames/`. The saved draw order comes from shuffling the original JSON
rows with Python seed 42. The R validator checks the first export against
this order and all three 500-image pilot runs. The first 500 include the ten used to check the API. Every
frame had equal draw probability. Longer videos supplied more frames, and
the 468 explicitly entered values are a subset selected during review.

Open `data/derived/review.html` in place. It reads original JPEGs by
relative path. Click to zoom around the pointer. Enter the number and press
Enter to advance, or use Unreadable. Back and Compare reveal the old answers
after a decision. Export a CSV before closing the browser. A separate browser
profile starts fresh. No CSV edits or previous answers are needed.

The first 16 mix 12 shared large discrepancies with four checks where both
models were within 1 dB. Positions 17–77 mix 51 other large discrepancies with
ten checks. Positions 78–117 include the remaining 34 readings where either
model was missing or more than 1 dB off, and six checks. Positions 118–149
cover the 32 without explicit entries. The rest complete the frame sample.
The ordering depends only on the two GPT-5.4 runs. This targeted first pass
cannot estimate overall accuracy. The `position` field in
`validation.parquet` gives this order. Join exports by image filename.

## Compare fresh readings

Run `Rscript --vanilla scripts/review.R /path/to/delhi-second-readings.csv`.
This archives a new review separately. The published comparison always uses the original second export.
Additional imports go to `human/` under a name derived from the file hash.
Agreement counts go to `data/derived/`. Each sensitivity check drops the first 5,
10 or 16 positions in the review queue. The browser export contains no
timestamps, so this may differ from actual entry order. Numeric agreement
uses all readable second entries, with missing predictions counted as
misses. Compare earlier human readings only for explicit entries. Do not
extrapolate from the deliberately difficult first group to all frames.

## Compare Astra and Sol on the smaller sample

The Astra run used the same ten pilot frames, then the first 335 remaining
frames in the original shuffled order. Review batches use low reasoning and
128 output tokens after the pilot used 13 to 57. The two saved batches cost about $2.16 including cache writes.
Validation replays them locally.

The comparison uses the shared frame IDs. Missing predictions count against
agreement within 1 dB and are reported separately from numerical errors above
5 dB. The 41 numeric second readings come from the first 58 review positions,
which oversample difficult images. Treat these as a separate check.

astra_subsamples.csv reports the proportion of all subsets of each size
where each model leads on agreement within 1 dB. It counts ways to draw
Astra-only successes, Sol-only successes, and frames where both succeed or
both fail from the 322 scored images without replacement. This describes
sensitivity to sample size within this panel. It does not estimate the
probability that a model would win on a new collection.

## Does repeating Sol help?

The first 100 explicitly scored frames in the original shuffled order that
also have Astra results form the comparison. Select by frame ID before
looking at whether either model supplied a number. Each Sol baseline comes
from the existing response matched by file stem and JPEG digest. The two
additional requests use distinct IDs in a single batch. They keep the same
prompt, image, model and low reasoning effort. Their total output allowance
is 96 tokens instead of 1,024 given the prior maximum of 58. They are
repeated calls. Independence of their errors is an empirical question.

Validation uses the 200 saved responses in `sol-repeat` and the original
Sol draw. It never requests new draws.

In `data/derived/sol_vote_scores.csv`, majority requires two identical
numbers, median requires three numbers, and consensus averages the closest
pair if they are at most 1 dB apart. Equally close pairs get equal weight.
Keep missing results blank. The score file reports agreement within 1 dB
over all numeric human references. A blank model reading counts as a miss
but contributes no squared error. Each shared MSE column compares the same
frames as the first draw. The second human readings are a separate check
on a deliberately selected subset. No values replace the original series.

## Full Astra run

The archive covers 12,728 images from 192 videos. Each custom ID combines
the JPEG filename stem with the first 16 hex characters of its SHA-256
digest. The validator joins by ID regardless of response order, checks
the original frame and GPS fields and writes the full digest in Parquet.

| Field | Meaning |
|---|---|
| raw_db | Meter transcription in dB, blank if the model abstained |
| decibel | Numeric reading in the study range of 30 through 130 dB |
| status | ok, display_unreadable or out_of_range |
| batch_id | Provider batch identifier in Parquet |
| sha256 | Digest of the exact JPEG in Parquet |

Keep the separate human readings and historical analysis unchanged. Never
substitute zeros for missing observations. A missing response is an error,
whereas an explicit null transcription counts as a completed annotation.

The completed run recovered four rejected requests from batches 005 and
006 in astra-retry-001. Keep output.jsonl and errors.jsonl for those two
original jobs. The validator checks the retry results against the rejected
IDs. In `validation.parquet`, 468 frames have explicit first readings.
`second_db` records later targeted rereadings separately. Neither review changes the model output.

## Noise summaries and location checks

From soundscape run `make paper`. The numbered scripts use the existing local StreetScope
Delhi GPS index and its separate day 8 CSV, the GoPro EXIF dumps,
the route plan in the neighboring rider tool, `data/annotations/readings.parquet`,
`data/annotations/validation.parquet`, `data/rider/rider_stops.parquet` and
`data/rider/readings.json`. Stage 01 reads the rider JSON directly and checks
coordinates and both meter values against the field export for every retained ID.
Use data/derived/frames.parquet for elapsed_s. Original
timestamp_seconds assumes 50 fps, but 190 of 192 videos have 100 fps.
The last sampled frame must fall within one sampling interval of the
EXIF video track end. Do not use the original coordinates for mapping.

In data/derived/location_check.csv, ts is the camera creation time. Subtract lag
(the daily median camera minus GPS clock difference in seconds, interpolated
from May 5 and 7 for the GPS reset on May 6) to estimate UTC start. Use
the sole rider noise record within 120 seconds after the clip ends.
gap records that delay and rd identifies the itinerary. lat/lon preserve
the original clip coordinates. r_lat/r_lon are candidate rider positions.
meters compares those two where both are geographically plausible.
slat/slon come from the StreetScope point nearest the midpoint in time
within 180 seconds. Identical fixes duplicated under day 7 and day 8
IDs use the day 8 label from the supplemental track. dt is its signed time difference in seconds and dist
is approximate distance in meters from the rider. Use within_50m for
the stricter subset. Both time windows and the distance cutoff are
exploratory. A nearby route does not establish an exact microphone position.
db is the clip median, mid the midpoint of rider minimum and maximum.
Neither enters the match. The two collections often cover the same stops.

In data/derived/clips.csv energy_db is 10 log10 of the mean of 10^(dB/10) among readable
samples within a clip. Average these estimates equally across clips.
energy_without_100 drops readings of 100 dB and above as a sensitivity check.
These snapshots cannot establish continuous exposure. run85 marks five
consecutive samples at or above 85 dB. Missing readings break a run.
thresholds.csv includes worst-case missing-data bounds by frame and
pct_time weighted by the sampling interval among readable frames.
roads.csv uses only rider stops with both readings and minimum <= maximum.
Road class comes from the closest mapped motor road within 25 meters, separate from legal zoning.

Run `make paper` with the inputs above, the local route plan, StreetScope
sampled points, R, XeLaTeX and latexmk. Run `make manuscript`
to compile the same manuscript from the saved figures and tables.

The main outcome is a video maximum of at least 85 dB. The rider maximum is
reported beside it. Claude viewed every frame read as 85 dB or more, and
data/annotations/false_peaks.csv lists the ones it judged false. Most were filmed
while the display changed, and three show the start-up test. The analysis
treats them as unreadable. Frames read below 85 dB were not checked. In data/derived/days.csv,
local and major are percentages on residential and major roads. The latter
combine trunk, primary and secondary roads. Only days with both groups
contribute. The 99 stops marked as traffic stops or jams are left out here and in every
main estimate. data/derived/contrasts.csv reports fixed-effects regressions
by city at the stop level, for the video and the logged maximum. Each stratum with m major and r residential
stops receives weight proportional to m*r/(m+r). Strata are dates,
date by route part, or date by local two-hour period. Inference uses
clubSandwich CR2 clustered by date with Satterthwaite degrees of freedom.
The curves in road_curves.csv use one maximum per location and measure.
video_locations.csv holds the video counts by road class.
road_locations.csv includes all other and unmatched sites in a third
group so all locations count toward the overall city estimates. No weighting of
stops by waypoint selection probabilities is justified. The appendix
post-stratifies road classes to mapped kilometers, with and without the marked
traffic stops. This corrects the mix of classes, not the choice of stops within one. The analysis
is exploratory. The threshold and exclusions were chosen after seeing
the pooled results. data/derived/windows.csv reports percentages for each city and road group. The 20-second comparison requires exactly one linked clip per stop.

For the equal-stop comparison, data/derived/stops.csv holds one row per
stop with a video match within 50 meters. Pool readable frames across clips from the same stop. Its video fields are typical (median),
average (arithmetic mean of dB), energy (mean on the power scale converted
back to dB), and loudest (maximum display). max_db is the rider maximum.
The columns readable and at85 count readable samples and the subset
reaching 85 dB. For stops with at85 greater than zero, divide at85 by
readable before taking the median across stops in each city.
data/derived/stop_summary.csv reports summaries across all linked stops, plus
major minus residential coefficients with date fixed effects.
Compute the difference between the two maximum gaps within days before
estimating its uncertainty. windows.csv separately restricts duration.

For both cities, data/derived/duration.csv gives seconds at or above 85 dB,
unreadable time, returns after an observed dip and total recorded time.
Each sample covers the time nearest its timestamp within its recording.
Returns never span recording boundaries. The _1s columns repeat the calculation
using whole seconds on the same visits. The manuscript conditions on a peak
in the full set of readings for both schedules.
