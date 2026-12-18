# Verify the actual files, including local data that Git does not track.
inputs <- read.csv("data/sources.csv", colClasses = "character")
source_file <- function(key) {
  row <- inputs[match(key, inputs$key), ]
  root <- Sys.getenv(toupper(gsub("-", "_", row$repo)), file.path("..", row$repo))
  path <- file.path(root, row$path)
  if (!file.exists(path)) stop("Missing input: ", path)
  if (digest::digest(file = path, algo = "sha256") != row$sha256) {
    stop("Input changed, review before updating data/sources.csv: ", path)
  }
  path
}
