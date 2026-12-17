# Delhi sound meter audit

Run from the soundscape root. For the paper, start with
[Noise summaries and location checks](#noise-summaries-and-location-checks).
Only the historical annotation steps below require the JPEGs. Run `make images`
to regenerate them from `data/frames/` before opening a review or running
a model. The original Gemini export has a frame assignment problem. The paper
uses Astra readings verified against the actual images.

## Check the old assignments offline

```sh
python3 scripts/delhi_recovery.py
```

The script reads the full May 23 JSON, the June 12 review CSV and the separate
192-frame Gemini sample. In data/annotations/models/candidates.csv, rows are
zero-based positions in the original full JSON. A source row is a hypothesis
about where the reading for this frame ended up. A blank source means no
assignment. A blank candidate with a source means the model recorded no number.

For each 100 consecutive frames, search for saved readings that match explicit
review entries at the same offsets. The last batch contains 28 frames, so
test both possible alignments. Require three exact matches and a lead of two
over the next candidate. Drop any block overlapping another unique proposal
with two or more matches. The final short block is left unresolved. This
cannot detect every within-block swap. The sample column excludes all 500
review frames and tests agreement with another run of the same model.
No candidates enter the OpenAI run.

## Read the displays again

On this Mac, double-click [Run-Delhi.command](../Run-Delhi.command) in Finder
to start or resume the paid run in Terminal. It uses Homebrew Python and the
Terminal session's OPENAI_API_KEY. Leave the Mac open and connected. Check
data/annotations/models/run.log for progress. A second launch cannot submit
while the first process holds the run lock. The launcher checks for the
expected unauthorized response to a credential-free request before upload.
Run `./Run-Delhi.command --dry-run` to check the images without sending any.

The equivalent Python commands are below.

```sh
uv run scripts/delhi_batch.py
uv run scripts/delhi_batch.py --submit
uv run scripts/delhi_batch.py --submit --production
```

The first command checks the inputs and builds batches in memory without
submitting them. The second requires OPENAI_API_KEY for the organization with
the grant. Check its balance and expiration before submission. Each request
sends one 720p JPEG, a frame identifier, and the transcription instructions.
No review answer or GPS table is included. The last command reuses completed
jobs and processes the remaining frames with the selected model. It also works
from a fresh start. Keep the same output directory and run one process at a time.

Start with GPT-5.4 mini. Ten frames check the response format and token use.
The other 490 complete the review. Only 468 entries contain explicit readings.
The form carried the original answer forward for the other 32. A model must
get at least 445 of 468 within 1 dB and miss by more than 5 dB on at most
four. An unreadable answer counts against accuracy. Only if mini fails these
criteria does GPT-5.4 get the same review. If both fail, stop before production.
A malformed or incomplete batch stops the run without escalating. Out-of-range
review numbers remain in the comparison so their errors can be counted. Any
value outside 30 to 130 dB disqualifies that model because the review rows
will enter the final file. Production rejects out-of-range values outright.
The reviewers saw the old readings and the comparison set selects the model.
It cannot provide a blind estimate of final accuracy.

Check comparison.csv and scores.json in data/annotations/models. Each score lists
the number within 1 dB, the number off by more than 5 dB and the denominator.
Each job saves its ID, input digest, raw results, and estimated cost from usage.
No automatic retries. If a job ticket lacks an ID, reconcile the input file
and digest with the provider before restoring the ID. Deleting tickets risks
double billing. A partial batch stops the run. Preserve all results for review.

At 1280 by 720, 40 by 23 patches times 1.2 gives 1,104 image tokens.
The reservation allows 2,048 total input tokens and 64 output tokens per frame.
The mini review reserves $0.46. Including review and production, the full run
reserves $11.61 if mini passes or $39.15 if GPT-5.4 passes after mini fails.
The selected model reuses its 500 review predictions. The $40 local limit
covers this directory only. It cannot check the grant or prevent other usage.
Recheck [rates](https://developers.openai.com/api/docs/pricing) and
[image accounting](https://developers.openai.com/api/docs/guides/images-vision)
before reuse. The 25 production jobs run sequentially. Each
[Batch job](https://developers.openai.com/api/docs/guides/batch) can take 24 hours.

The final openai.json keeps the original frame order and GPS. Responses are
joined by filename and image digest. The script stops on missing or duplicate
IDs, incomplete responses, invalid values, unexpected token use or more than
15% unreadable production images in a job. Inspect disagreements and missing
displays before rebuilding any geographic analysis.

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

Run `make rider` to rebuild `data/rider/readings.json` offline. This runs
the route tool's exporter in a temporary directory and then applies the
Delhi rules in `scripts/00_prepare_rider.py` before any matching. The
manifest, logs and photographs remain unchanged.

1. Exclude missing minima or maxima (two submissions) and minima above
   maxima (two more). These categories take precedence over photo duplicates.
2. Compare the SHA-256 hashes of the remaining photos. For the same image,
   require agreement on the meter values, day, itinerary, note and road type.
   Stop for review if they conflict. Keep the earliest timestamp, breaking
   ties by ID. Keep records without photos when their readings are valid.
3. Pass the 459 retained IDs to air and video matching. The JSON's
   `exclusions` array records each rejected ID and reason. For repeats it
   also includes the retained ID and photo hash.

The two repeated photos came from stops 15.8 and 42.4 on May 14. Counting
the repeated entries separately would give a 44.44 percentage point gap
across days. Counting each once gives 44.15. Filtering before matching also
resolves one previously ambiguous video match and two air matches.

The exporter uses the OpenStreetMap Nominatim reverse lookup at zoom 18.
It takes the returned type only for features in the highway category.
The 464 cached coordinate pairs cover 465 submissions because two stops shared
coordinates. Of the 459 usable stops, 29 lack a road type. They contribute
to overall summaries and drop out of road comparisons. Reusing the cache
keeps the road classifications fixed as the map changes.

## Include the rider air measurements

Run `make analysis` from the project root with the neighboring
streetaqi and missing-women-rider-route-tool checkouts available. This is
an offline join. The script checks each air ID, reading, timestamp and photo
against the rider export. The raw field called co contains the values stored
as CO2 in streetaqi. The monitor has distinct CO and CO2 fields. For example,
day 9 photo 001 shows CO of 0 and CO2 of 414. The spot readings are PM2.5 in
micrograms per cubic meter and CO2 in parts per million. No AQI is calculated.

In data/rider, air_noise retains all air rows. The rider_stops
table also includes every unmatched retained rider noise record. Both are written
in CSV and Parquet. A pair requires the same day, itinerary and part, a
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

Run `python3 scripts/delhi_review.py` after the comparison. It checks that
shuffling the original JSON rows with Python seed 42 reproduces every reviewed
frame in order. The first 500 include the ten used to check the API. Every
frame had equal draw probability. Longer videos supplied more frames, and
the 468 explicitly entered values are a subset selected during review.

Open data/annotations/models/review.html in place. It reads original JPEGs by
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
cannot estimate overall accuracy. review_order.csv contains the answers and
should be consulted after independent entry. Join exports by frame_path.

Run `uv run scripts/delhi_batch.py --sol-review --submit` to reproduce the
GPT-6.2 Sol comparison using the same images. Sol uses low reasoning effort
because it does not accept none. This path cannot start production. Run the
review builder again to include Sol in the same order. Existing results are
reused by input hash. Sol estimates include the separate cache write rates.

## Compare fresh readings

Run `python3 scripts/delhi_reread.py /path/to/delhi-second-readings.csv`.
The folder named from the export hash retains the original, the matched
rows and the agreement counts. Each sensitivity check drops the first 5,
10 or 16 positions in the review queue. The browser export contains no
timestamps, so this may differ from actual entry order. Numeric agreement
uses all readable second entries, with missing predictions counted as
misses. Compare earlier human readings only for explicit entries. Do not
extrapolate from the deliberately difficult first group to all frames.

## Compare Astra and Sol on the smaller sample

The Astra run used the same ten pilot frames, then the first 335 remaining
frames in the original shuffled order. Review batches use low reasoning and
128 output tokens after the pilot used 13 to 57. Only validation is enabled.
The two saved batches cost about $2.16 including cache writes. Rerun the
offline comparison with the same second reading export.

```sh
python3 scripts/delhi_compare.py data/annotations/models/reread-77a0247ac308/export.csv
```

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

From soundscape, use the following commands. Without --submit the first
script checks the old readings and constructs the requests offline. With
--submit it reuses saved results when present and otherwise sends 200
requests to OpenAI. The second script is offline.

```sh
python3 scripts/delhi_repeat.py --submit
python3 scripts/delhi_votes.py
```

In data/annotations/models/sol_votes.csv, majority requires two identical
numbers, median requires three numbers, and consensus averages the closest
pair if they are at most 1 dB apart. Equally close pairs get equal weight.
Keep missing results blank. The score file reports agreement within 1 dB
over all numeric human references. A blank model reading counts as a miss
but contributes no squared error. Each shared MSE column compares the same
frames as the first draw. The second human readings are a separate check
on a deliberately selected subset. No values replace the original series.

## Full Astra run

The selected production model is GPT-6.3 Astra. The selection followed the
model comparison. It did not pass the original automatic acceptance criteria.
On the 322 overlapping frames with an explicit first review, 279 Astra
answers were within 1 dB, seven missed by more than 5 dB and 31 were blank.
These readings are model annotations. In particular, the roughly 15% missing
in the initial 345 images warrant examining the settings in which readings
are absent before estimating noise exposure.

From the soundscape root, use these commands for the full run.

```sh
uv run scripts/delhi_astra.py
uv run scripts/delhi_astra.py --submit
uv run scripts/delhi_check.py
```

The first command builds requests in memory and checks sizes. The second
is a paid operation if any jobs are still missing. It reuses the original 345
Astra image responses and the tickets for all subsequent jobs. Keep all job
directories intact. Each new batch contains up to 600 JPEGs. Limit the
number of outstanding jobs to ten. The $99 local limit includes estimated
spending on prior comparisons and the full reservation for pending batches.
The 128-token output allowance and 1,280-token input reservation include
room above the measured review usage. The reservation charges a 30-minute
cache write for every input token. No client-side spending check accounts
for other applications using the same grant. The worker uses the study's
fixed frame inventory and 720p files. Keep both unchanged when resuming.

Once every job has a ticket, resume with
`uv run scripts/delhi_astra.py --collect && uv run scripts/delhi_check.py`.
This checks each request digest and only downloads existing jobs. The 35%
unreadable threshold stops paid submissions. Downloading already paid
results continues even if a video shows no meter. Inspect the counts in
each usage.json before analysis.

In data/annotations/models the final astra_all.csv and astra_all.json contain
one record per original frame. The checker validates the order, reads the
raw response by the filename and image hash, and reconciles usage with
each job. It adds road information from the existing geocoded file by
checking the original frame and GPS fields, then writes astra_all.parquet
and astra_costs.csv. Use the final tables instead of astra_progress files,
which are interim checkpoints.

| Field | Meaning |
|---|---|
| raw_db | Meter transcription in dB, blank if the model abstained |
| decibel | Numeric reading in the study range of 30 through 130 dB |
| status | ok, display_unreadable or out_of_range |
| confidence | Empty in CSV and JSON because the model was not asked for a probability |
| job | Directory containing the raw response and job ticket |
| batch_id | Provider batch identifier in Parquet |
| sha256 | Digest of the exact JPEG in Parquet |

Keep the separate human readings and historical analysis unchanged. Never
substitute zeros for missing observations. A missing response is an error,
whereas an explicit null transcription counts as a completed annotation.

The completed run recovered four rejected requests from batches 005 and
006 in astra-retry-001. Keep output.jsonl and errors.jsonl for those two
original jobs. The collector checks the retry payload against the rejected
IDs. The checker writes astra_review.csv for the 468 explicit first readings,
sorted by absolute difference from Astra. second_db records later targeted
rereadings separately. Neither review changes the model output.

## Noise summaries and location checks

From soundscape run `make analysis`. The numbered scripts use the existing local StreetScope
Delhi GPS index and its separate day 8 CSV, the GoPro EXIF dumps,
the route plan in the neighboring rider tool, `data/annotations/models/astra_all.parquet`,
`data/annotations/models/astra_review.csv`, `data/rider/rider_stops.csv` and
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
within 180 seconds. dt is its signed time difference in seconds and dist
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
Road class comes from the existing map labels, separate from legal zoning.

Run `make paper` with the inputs above, the local route plan, StreetScope
sampled points, ../geoestimate, uv, XeLaTeX and latexmk. Run `make manuscript`
to compile the same manuscript from the saved figures and tables.

The main outcome is a rider maximum of at least 85 dB. In data/derived/days.csv,
local and major are percentages on residential and major roads. The latter
combine trunk, primary and secondary roads. Only days with both groups
contribute. data/derived/contrasts.csv gives each eligible day equal weight.
For itinerary and two-hour checks, form pairs within smaller groups,
then average paired groups within day. Intervals use the t distribution
with the number of paired days minus one degrees of freedom. Their
interpretation depends on independence across days. No weighting of
stops by waypoint selection probabilities is justified. The analysis
is exploratory. The threshold and exclusions were chosen after seeing
the pooled results. data/derived/windows.csv uses fractions, with one row per
road group, for the linked 20-second comparisons.

For the equal-stop comparison, data/derived/stops.csv holds one row per
distinct link within 50 meters. Its video fields are typical (median),
average (arithmetic mean of dB), energy (mean on the power scale converted
back to dB), and loudest (maximum display). max_db is the rider maximum.
data/derived/stop_summary.csv reports summaries across all linked stops, plus
major minus residential differences averaged over days with both classes.
Compute the difference between the two maximum gaps within days before
estimating its uncertainty. windows.csv separately restricts duration.
