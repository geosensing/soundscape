.PHONY: manuscript analysis paper check lint test clean setup extract images verify-images sample rider

# Default build uses the exhibits in Git. No field data or API access required.
manuscript:
	cd ms && latexmk -xelatex -interaction=nonstopmode -halt-on-error soundscape.tex

analysis: rider
	uv run scripts/delhi_air.py
	uv run scripts/01_prepare_data.py
	uv run scripts/02_summarize.py
	uv run --no-project --with ../geoestimate --with pyarrow python scripts/03_estimate.py
	Rscript --vanilla scripts/04_figures.R
	Rscript --vanilla scripts/05_tables.R

paper: analysis
	$(MAKE) manuscript

check: paper test lint

test:
	uv run --extra dev pytest -q

lint:
	uv run --extra dev ruff check src tests scripts
	uv run --extra dev ruff format --check src tests

clean:
	cd ms && latexmk -c soundscape.tex

# Optional acquisition steps. The paper never launches a paid batch.
setup:
	uv sync --extra dev
	@command -v ffmpeg
	@command -v exiftool

rider:
	uv run python ../missing-women-rider-route-tool/export.py --type sound \
		--manifest data/rider/export-2026-05-24/manifest.json \
		--location-cache data/rider/location_cache.json --no-geocode \
		--output data/derived/rider
	uv run python scripts/00_prepare_rider.py
	rm data/derived/rider/readings.json
	rmdir data/derived/rider

extract:
	uv run soundscape extract-exif --input data/delhi
	uv run soundscape extract-gps --input data/delhi
	uv run soundscape extract-frames --input data/delhi

images:
	@test -n "$$(find data/frames -name '*.jpg' -print -quit)" || (echo "Missing original frames in data/frames" && exit 1)
	uv run soundscape downsample
	uv run soundscape build-manifest --frames-dir data/frames_720p

verify-images: images
	uv run scripts/delhi_check.py

sample: images
	uv run soundscape sample-frames
