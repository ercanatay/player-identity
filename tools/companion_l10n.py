#!/usr/bin/env python3
"""Localization of the iPhone companion (spec §95.6, §96): its own compact catalog.

The companion does not use the Mac catalog (tools/l10n_keys.py); it has only the keys below.

Sources:
  KEYS below                          key list + Turkish and English values
  tools/companion-l10n/<lang>.json    the other 24 languages ({ "key": "value" }); a missing key
                                      gets the English text as a placeholder ("translation needed")

Generates:
  PlayerIdentityCompanion/Core/CompanionL10nKey.swift
  PlayerIdentityCompanion/Resources/<lang>.lproj/Localizable.strings   (26 languages)

Usage (from any directory):
  python3 tools/companion_l10n.py            generate every file (and add missing keys to the JSON sources)
  python3 tools/companion_l10n.py --check    verify sources and outputs, write nothing
"""
import argparse
import json
import os
import re
import sys

# (swift case, key, Turkish, English). Technical terms (CID, A2S, jitter, ping) stay untranslated (§96).
KEYS = [
    # Tabs and common actions
    ("tabServers", "tab.servers", "Sunucular", "Servers"),
    ("tabWaits", "tab.waits", "Beklemeler", "Waits"),
    ("tabOwner", "tab.owner", "Sahip", "Owner"),
    ("actionFolder", "action.folder", "Klasör", "Folder"),
    ("actionCopy", "action.copy", "Kopyala", "Copy"),
    ("actionCopied", "action.copied", "Kopyalandı", "Copied"),
    ("actionClose", "action.close", "Kapat", "Close"),

    # Servers (§95.4)
    ("serversMacAgo", "servers.macAgo", "Mac'te %@", "On the Mac %@"),
    ("serversEmpty", "servers.empty", "Mac'ten gelen sunucu yok.", "No servers from the Mac yet."),
    ("verdictBanned", "verdict.banned", "Banlı", "Banned"),
    ("verdictClear", "verdict.clear", "Engel yok", "No block"),
    ("verdictUnreachable", "verdict.unreachable", "Erişilemiyor", "Unreachable"),
    ("verdictUnknown", "verdict.unknown", "Belirsiz", "Unknown"),
    ("verdictNotChecked", "verdict.notChecked", "Henüz kontrol edilmedi", "Not checked yet"),
    ("serverOwner", "server.owner", "Benim sunucum", "My server"),

    # Details (§95.4)
    ("detailLastDecision", "detail.lastDecision", "Son karar (Mac)", "Last decision (Mac)"),
    ("detailFromMac", "detail.fromMac", "Mac'ten gelen özet", "Summary from the Mac"),
    ("detailPlayers", "detail.players", "Oyuncu", "Players"),
    ("detailMap", "detail.map", "Harita", "Map"),
    ("detailQuality", "detail.quality", "Son kalite testi", "Last quality test"),
    ("detailLoss", "detail.loss", "Kayıp", "Loss"),
    ("detailLiveQuery", "detail.liveQuery", "Canlı sorgu", "Live Query"),
    ("detailPingPhone", "detail.pingPhone", "Ping (telefondan ölçüldü)", "Ping (measured from this phone)"),
    ("detailLiveFailed", "detail.liveFailed", "Sunucu yanıt vermedi.", "The server did not answer."),
    ("detailNoBanCheck", "detail.noBanCheck", "Ban kontrolü telefondan yapılmaz; kararlar Mac'ten gelir.", "Bans are never checked from the phone; the decisions come from the Mac."),
    ("qualityGood", "quality.good", "İyi", "Good"),
    ("qualityFair", "quality.fair", "Orta", "Fair"),
    ("qualityPoor", "quality.poor", "Kötü", "Poor"),
    ("qualityUnmeasurable", "quality.unmeasurable", "Ölçülemedi", "Could not be measured"),

    # Waits (§95.4)
    ("waitsEmpty", "waits.empty", "Mac'te aktif bekleme yok.", "No active waits on the Mac."),
    ("waitsNeeds", "waits.needs", "%@ boş yer gerekli", "Needs %@ free"),
    ("waitsReadOnly", "waits.readOnly", "Beklemeler yalnız Mac'te başlatılır ve bitirilir.", "Waits are started and ended on the Mac only."),

    # Owner (§95.4)
    ("ownerEmpty", "owner.empty", "Mac'te sahip sunucusu yok.", "No owner servers on the Mac."),
    ("ownerOngoing", "owner.ongoing", "Kesinti sürüyor", "Outage ongoing"),
    ("ownerLasted", "owner.lasted", "%@ sürdü", "Lasted %@"),
    ("ownerNoOutages", "owner.noOutages", "Kesinti yok", "No outages"),

    # Freshness (§95.4)
    ("staleBanner", "stale.banner", "Mac'ten son veri %@ — Mac kapalı veya uyuyor olabilir.", "Last data from the Mac %@ — the Mac may be off or asleep."),

    # Setup (§95.3)
    ("setupTitle", "setup.title", "Kurulum", "Setup"),
    ("setupChoose", "setup.choose", "Klasör seç", "Choose Folder"),
    ("setupSteps", "setup.steps",
     "1. Mac'te: Ayarlar → Veri → Senkron klasörü → iCloud Drive içinde bir klasör seç.\n2. Mac'te Yenile'ye bas; klasörde status-snapshot.json oluşur.\n3. Burada: Klasör seç → iCloud Drive → aynı klasör.\nUygulama bu klasöre hiçbir şey yazmaz.",
     "1. On the Mac: Settings → Data → Sync Folder → choose a folder inside iCloud Drive.\n2. Press Refresh on the Mac; status-snapshot.json appears in the folder.\n3. Here: Choose Folder → iCloud Drive → the same folder.\nThe app never writes to this folder."),
    ("setupNoFile", "setup.noFile", "Bu klasörde status-snapshot.json yok. Mac'te senkron klasörünün iCloud Drive içinde olduğunu kontrol et.", "There is no status-snapshot.json in this folder. Check that the Mac's sync folder is inside iCloud Drive."),
    ("setupUnreadable", "setup.unreadable", "status-snapshot.json okunamadı (bozuk veya daha yeni bir sürüm).", "status-snapshot.json could not be read (damaged or from a newer version)."),
    ("setupFolderGone", "setup.folderGone", "Klasöre erişilemiyor; yeniden seç.", "The folder can't be opened; choose it again."),

    # Notifications (§95.5)
    ("notifyAllow", "notify.allow", "Bildirimlere izin ver", "Allow Notifications"),
    ("notifyNote", "notify.note", "Bildirimler anlık değildir; iOS arka plan yenilemesine bağlıdır. Anlık uyarı için Mac bildirimleri esastır.", "Notifications are not instant; they depend on iOS background refresh. For instant alerts rely on the Mac's notifications."),
    ("notifyBanChanged", "notify.banChanged", "%1$@: ban kararı değişti — %2$@", "%1$@: ban decision changed — %2$@"),
    ("notifyOutageStarted", "notify.outageStarted", "%@: kesinti başladı", "%@: outage started"),
    ("notifyOutageEnded", "notify.outageEnded", "%1$@: kesinti bitti (%2$@)", "%1$@: outage ended (%2$@)"),
    ("notifySlotFree", "notify.slotFree", "%1$@ sunucusunda yer açıldı (%2$@/%3$@)", "A slot opened on %1$@ (%2$@/%3$@)"),

    # Widget (§95.5)
    ("widgetName", "widget.name", "Oyuncu Kimliği", "Player Identity"),
    ("widgetDescription", "widget.description", "Mac'ten gelen ban kararları ve ilk sunucular.", "Ban decisions from the Mac and your first servers."),
    ("widgetOpenApp", "widget.openApp", "Uygulamayı açıp klasörü seçin", "Open the app and choose the folder"),
    ("widgetMacData", "widget.macData", "Mac: %@", "Mac: %@"),
]

