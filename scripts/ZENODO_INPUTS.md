# Street Noise in Delhi and Ho Chi Minh City

This archive contains all 26,931 images we used to read sound level meters in two street surveys. Motorcyclists filmed the meters at stops along their routes. We sampled frames from the videos and used GPT-6.3 Astra to transcribe the large digits on the meter in each image.

## Contents

Each ZIP contains one folder of 1280 × 720 pixel JPEGs.

| File | Folder | Survey dates | Images |
|---|---|---|---:|
| `delhi-720p.zip` | `delhi/` | April and May 2026 | 12,728 |
| `hcmc-720p.zip` | `hcmc/` | November and December 2026 | 14,203 |

In Delhi we took every 50th frame. This gave us two images per second in 190 recordings and one per second in two recordings. In Ho Chi Minh City we took the frame nearest each half second.

The archive includes images in which the meter was missing, the digits were illegible or the reading fell outside the meter's range of 30 to 130 decibels. It also includes 733 frames from ten test recordings in Ho Chi Minh City. We excluded those recordings from the analysis, leaving 13,470 frames from 270 recordings there.

## Matching Images to Readings

Each row of `images.csv` describes one JPEG. The columns give the city (`city`), the path inside the ZIP (`member`), the file size in bytes (`bytes`) and the SHA-256 checksum (`sha256`).

For example, `delhi/delhi_04_30_2026_60.1_000050.jpg` comes from recording `delhi_04_30_2026_60.1`. The last six digits give the frame number in the source video. The camera recorded this video at 50 frames per second, so frame 50 falls one second after the start.

To match an image to the project's transcription inventory, take the filename after the last slash in `member`. Match it to the filename in Delhi's `frame_path` or to `frame_filename` in Ho Chi Minh City. The [Soundscape repository](https://github.com/geosensing/soundscape) describes the transcription files and the analysis. This deposit contains the images and their inventory. The rider logs, meter readings and source videos are separate.

## Verifying the Files

We recreated the Delhi images from the original frames using Lanczos resizing and JPEG quality 85. For Ho Chi Minh City we used the saved transcription inputs. We checked each JPEG against the SHA-256 checksum recorded at transcription.

Download all five files into one folder. From that folder, run the following command before extracting the ZIPs.

```sh
shasum -a 256 -c SHA256SUMS
```

The command should report `OK` for both ZIPs, `images.csv` and this README.

## Access

The images can show faces, license plates, phone screens and identifiable locations. Access to the files is restricted. To request access, describe your research purpose and how you will protect the privacy of people in the images.
