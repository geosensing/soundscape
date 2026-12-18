.PHONY: manuscript paper check

# Compile the saved exhibits without field data or API access.
manuscript:
	cd ms && latexmk -xelatex -interaction=nonstopmode -halt-on-error soundscape.tex

paper:
	uv run scripts/00_prepare_rider.py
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
