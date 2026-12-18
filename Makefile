.PHONY: manuscript paper check

# Compile the saved exhibits without field data or API access.
manuscript:
	cd ms && latexmk -xelatex -interaction=nonstopmode -halt-on-error soundscape.tex

paper:
	uv run python ../missing-women-rider-route-tool/export.py --type sound \
		--manifest data/rider/export-2026-05-24/manifest.json \
		--location-cache data/rider/location_cache.json --no-geocode \
		--output data/derived/rider
	uv run python scripts/00_prepare_rider.py
	rm data/derived/rider/readings.json
	rmdir data/derived/rider
	uv run scripts/delhi_air.py
	uv run scripts/01_prepare_data.py
	Rscript --vanilla scripts/02_summarize.R
	uv run --no-project --with ../geoestimate --with pyarrow python scripts/03_estimate.py
	Rscript --vanilla scripts/04_figures.R
	Rscript --vanilla scripts/05_tables.R
	$(MAKE) manuscript

check: paper
	uv run --extra dev pytest -q
	uv run --extra dev ruff check src tests scripts
	uv run --extra dev ruff format --check src tests
