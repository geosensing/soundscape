"""Downsample frames for more efficient OCR processing."""

from pathlib import Path

from PIL import Image


def downsample_image(
    input_path: Path,
    output_path: Path,
    target_size: tuple[int, int] = (1280, 720),
    quality: int = 85,
) -> None:
    """Downsample a single image to target size."""
    with Image.open(input_path) as img:
        if img.size != (1920, 1080) or img.format != "JPEG":
            raise ValueError(input_path)
        img_resized = img.resize(target_size, Image.Resampling.LANCZOS)
        img_resized.save(output_path, "JPEG", quality=quality)


def convert(path):
    target = Path("data/frames_720p/hcmc") / path.name
    temp = target.with_suffix(".tmp")
    downsample_image(path, temp)
    temp.replace(target)
    return target.stat().st_size


if __name__ == "__main__":
    from concurrent.futures import ProcessPoolExecutor
    from shutil import disk_usage

    files = sorted(Path("data/archives/hcmc/frames").rglob("*.jpg"))
    if len(files) != 14203 or len({p.name for p in files}) != len(files):
        raise ValueError("Check HCMC frame inventory")
    if disk_usage(".").free < 7_000_000_000:
        raise OSError("Insufficient disk space")
    Path("data/frames_720p/hcmc").mkdir(parents=True, exist_ok=True)
    with ProcessPoolExecutor(max_workers=4) as pool:
        print(len(files), sum(pool.map(convert, files, chunksize=16)))
