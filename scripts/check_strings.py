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
call = re.compile(r'\b(?:Text|Label|Section|Picker|LabeledContent|LocalizedStringKey|Button|Toggle|navigationTitle\(Text)\(\s*"((?:[^"\\]|\\.)*)"')
ret = re.compile(r'return\s+"((?:[^"\\]|\\.)*)"')
tern = re.compile(r'LocalizedStringKey\([^)]*\?\s*"([^"]+)"\s*:\s*"([^"]+)"\)')
for f in src.rglob("*.swift"):
    s = f.read_text(encoding="utf-8")
    for m in call.finditer(s):
        k = m.group(1)
        # interpolasyon -> %@ anahtarı
        used.add(strip_interp(k))
    # yalnız LocalizedStringKey döndüren fonksiyon/özelliklerdeki return'ler (SF Symbol adları vb. hariç)
    for m in re.finditer(r'(?:->|:)\s*LocalizedStringKey\s*\{', s):
        rest = s[m.end():]
        end = re.search(r'\n\s*(?:(?:private|public|static|fileprivate)\s+)*(?:func|var|let|struct|enum|class|extension)\b', rest)
        used.update(ret.findall(rest[:end.start()] if end else rest))
    for a, b in tern.findall(s):
        used.update([a, b])
    used.update(re.findall(r'\bkey:\s*"([^"]+)"', s))
    for line in re.findall(r'\bdetail:([^\n]*)', s):
        used.update(re.findall(r'"([a-z][a-z0-9_]*)"', line))

# dinamik anahtarlar
eng = (root / "Engine" / "Sources" / "MDPEngine")
link = re.search(r'enum LinkStatus[^{]*\{(.*?)\n\}', (eng / "LinkHealth.swift").read_text(), re.S).group(1)
used.update("link_" + c for c in re.findall(r'case (\w+)', link))
fake = re.search(r'enum FakeScenario[^{]*\{(.*?)func state', (eng / "FakeRobot.swift").read_text(), re.S).group(1)
used.update("scenario_" + c for c in re.findall(r'case (\w+)', fake))

def enum_cases(file, name):
    text = (eng / file).read_text()
    body = re.search(r'enum ' + name + r'[^{]*\{(.*?)\n\}', text, re.S).group(1)
    return re.findall(r'case (\w+)', body)
tasktext = (eng / "TaskEngine.swift").read_text()
used.update("crit_" + c for c in re.findall(r'Criterion\("(\w+)"', tasktext))
for prefix, file, name in (("task_", "TaskEngine.swift", "TaskKind"),
                           ("taskdesc_", "TaskEngine.swift", "TaskKind"),
                           ("ended_", "TaskEngine.swift", "EndReason"),
                           ("motion_", "MotionTracker.swift", "MotionState"),
                           ("dir_", "MotionTracker.swift", "MotionDirection"),
                           ("box_", "BoxMonitor.swift", "BoxStatus")):
    used.update(prefix + c for c in enum_cases(file, name))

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