# Same 26 languages as the Mac app (§62.2).
LANGUAGES = ["tr", "en", "de", "fr", "es", "it", "pt", "nl", "sv", "pl", "cs", "ro", "hu", "el", "bg", "uk", "ru",
             "ar", "fa", "hi", "zh-Hans", "ja", "ko", "id", "az", "vi"]
OTHER = [lang for lang in LANGUAGES if lang not in ("tr", "en")]

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SOURCES = os.path.join(ROOT, "tools", "companion-l10n")
SWIFT_OUT = os.path.join(ROOT, "PlayerIdentityCompanion", "Core", "CompanionL10nKey.swift")
RESOURCES = os.path.join(ROOT, "PlayerIdentityCompanion", "Resources")

SPEC = re.compile(r"%(?:\d+\$)?[-+ #0']*\d*(?:\.\d+)?(?:hh|h|ll|l|q|z|t|j|L)?([@dDiuUxXoOfFeEgGcCsSpaA%])")


def specifiers(text):
    return sorted(m.group(1) for m in SPEC.finditer(text) if m.group(1) != "%")


def escape(value):
    return value.replace("\\", "\\\\").replace("\"", "\\\"").replace("\n", "\\n")


def swift_source():
    lines = [
        "// Generated by tools/companion_l10n.py — do not edit by hand.",
        "",
        "/// §95.6 keys of the companion's own catalog (`PlayerIdentityCompanion/Resources/<lang>.lproj/Localizable.strings`).",
        "enum CompanionL10nKey: String, CaseIterable, Sendable {",
    ]
    for case, key, _, _ in KEYS:
        lines.append(f"    case {case} = \"{key}\"")
    lines.append("}")
    return "\n".join(lines) + "\n"


