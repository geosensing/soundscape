# Street noise in Delhi and Ho Chi Minh City — meter transcription images

These are the 26,931 JPEG inputs to the GPT-6.3 Astra meter transcription.
Each image is 1280 by 720 pixels. The two ZIP files contain 12,728 Delhi
frames and 14,203 Ho Chi Minh City frames. Each includes every submitted
frame, even when the display was absent, illegible or outside the analysis
range. The two cities have different recording schedules.

Each row of images.csv gives the city, ZIP member path, file size in bytes,
and SHA-256 digest of the JPEG. The filename identifies the source clip
and ends in the zero-padded frame number. Use the filename to join to
the transcription inventory. Each digest matches the image recorded in
that inventory. The Delhi files were regenerated from original frames
with Lanczos resizing and JPEG quality 85. The HCMC files are the saved inputs.
Run shasum -a 256 -c SHA256SUMS from the download directory to check the files.

The images may reveal bystanders, vehicle plates, phone screens and places.
Retain restricted access pending review of permissions and disclosure risk.
