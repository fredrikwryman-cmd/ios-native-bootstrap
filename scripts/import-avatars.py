import os
import re
import tempfile
import zipfile
from pathlib import Path
from PIL import Image

REPO_ROOT = Path(__file__).resolve().parent.parent
SEARCH_DIRS = [
    Path.cwd(),
    Path.home() / "Downloads",
    Path(r"C:\Users\fredr\Downloads"),
]

def natural_key(text: str):
    return [int(c) if c.isdigit() else c.lower() for c in re.split(r"(\d+)", text)]

def find_source_sheets(temp_dir: Path) -> list[Path]:
    extracted = []
    zip_names = ["Avatarer_40.zip", "Avatarer_Bild_11-20.zip"]
    for zname in zip_names:
        for base in SEARCH_DIRS:
            zpath = base / zname
            if zpath.exists():
                sub = temp_dir / zpath.stem
                sub.mkdir(parents=True, exist_ok=True)
                with zipfile.ZipFile(zpath, "r") as zf:
                    zf.extractall(sub)
                pngs = sorted(sub.rglob("*.png"), key=lambda p: natural_key(p.name))
                extracted.extend(pngs)
                break

    if len(extracted) == 20:
        return extracted

    found_map = {}
    for base in SEARCH_DIRS:
        if not base.exists():
            continue
        for p in base.rglob("Bild_*.png"):
            m = re.search(r"Bild_(\d+)\.png$", p.name, re.IGNORECASE)
            if m:
                idx = int(m.group(1))
                if 1 <= idx <= 20 and idx not in found_map:
                    found_map[idx] = p

    if len(found_map) == 20:
        return [found_map[i] for i in range(1, 21)]

    raise FileNotFoundError(
        f"Hittade inte alla 20 källbilder (hittade {len(extracted)} via zip, {len(found_map)} via Bild_XX.png)."
    )

def find_avatar_destination() -> tuple[Path, str]:
    for p in REPO_ROOT.rglob("avatar-01.*"):
        if ".git" not in p.parts:
            return p.parent, p.suffix.lower()
    dest = REPO_ROOT / "App" / "Resources" / "Avatars"
    dest.mkdir(parents=True, exist_ok=True)
    return dest, ".jpg"

def main():
    dest_dir, existing_ext = find_avatar_destination()
    out_ext = ".jpg" if existing_ext not in (".jpg", ".jpeg", ".webp") else existing_ext

    with tempfile.TemporaryDirectory() as tmp:
        sheets = find_source_sheets(Path(tmp))
        assert len(sheets) == 20, f"Förväntade 20 ark, fick {len(sheets)}"

        for old in dest_dir.glob("avatar-*.*"):
            old.unlink()

        avatar_index = 1
        total_bytes = 0
        trim = 4

        for sheet_path in sheets:
            with Image.open(sheet_path) as im:
                im = im.convert("RGB")
                w, h = im.size
                hw, hh = w // 2, h // 2
                quadrants = [
                    (0 + trim, 0 + trim, hw - trim, hh - trim),
                    (hw + trim, 0 + trim, w - trim, hh - trim),
                    (0 + trim, hh + trim, hw - trim, h - trim),
                    (hw + trim, hh + trim, w - trim, h - trim),
                ]
                for box in quadrants:
                    crop = im.crop(box).resize((384, 384), Image.Resampling.LANCZOS)
                    out_file = dest_dir / f"avatar-{avatar_index:02d}{out_ext}"
                    if out_ext in (".jpg", ".jpeg"):
                        crop.save(out_file, format="JPEG", quality=85, optimize=True, progressive=True)
                    elif out_ext == ".webp":
                        crop.save(out_file, format="WEBP", quality=85, method=6)
                    else:
                        crop.save(out_file, format="PNG", optimize=True)
                    total_bytes += out_file.stat().st_size
                    avatar_index += 1

        print(f"Importerade 80 avatarer till {dest_dir} (total storlek: {total_bytes / (1024 * 1024):.2f} MB)")

if __name__ == "__main__":
    main()