def strings_source(values):
    lines = ["/* Generated by tools/companion_l10n.py — do not edit by hand. */", ""]
    for _, key, _, _ in KEYS:
        lines.append(f"\"{key}\" = \"{escape(values[key])}\";")
    return "\n".join(lines) + "\n"


def load_sources(problems):
    tables = {}
    for lang in OTHER:
        path = os.path.join(SOURCES, f"{lang}.json")
        table = {}
        if os.path.exists(path):
            with open(path, encoding="utf-8") as fh:
                table = json.load(fh)
        tables[lang] = table
    return tables


def values_for(lang, tables):
    if lang == "tr":
        return {key: tr for _, key, tr, _ in KEYS}
    if lang == "en":
        return {key: en for _, key, _, en in KEYS}
    table = tables.get(lang, {})
    return {key: table.get(key, en) for _, key, _, en in KEYS}


def validate(tables, problems, check_sources):
    keys = [key for _, key, _, _ in KEYS]
    if len(set(keys)) != len(keys):
        problems.append("duplicate keys in KEYS")
    cases = [case for case, _, _, _ in KEYS]
    if len(set(cases)) != len(cases):
        problems.append("duplicate swift cases in KEYS")
    for _, key, tr, en in KEYS:
        if not tr.strip() or not en.strip():
            problems.append(f"empty tr/en value {key}")
        if specifiers(tr) != specifiers(en):
            problems.append(f"tr: format specifiers differ {key}")
    for lang in OTHER:
        table = tables.get(lang, {})
        if check_sources:
            for key in keys:
                if key not in table:
                    problems.append(f"{lang}.json: missing key {key}")
        for key in sorted(set(table) - set(keys)):
            problems.append(f"{lang}.json: extra key {key}")
        for _, key, _, en in KEYS:
            value = table.get(key)
            if value is None:
                continue
            if not isinstance(value, str) or not value.strip():
                problems.append(f"{lang}.json: empty value {key}")
            elif specifiers(value) != specifiers(en):
                problems.append(f"{lang}.json: format specifiers differ {key}")


def outputs(tables):
    files = {SWIFT_OUT: swift_source()}
    for lang in LANGUAGES:
        files[os.path.join(RESOURCES, f"{lang}.lproj", "Localizable.strings")] = strings_source(values_for(lang, tables))
    return files


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--check", action="store_true", help="verify sources and outputs, write nothing")
    args = parser.parse_args()

    problems = []
    tables = load_sources(problems)
    validate(tables, problems, check_sources=args.check)
    if problems and not args.check:
        print("\n".join(problems))
        sys.exit(1)

    if args.check:
        for path, content in outputs(tables).items():
            relative = os.path.relpath(path, ROOT)
            if not os.path.exists(path):
                problems.append(f"missing output {relative}")
                continue
            with open(path, encoding="utf-8") as fh:
                if fh.read() != content:
                    problems.append(f"stale output {relative} (run tools/companion_l10n.py)")
        if problems:
            print("\n".join(problems))
            print(f"FAILED: {len(problems)} problem(s)")
            sys.exit(1)
        print(f"OK ({len(KEYS)} keys x {len(LANGUAGES)} languages)")
        return

    os.makedirs(SOURCES, exist_ok=True)
    for lang in OTHER:
        table = tables[lang]
        for _, key, _, en in KEYS:
            table.setdefault(key, en)
        ordered = {key: table[key] for _, key, _, _ in KEYS}
        with open(os.path.join(SOURCES, f"{lang}.json"), "w", encoding="utf-8") as fh:
            json.dump(ordered, fh, ensure_ascii=False, indent=2)
            fh.write("\n")
    for path, content in outputs(load_sources([])).items():
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, "w", encoding="utf-8") as fh:
            fh.write(content)
    print(f"generated {len(KEYS)} keys x {len(LANGUAGES)} languages")


if __name__ == "__main__":
    main()
