import json
import re
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
ASSETS = ROOT / "App" / "Assets.xcassets"

images = []
for index in range(1, 117):
    name = f"avatar-{index:02d}"
    image_set = ASSETS / f"{name}.imageset"
    contents = json.loads((image_set / "Contents.json").read_text())
    image = image_set / contents["images"][0]["filename"]
    assert image.is_file(), f"Missing bundled asset {name}"
    images.append(image)

total_bytes = sum(image.stat().st_size for image in images)
assert 2_000_000 <= sum(image.stat().st_size for image in images[:80]) <= 4_000_000, f"Avatar payload is {total_bytes} bytes"

assert sum(image.stat().st_size for image in images[80:]) <= 30_000_000, total_bytes
assert len(list(ASSETS.glob("avatar-*.imageset"))) == 116

profile = (ROOT / "App" / "ProfileStore.swift").read_text()
assert re.search(r"static let legacyCount = 80\b", profile), "Legacy avatar count changed"

assert any(line.strip() == 'static let count = legacyCount + 36' for line in profile.splitlines()), 'Built-in avatar range is not 1...116'

carousel = (ROOT / "App" / "AvatarCarousel.swift").read_text()
tile = carousel.split("private func tile(_ index: Int) -> some View {", 1)[1].split("// MARK: the caption", 1)[0]
assert ".stroke(" not in tile, "Avatar tile still draws a border around the image"
assert "brackets" not in carousel.lower() and "BracketCorner" not in carousel, "Focus frame still surrounds the centered avatar"
assert "static let cornerRatio: CGFloat = 0.30" in (ROOT / "App" / "AvatarLens.swift").read_text(), "30% squircle geometry changed"

project = (ROOT / "Bootstrap.xcodeproj" / "project.pbxproj").read_text()
assert "path = Assets.xcassets" in project, "Asset catalog is not part of the app bundle"

print(f"PASS: 116 bundled avatars, {total_bytes / (1024 * 1024):.2f} MiB, borderless carousel tiles")
