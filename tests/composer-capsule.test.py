import pathlib
s = pathlib.Path("App/Studio/index.html").read_text(encoding="utf-8")
for tok in ["--composer-bg:#FBFCFB", "width:83.7209%", "width:91.7548%", "min-height:72px", "border-radius:36px", "background:#E6F4EC", "caret-color:#009768", "syncComposerKb"]:
    assert tok in s, f"Missing {tok}"
print("COMPOSER_TEST_OK")
