"""Local printing, scanning, and image export for Office Suite Print."""
import os
from pathlib import Path
import re
import subprocess
from tempfile import NamedTemporaryFile

from PIL import Image, ImageEnhance, ImageOps

PAPER = {"A4": (210, 297), "Letter": (215.9, 279.4), "4 × 6": (101.6, 152.4), "5 × 7": (127, 177.8)}
PAPER_MEDIA = {"A4": "A4", "Letter": "Letter", "4 × 6": "na_index-4x6_4x6in", "5 × 7": "na_5x7_5x7in"}


def command(*args, timeout=15, stdout=subprocess.PIPE):
    """Run a desktop utility with no shell expansion and stable output labels."""
    try:
        run = subprocess.run(args, stdout=stdout, stderr=subprocess.PIPE, timeout=timeout,
                             env=dict(os.environ, LC_ALL="C"), check=False)
    except FileNotFoundError as error:
        raise RuntimeError(f"{args[0]} is missing. Install the Fedora dependencies in the README.") from error
    except subprocess.TimeoutExpired as error:
        raise RuntimeError(f"{args[0]} timed out. Check the device connection and try again.") from error
    if run.returncode:
        raise RuntimeError(run.stderr.decode(errors="replace").strip() or f"{args[0]} exited with {run.returncode}.")
    return run.stdout.decode(errors="replace") if run.stdout is not None else ""


def printers():
    result = {}
    for line in command("lpstat", "-p").splitlines():
        fields = line.split(maxsplit=2)
        if len(fields) == 3 and fields[0] == "printer":
            result[fields[1]] = fields[2]
    return result


def printer_choices(printer):
    options = {}
    if printer:
        for line in command("lpoptions", "-p", printer, "-l").splitlines():
            header, separator, choices = line.partition(":")
            keyword = header.split("/", 1)[0]
            if separator and keyword in {"MediaType", "InputSlot", "PageSize", "PrintQuality", "Duplex", "ColorModel"}:
                options[keyword] = [choice.lstrip("*") for choice in choices.split()]
    return options


def submit(printer, path, copies=1, options=None):
    if not printer:
        raise ValueError("Select a printer on the dashboard.")
    args = ["lp", "-d", printer, "-n", str(copies)]
    for option, value in (options or {}).items():
        if value:
            args += ["-o", f"{option}={value}"]
    return command(*args, "--", str(Path(path).resolve()), timeout=30).strip()


def scanners():
    output = command("scanimage", "-f", "%d%n%v %m%n", timeout=35)
    fields = output.splitlines()
    return [(fields[i], fields[i + 1].strip() or fields[i])
            for i in range(0, len(fields) - 1, 2) if fields[i]]


def scan_page(device, path, dpi=300):
    if not device:
        raise ValueError("Select a scanner first.")
    try:
        with open(path, "wb") as output:
            command("scanimage", "--device-name", device, "--format=png", "--resolution", str(dpi),
                    stdout=output, timeout=120)
        with Image.open(path) as image:
            image.verify()
    except Exception:
        Path(path).unlink(missing_ok=True)
        raise


def flatten(image):
    rgba = image.convert("RGBA")
    result = Image.new("RGB", image.size, "white")
    result.paste(rgba, mask=rgba.getchannel("A"))
    return result


def center_crop(image, ratio):
    if not ratio:
        return image.copy()
    width, height = image.size
    w = max(1, round(min(width, height * ratio)))
    h = max(1, round(min(height, width / ratio)))
    x, y = (width - w) // 2, (height - h) // 2
    return image.crop((x, y, x + w, y + h))


def adjust(image, brightness, contrast, color, sharpness, grayscale):
    result = flatten(image)
    for enhancer, value in ((ImageEnhance.Brightness, brightness), (ImageEnhance.Contrast, contrast),
                            (ImageEnhance.Color, color), (ImageEnhance.Sharpness, sharpness)):
        if value != 1:
            result = enhancer(result).enhance(value)
    return ImageOps.grayscale(result).convert("RGB") if grayscale else result


def print_page(image, paper, landscape=False, margin_mm=12.7, dpi=150):
    width, height = PAPER[paper]
    if landscape:
        width, height = height, width
    pixels = tuple(round(mm * dpi / 25.4) for mm in (width, height))
    margin = round(margin_mm * dpi / 25.4)
    if min(pixels) <= margin * 2:
        raise ValueError("Margins are too large for the selected paper.")
    page = Image.new("RGB", pixels, "white")
    photo = ImageOps.contain(flatten(image), (pixels[0] - margin * 2, pixels[1] - margin * 2),
                             Image.Resampling.LANCZOS)
    page.paste(photo, ((pixels[0] - photo.width) // 2, (pixels[1] - photo.height) // 2))
    return page


def write_pdf(path, images, dpi):
    if not images:
        raise ValueError("Add at least one page.")
    destination = Path(path)
    with NamedTemporaryFile(dir=destination.parent, suffix=".pdf", delete=False) as temp:
        temporary = Path(temp.name)
    try:
        images[0].save(temporary, "PDF", resolution=dpi, save_all=True, append_images=images[1:])
        os.replace(temporary, destination)
    finally:
        temporary.unlink(missing_ok=True)


def save_scan_pdf(path, page_paths, dpi):
    pages = []
    try:
        for name in page_paths:
            with Image.open(name) as image:
                pages.append(flatten(image))
        write_pdf(path, pages, dpi)
    finally:
        for image in pages:
            image.close()


def self_test():
    from tempfile import TemporaryDirectory
    from unittest.mock import patch

    with patch(__name__ + ".command", return_value="printer Canon is idle.\n"):
        assert printers() == {"Canon": "is idle."}
    with patch(__name__ + ".command", return_value="airscan:e0:Canon\neSCL Canon\n"):
        assert scanners() == [("airscan:e0:Canon", "eSCL Canon")]
    with TemporaryDirectory() as folder:
        folder = Path(folder)
        photo = Image.new("RGB", (200, 120), "orange")
        assert center_crop(photo, 1).size == (120, 120)
        gray = adjust(photo, 1, 1, 1, 1, True).getpixel((20, 20))
        assert gray[0] == gray[1] == gray[2]
        page = print_page(photo, "4 × 6")
        assert page.size == (600, 900) and page.getpixel((0, 0)) == (255, 255, 255)
        colors = ["royalblue", "crimson", "forestgreen"]
        files = [folder / f"{name}.png" for name in colors]
        for color, file in zip(colors, files):
            Image.new("RGB", (300, 600), color).save(file)
        output = folder / "review.pdf"
        save_scan_pdf(output, [files[2], files[0]], 300)
        data = output.read_bytes()
        assert data.startswith(b"%PDF-") and re.search(rb"/Count\s+2\b", data)
        with patch(__name__ + ".command", return_value="request id is Canon-1") as run:
            assert submit("Canon", output, 2, {"MediaType": "Glossy"}).endswith("Canon-1")
            run.assert_called_once_with("lp", "-d", "Canon", "-n", "2", "-o", "MediaType=Glossy", "--",
                                        str(output.resolve()), timeout=30)
    print("Printer and scanner parsing, photo layout, PDF export, and print command checks passed.")
