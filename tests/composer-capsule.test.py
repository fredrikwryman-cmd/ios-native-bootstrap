import pathlib
import re

s = pathlib.Path("App/Studio/index.html").read_text(encoding="utf-8")
for tok in ["--composer-bg:#FBFCFB", "width:83.7209%!important",
            "width:91.7548%!important", "min-height:72px", "border-radius:36px",
            "background:#E6F4EC", "caret-color:#009768", "syncComposerKb",
            "line-height:1.25!important", "margin-bottom:46.17px!important",
            "margin-bottom:12px!important"]:
    assert tok in s, f"Missing {tok}"
capsule = s.split("/* RABBIT RELAY: Single-Capsule", 1)[1].split("</style>", 1)[0]
assert "¡important" not in capsule and "!eimportant" not in capsule
adapter = s.split('<style id="native-studio-adapter">', 1)[1].split("</style>", 1)[0]
assert not re.search(r"\.composer\s*\{", adapter), "legacy native override defeats capsule geometry"
kb = s.split("const syncComposerKb = () => {", 1)[1].split("  };", 1)[0]
assert "translateY" not in kb and "kbLift" not in kb and "style.transform" not in kb
assert "msg.placeholder = m === 'note' ? 'Hemlig anteckning…' : 'Meddelande'" in s
assert 'id="send"' not in s and 'class="mic-badge"' not in s
assert 'width:48px!important;height:48px!important' in capsule
assert 'background:#F9E5E5!important' in capsule
assert 'padding:11.5px 11px!important' in capsule
assert 'font-size:16px!important' in capsule
# The composer redesign treats whitespace-only input as empty (5f619f4).
assert 'msg.value.trim().length > 0' in s
assert 'window.rabbitNativeKeyboard' in s
assert 'maximum-scale' not in s and 'user-scalable=no' not in s
host = pathlib.Path("App/StudioHost.swift").read_text(encoding="utf-8")
assert 'container.keyboardLayoutGuide.usesBottomSafeArea = false' in host
assert 'webView.bottomAnchor.constraint(equalTo: container.keyboardLayoutGuide.topAnchor)' in host
assert '.ignoresSafeArea(.keyboard, edges: .bottom)' in host
print("COMPOSER_TEST_OK")
