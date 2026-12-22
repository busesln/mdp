#!/usr/bin/env python3
"""Yerelleştirme denetimi: koddaki her anahtar en.lproj VE tr.lproj içinde olmalı; iki dosyanın
anahtar kümesi aynı olmalı. CI'da çalışır (Linux). Kullanım: python3 scripts/check_strings.py"""
import re, sys, pathlib

root = pathlib.Path(__file__).resolve().parent.parent
src = root / "App" / "Sources"

def load(lang):
    text = (root / "App" / "Resources" / f"{lang}.lproj" / "Localizable.strings").read_text(encoding="utf-8")
    return set(re.findall(r'^"((?:[^"\\]|\\.)*)"\s*=', text, re.M))

en, tr = load("en"), load("tr")
errors = []
for k in sorted(en ^ tr):
    errors.append(f"yalnız {'en' if k in en else 'tr'} dosyasında: {k}")

def strip_interp(k):
    """\\( ... ) interpolasyonlarını (iç içe parantez dahil) %@ ile değiştir."""
    out, i = "", 0
    while i < len(k):
        if k.startswith("\\(", i):
            depth, i = 1, i + 2
            while i < len(k) and depth:
                depth += {"(": 1, ")": -1}.get(k[i], 0)
                i += 1
            out += "%@"
        else:
            out += k[i]; i += 1
    return out

used = set()
call = re.compile(r'\b(?:Text|Label|Section|Picker|LabeledContent|LocalizedStringKey|Button|navigationTitle\(Text)\(\s*"((?:[^"\\]|\\.)*)"')
ret = re.compile(r'return\s+"((?:[^"\\]|\\.)*)"')
tern = re.compile(r'LocalizedStringKey\([^)]*\?\s*"([^"]+)"\s*:\s*"([^"]+)"\)')
for f in src.rglob("*.swift"):
    s = f.read_text(encoding="utf-8")
    for m in call.finditer(s):
        k = m.group(1)
        # interpolasyon -> %@ anahtarı
        used.add(strip_interp(k))
    used.update(ret.findall(s))
    for a, b in tern.findall(s):
        used.update([a, b])

# dinamik anahtarlar
eng = (root / "Engine" / "Sources" / "MDPEngine")
link = re.search(r'enum LinkStatus[^{]*\{(.*?)\n\}', (eng / "LinkHealth.swift").read_text(), re.S).group(1)
used.update("link_" + c for c in re.findall(r'case (\w+)', link))
fake = re.search(r'enum FakeScenario[^{]*\{(.*?)func state', (eng / "FakeRobot.swift").read_text(), re.S).group(1)
used.update("scenario_" + c for c in re.findall(r'case (\w+)', fake))

# sistem/teknik literal'ler (çeviri gerekmez)
ignore = {"", "MDP"}
for k in sorted(used - ignore):
    if k.endswith("_"):   # "link_" + ..., "scenario_" + ... gibi dinamik önek; yukarıda ayrıca eklendi
        continue
    if k not in en:
        errors.append(f"anahtar eksik (en/tr): {k!r}")

if errors:
    print("\n".join(errors))
    sys.exit(1)
print(f"strings ok: {len(en)} anahtar, kodda {len(used - ignore)} kullanım")
