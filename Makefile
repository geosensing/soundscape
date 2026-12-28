.PHONY: manuscript paper check

# Compile the saved exhibits without field data or API access.
manuscript:
	cd ms && latexmk -xelatex -interaction=nonstopmode -halt-on-error soundscape.tex

paper:
	Rscript --vanilla scripts/00_prepare_rider.R
	Rscript --vanilla scripts/01_roads.R
	Rscript --vanilla scripts/01_prepare_data.R
	Rscript --vanilla scripts/02_summarize.R
	Rscript --vanilla scripts/check_hcmc.R --complete
	Rscript --vanilla scripts/hcmc.R
	Rscript --vanilla scripts/06_cities.R
	Rscript --vanilla scripts/07_locations.R
	Rscript --vanilla scripts/03_estimate.R
	Rscript --vanilla scripts/03_comparisons.R
	Rscript --vanilla scripts/04_figures.R
	Rscript --vanilla scripts/05_tables.R
	$(MAKE) manuscript

check: paper
	Rscript --vanilla tests/analysis.R
