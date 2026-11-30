#!/usr/bin/env bash
# Measures synthetic exports for every source, in full and simple mode, and checks the output and dream mode.
set -euo pipefail
PY="${PY:-python3}"
HERE="$(cd "$(dirname "$0")/.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
FX="$WORK/fixtures"
"$PY" "$HERE/tests/make_fixtures.py" "$FX"
M="$HERE/scripts/measure_data.py"
for MODE in full simple; do
  OUT="$WORK/$MODE"
  "$PY" "$M" slack    "$FX/slack.zip"    --out "$OUT" --mode $MODE
  "$PY" "$M" discord  "$FX/discord"      --out "$OUT" --mode $MODE
  "$PY" "$M" notion   "$FX/notion"       --out "$OUT" --mode $MODE
  "$PY" "$M" jira     "$FX/jira.csv"     --out "$OUT" --mode $MODE
  "$PY" "$M" clickup  "$FX/clickup.json" --out "$OUT" --mode $MODE
  "$PY" "$M" mbox     "$FX/mail"         --out "$OUT" --mode $MODE
  "$PY" "$M" sql      "$FX/shop.sql.gz"  --out "$OUT" --mode $MODE --label shop
  "$PY" "$M" sql      "$FX/pg.sql"       --out "$OUT" --mode $MODE --label pg
  "$PY" "$M" bigquery "$FX/bq.json"      --out "$OUT" --mode $MODE
  "$PY" "$M" files    "$FX/drive"        --out "$OUT" --mode $MODE
  "$PY" "$M" report --out "$OUT"
done
"$PY" "$M" slack "$FX/slack.zip" --out "$WORK/full"   # resume: reuses the checkpoint
# Simple mode on a bigger synthetic Slack export, so sampling and scaling actually kick in.
"$PY" - "$FX/big_slack" <<'EOF'
import json, sys, pathlib
root = pathlib.Path(sys.argv[1]); root.mkdir()
(root / "users.json").write_text(json.dumps([{"id": f"U{i}"} for i in range(5)]))
(root / "channels.json").write_text(json.dumps([{"id": "C1", "name": "c1"}]))
(root / "c1").mkdir()
for d in range(300):
    msgs = [{"ts": f"{1600000000 + d * 86400 + i}.000100", "user": f"U{i % 5}", "text": "message text"} for i in range(10)]
    (root / "c1" / f"2019-{1 + (d // 28) % 12:02d}-{1 + d % 28:02d}.json").write_text(json.dumps(msgs))
EOF
"$PY" "$M" slack "$FX/big_slack" --out "$WORK/bigsimple" --mode simple --sample-files 50
"$PY" - "$WORK" <<'EOF'
import json, sys, pathlib
w = pathlib.Path(sys.argv[1])
s = {p.stem: json.loads(p.read_text()) for p in (w / "full" / "sources").glob("*.json")}
sl = s["slack--slack"]
assert sl["primary_count"] == 4 and sl["human_count"] == 3, (sl["primary_count"], sl["human_count"])
assert sl["people"]["distinct"] == 2 and sl["people"]["bots"] == 1 and sl["people"]["peak_active_in_a_month"] == 2
assert sl["counts"]["items_with_email_pattern"] == 1 and sl["span"]["last_human"] == "2025-02-01"
assert s["discord--discord"]["primary_count"] == 2 and s["discord--discord"]["counts"]["servers"] == 1
assert s["notion--notion"]["counts"]["pages_and_rows"] == 3
j = s["jira--jira"]
assert j["primary_count"] == 2 and j["counts"]["type_bug"] == 1 and j["description_or_comment_share"] == 0.5, j
assert j["text"]["characters"] > 0
assert s["clickup--clickup"]["counts"]["subtasks"] == 1
mb = s["mbox--mbox"]
assert mb["primary_count"] == 2 and mb["counts"]["unique_messages"] == 2 and mb["counts"]["raw_messages"] == 3, mb["counts"]
assert mb["counts"].get("attachments", 0) + mb["counts"].get("attachments_in_duplicates", 0) == 1, mb["counts"]
assert s["sql--shop"]["counts"]["rows"] == 2
assert s["sql--pg"]["counts"]["rows"] == 2 and s["sql--pg"]["pre_cutoff"] == 2
assert s["bigquery--bigquery"]["sharded_tables"][0]["daily_shards"] == 10 and s["bigquery--bigquery"]["counts"]["projects"] == 0
fl = s["files--files"]
assert fl["counts"]["duplicate_files"] == 1 and fl["working_documents"]["files"] == 3, fl["working_documents"]
assert all(d["mode"] == "full" for d in s.values())
simple = {p.stem: json.loads(p.read_text()) for p in (w / "simple" / "sources").glob("*.json")}
assert all(d["mode"] == "simple" and d["recommendation"]["full_run"] in ("recommended", "optional", "not worth it") for d in simple.values())
assert simple["files--files"]["counts"].get("duplicate_files") is None
big = json.loads((w / "bigsimple" / "sources" / "slack--slack.json").read_text())
assert big["estimate"] and 2400 <= big["primary_count"] <= 3600, big["primary_count"]   # true count 3,000
assert big["counts"]["conversations"] == 1
text = "".join((w / m / f).read_text() for m in ("full", "simple") for f in ("measure.json", "report.md"))
for leak in ("example.com", "example.org", "general", "Workspace Home", "budget", "zq_", "analytics_1", "hello team", "crashes"):
    assert leak not in text, leak
print("selftest: counts OK")
EOF
# Dream mode: validate and insert "Why this is special", keep it on re-runs, refuse bad drafts, honour --no-dream.
D="$HERE/scripts/add_dream.py"
cat > "$WORK/dream.txt" <<'EOF'
This small export already covers the whole studio: chat, tickets, a wiki, mail, databases and shared files.
Slack alone holds 4 messages from a real team, with the bot noise counted apart.
The tickets carry real descriptions, and the mail comes with its attachments.
It is a compact but complete picture of how the team worked, counted without reading a word of it into the report.
EOF
"$PY" "$D" "$WORK/dream.txt" --out "$WORK/full" --check 2>/dev/null
"$PY" "$D" "$WORK/dream.txt" --out "$WORK/full" --deny "Zq Founder" >/dev/null 2>&1
"$PY" "$M" report --out "$WORK/full" 2>/dev/null   # a re-run of the report keeps it
refuse() {
  printf '%s\n' "$2" > "$WORK/bad.txt"
  if "$PY" "$D" "$WORK/bad.txt" --out "$WORK/full" --deny "Zq Founder" --check 2>/dev/null; then echo "dream accepted: $1"; exit 1; fi
}
refuse empty ""
refuse too-short "Lots of data. Real team."
refuse email "Slack holds 4 messages. Mail goes to founder@example.com mostly. It is complete. It is real."
refuse name "Slack holds 4 messages. Zq Founder wrote most of them. It is complete. It is real."
refuse path "Slack holds 4 messages. The export sits in /home/someone/exports today. It is complete. It is real."
refuse file-name "Slack holds 4 messages. The shop lives in shop.sql.gz now. It is complete. It is real."
refuse invented-number "Slack holds 4 messages. The game had 3,000,000 daily players. It is complete. It is real."
refuse spelled-email "Slack holds 4 messages. Write to jane at studio dot com for more. It is complete. It is real."
refuse initial-name "Slack holds 4 messages. J. Roe wrote most of them. It is complete. It is real."
refuse role-name "Slack holds 4 messages. The lead artist Jane Roe drew every screen. It is complete. It is real."
"$PY" "$M" report --out "$WORK/simple" --no-dream 2>/dev/null
cp -R "$WORK/full" "$WORK/declined" && "$PY" "$D" --no-dream --out "$WORK/declined" >/dev/null 2>&1
"$PY" "$D" "$HERE/examples/dream.txt" --out "$HERE/examples" --check 2>/dev/null
"$PY" - "$WORK" <<'EOF'
import json, sys, pathlib
w = pathlib.Path(sys.argv[1])
d = json.loads((w / "full/measure.json").read_text()); rep = (w / "full/report.md").read_text()
dr = d["dream"]
assert dr["status"] == "written" and dr["title"] == "Why this is special" and dr["sentences"] == 4, dr
assert rep.rstrip().endswith("into the report.") and rep.index("## Why this is special") > rep.index("## Caveats"), rep[-400:]
assert "not a measurement" in rep.split("## Why this is special")[1]
s = json.loads((w / "simple/measure.json").read_text())
assert s["dream"]["status"] == "skipped" and "Why this is special" not in (w / "simple/report.md").read_text()
dc = json.loads((w / "declined/measure.json").read_text())
assert dc["dream"]["status"] == "skipped" and "Why this is special" not in (w / "declined/report.md").read_text()
assert json.loads((w / "bigsimple/sources/slack--slack.json").read_text()).get("dream") is None, "the pitch belongs to the report, not a source"
print("selftest: dream mode OK")
EOF
# Studio assessment: labels, both cutoffs, restriction flags, category status, connectors, traceable work,
# version history and the studio file detectors.
SA="$WORK/studio"
"$PY" "$M" files    "$FX/studio" --out "$SA" --label studio-nas --version-history retained_not_exported 2>/dev/null
"$PY" "$M" jira     "$FX/jira.csv" --out "$SA" --flag staff_personal_data 2>/dev/null
"$PY" "$M" clickup  "$FX/cu.csv"   --out "$SA" --tag connector:PlayFab --ownership client_owned 2>/dev/null
"$PY" "$M" tickets  "$FX/gh.csv"   --out "$SA" --label gh-issues 2>/dev/null
"$PY" "$M" sql      "$FX/shop.sql.gz" --out "$SA" --label shop 2>/dev/null
"$PY" "$M" notion   "$FX/notion" --out "$SA" 2>/dev/null
"$PY" "$M" clickup  "$FX/cu.csv"   --out "$WORK/cusimple" --mode simple 2>/dev/null
"$PY" "$M" jira     "$FX/jira.csv" --out "$WORK/salted" --link-salt zqsalt 2>/dev/null
"$PY" "$M" status --out "$SA" --category audio=confirmed_not_used --category telemetry=self_reported \
  --category work_tracking=unknown --connector "Mixpanel=self_reported" --connector "steam (steamworks)=confirmed_not_used" 2>/dev/null
if "$PY" "$M" status --out "$SA" --category made_up=inspected 2>/dev/null; then echo "bad category accepted"; exit 1; fi
if "$PY" "$M" status --out "$SA" --connector "NotATool=inspected" 2>/dev/null; then echo "bad connector accepted"; exit 1; fi
if "$PY" "$M" jira "$FX/jira.csv" --out "$WORK/badflag" --flag nonsense 2>/dev/null; then echo "bad flag accepted"; exit 1; fi
"$PY" "$M" report --out "$SA" --no-dream 2>/dev/null
# An older source file (no labels, cutoffs or restrictions) still loads; the blocks are added, numbers unchanged.
mkdir -p "$WORK/old/sources" && cp "$HERE/examples/sources/jira--starfall-jira.json" "$WORK/old/sources/"
"$PY" - "$WORK/old/sources/jira--starfall-jira.json" <<'PYOLD'
import json, sys
d = json.load(open(sys.argv[1]))
for k in ("labels", "cutoffs", "restrictions", "version_history", "cutoff_early", "pre_chatgpt", "pre_chatgpt_share", "traceable"):
    d.pop(k, None)
json.dump(d, open(sys.argv[1], "w"))
PYOLD
"$PY" "$M" report --out "$WORK/old" --no-dream 2>/dev/null
"$PY" - "$WORK" "$HERE" <<'PYCHK'
import hashlib, json, sys, pathlib, importlib.util
w, here = pathlib.Path(sys.argv[1]), pathlib.Path(sys.argv[2])
spec = importlib.util.spec_from_file_location("measure_data", here / "scripts" / "measure_data.py")
m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
b = json.loads((w / "studio/measure.json").read_text()); rep = (w / "studio/report.md").read_text()
S = {d["label"]: d for d in b["sources"]}
assert b["cutoff_early"] == "2022-11-30" and b["cutoff"] == "2025-01-01"
# category status: all 18 keys in order, never dropped; precedence keeps inspected over a weaker answer
assert list(b["category_status"]) == list(m.CATEGORY_KEYS) and len(m.CATEGORY_KEYS) == 18
cs = {k: v["status"] for k, v in b["category_status"].items()}
assert cs["work_tracking"] == "inspected" and cs["design_knowledge"] == "inspected" and cs["liveops_backend"] == "inspected", cs
assert cs["servers_storage"] == "inspected" and cs["builds_ci"] == "inspected" and cs["crash_reports"] == "inspected", cs
assert cs["profiling"] == cs["qa_playtest"] == cs["narrative_localisation"] == cs["engine_content"] == "inspected", cs
assert cs["source_control"] == "inspected" and cs["audio"] == "inspected", ("files found beat the owner's 'not used'", cs)
assert cs["telemetry"] == "self_reported" and cs["communication"] == "unknown" and cs["business_systems"] == "unknown", cs
assert all(v["label"] in m.LABELS for v in b["category_status"].values())
# connectors: every prompt has a status; tags and owner answers land
cn = b["connectors"]
tools = json.loads((here / "docs/tools.json").read_text())
assert set(cn) == {n for g in tools["connector_prompts"].values() for n in g}
assert cn["PlayFab"]["status"] == "inspected" and cn["PlayFab"]["group"] == "backends"
assert cn["Mixpanel"]["status"] == "self_reported" and cn["Steam (Steamworks)"]["status"] == "confirmed_not_used"
assert cn["Supabase"]["status"] == "unknown" and cn["Supabase"]["label"] == "unknown"
# traceable work: ticket types, resolved counts and hashed keys that measure-code can match
tr = S["jira"]["traceable"]
assert tr["by_type"]["bug"] == {"total": 1, "resolved": 1} and tr["by_type"]["story"] == {"total": 1, "resolved": 0}, tr
lh = lambda k, salt="": hashlib.sha256(f"{salt}|ticket|{k}".encode()).hexdigest()[:16]
# without --link-salt the keys use a random salt kept in the output folder: not guessable from a word list
run_salt = (w / "studio/.state/run-local-link-salt").read_text().strip()
assert tr["resolved_key_hashes"]["bug"] == [lh("AB-1", run_salt)] != [lh("AB-1")] and m.link_hash("ticket", "AB-1") == lh("AB-1")
assert tr["key_salt_used"] is False and tr["key_salt"] == "none_run_local" and S["jira"]["link_salt"] == "none_run_local"
sl = json.loads((w / "salted/sources/jira--jira.json").read_text())["traceable"]
assert sl["key_salt_used"] is True and sl["resolved_key_hashes"]["bug"] == [lh("AB-1", "zqsalt")]
cu = S["clickup"]["traceable"]
assert cu["by_type"]["bug"] == {"total": 2, "resolved": 2} and cu["by_type"]["story"]["resolved"] == 0, cu
assert sorted(cu["resolved_key_hashes"]["bug"]) == sorted([lh("CU-ABC1", run_salt), lh("CU-ABC3", run_salt)]), cu
gh = S["gh-issues"]["traceable"]
assert gh["resolved_key_hashes"]["bug"] == [lh("#17", run_salt)] and gh["by_type"]["other"]["total"] == 1, gh
assert json.loads((w / "cusimple/sources/clickup--clickup.json").read_text())["traceable"]["label"] == "estimated"
assert "traceable" not in S["shop"]
# labels and both cutoffs
j = S["jira"]
assert j["cutoffs"]["pre_2025"] == {"date": "2025-01-01", "count": 1, "share": 0.5, "label": "verified"}, j["cutoffs"]
assert j["cutoffs"]["pre_chatgpt"] == {"date": "2022-11-30", "count": 1, "share": 0.5, "label": "verified"}, j["cutoffs"]
assert j["labels"]["primary_count"]["label"] == "verified" and j["labels"]["text.token_estimate"]["method"]
assert S["shop"]["labels"]["pre_chatgpt"]["label"] == "estimated" and S["shop"]["cutoffs"]["pre_chatgpt"]["count"] == 1
assert S["studio-nas"]["labels"]["span"]["label"] == "estimated"
for d in b["sources"]:
    for k, v in d["labels"].items():
        assert v["label"] in m.LABELS and (v["label"] != "estimated" or v.get("method")), (d["label"], k, v)
# restrictions: recorded, not ruled on; default ownership own; flags measured or self-reported
r = S["jira"]["restrictions"]
assert r["ownership"] == "own" and r["flags"]["staff_personal_data"] == {"value": True, "label": "self_reported"}
assert r["flags"]["client_owned"] == {"value": None, "label": "unknown"} and set(r["flags"]) == set(m.FLAG_KEYS)
assert S["clickup"]["restrictions"]["ownership"] == "client_owned" and S["clickup"]["restrictions"]["flags"]["client_owned"]["value"] is True
sf = S["studio-nas"]["restrictions"]["flags"]
assert sf["secrets"]["value"] is True and sf["secrets"]["count"] == 1 and sf["secrets"]["label"] == "estimated", sf
assert sf["platform_nda"]["value"] is True and sf["third_party_middleware"]["count"] == 3, sf
assert S["shop"]["restrictions"]["flags"]["player_personal_data"]["value"] is True
# version history
assert S["studio-nas"]["version_history"] == {"status": "retained_not_exported", "label": "self_reported"}
assert S["notion"]["version_history"]["status"] == "unknown" and S["jira"]["version_history"]["status"] == "not_applicable"
# studio detectors
st = S["studio-nas"]["studio_files"]
assert st["build_ci"] == {"build_logs": 2, "ci_configs": 1, "jenkins_homes": 1, "horde_ugs": 0}, st["build_ci"]
assert st["crash_dumps"] == {"dumps": 1, "crash_reports": 1, "crash_exports": 1}, st["crash_dumps"]
assert st["profiling"] == {"captures": 2, "by_format": {"renderdoc": 1, "unreal_insights": 1}}, st["profiling"]
assert st["qa_cert_docs"] == 2 and st["certification_docs"] == 1, st
assert st["audio_middleware"] == {"wwise_projects": 1, "fmod_projects": 0, "sound_banks": 1}, st["audio_middleware"]
assert st["localisation"] == {"files": 3, "by_format": {"gettext": 1, "ink": 1}, "string_tables_by_header": 1}, st["localisation"]
assert st["engine_content"][".uasset"] == 1 and st["engine_content"][".umap"] == 1 and st["vcs"]["svn_working_copies"] == 1, st
assert "## Category status" in rep and "## Connectors check" in rep and "pre-ChatGPT" in rep and "| bug | 2 | 2 | 2 |" in rep
o = json.loads((w / "old/measure.json").read_text())["sources"][0]
assert o["primary_count"] == 14820 and o["cutoffs"]["pre_chatgpt"]["label"] == "unknown" and o["cutoffs"]["pre_chatgpt"]["count"] is None
assert o["restrictions"]["ownership"] == "own" and o["labels"]["primary_count"]["label"] == "verified"
text = (w / "studio/measure.json").read_text() + rep + (w / "salted/sources/jira--jira.json").read_text()
for leak in ("zq", "Zq", "AB-1", "abc1", "CU-ABC", "Bonjour", "Test Plan", "TRC checklist", "wc.db", "ZQ_KEY"):
    assert leak not in text, leak
print("selftest: studio assessment (labels, cutoffs, restrictions, categories, connectors, traceable, studio files) OK")
PYCHK
# Buyer tool list: docs/tools.json parses, has no duplicates, and maps every tool to a real source.
"$PY" - "$HERE" <<'EOF'
import json, sys, pathlib, importlib.util
here = pathlib.Path(sys.argv[1])
spec = importlib.util.spec_from_file_location("measure_data", here / "scripts" / "measure_data.py")
m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
valid = set(m.SOURCES) | {"export then files"}
doc = json.loads((here / "docs" / "tools.json").read_text(encoding="utf-8"))
tools, cats = doc["tools"], doc["categories"]
assert len(tools) >= 200 and set(doc["sources"]) == valid, (len(tools), doc["sources"])
names = [t["tool"].strip().lower() for t in tools]
dupes = sorted({n for n in names if names.count(n) > 1})
assert not dupes, dupes
assert len(set(cats)) == len(cats)
for t in tools:
    assert t["tool"] and t["tool"] == t["tool"].strip() and not t["tool"].lower().startswith(("http://", "https://")), t
    assert t["source"] in valid, t
    assert t["category"] in t["categories"] and set(t["categories"]) <= set(cats), t
    assert t["export"].strip() and "\n" not in t["export"], t
md = (here / "docs" / "TOOLS.md").read_text(encoding="utf-8")
rows = [l for l in md.split("\n## Categories\n", 1)[1].splitlines() if l.startswith("| ") and not l.startswith("| tool |")]
assert len(rows) == len(tools), (len(rows), len(tools))
for t in tools:
    assert "| %s |" % t["tool"] in md and "`%s`" % t["source"] in md, t["tool"]
print("selftest: tool list OK (%d tools, %d categories)" % (len(tools), len(cats)))
# local_signals: every tool has the field; only known kinds; patterns are valid and never absolute paths.
import fnmatch, re
kinds = doc["local_signal_kinds"]
assert kinds == ["files", "folders", "folder_contains", "zip_contains", "csv_header", "file_head", "app_data"], kinds
def pat_ok(p, slash_ok):
    assert isinstance(p, str) and p and p.strip() == p, p
    body = p[3:] if p.startswith("re:") else p
    assert not body.startswith(("/", "~")) and not re.match(r"[A-Za-z]:", body), p
    assert p.startswith("re:") or "\\" not in p, p
    if p.startswith("re:"):
        re.compile(p[3:])
    else:
        fnmatch.translate(p)
        assert slash_ok or "/" not in p, p
with_signals = 0
for t in tools:
    sig = t["local_signals"]
    assert isinstance(sig, dict) and set(sig) <= set(kinds), t["tool"]
    with_signals += bool(sig)
    for k, v in sig.items():
        assert isinstance(v, list) and v, (t["tool"], k)
        for item in v:
            if k in ("files", "folders"):
                pat_ok(item, False)
            elif k == "app_data":
                pat_ok(item, True)
                assert not item.startswith("re:") and ".." not in item.split("/"), item
            elif k in ("folder_contains", "zip_contains", "csv_header"):
                assert isinstance(item, list) and item, (t["tool"], k)
                for p in item:
                    pat_ok(p, k in ("zip_contains", "csv_header"))
            else:
                assert set(item) == {"files", "contains"} and item["contains"].strip(), (t["tool"], item)
                pat_ok(item["files"], False)
# spot checks: a Slack export zip, an mbox and a Unity project are recognisable
by = {t["tool"]: t["local_signals"] for t in tools}
assert ["channels.json", "users.json"] in by["Slack"]["zip_contains"]
assert any(fnmatch.fnmatch("founder.mbox", p) for p in by["Email archives (generic mbox / eml)"]["files"])
assert ["Assets", "ProjectSettings"] in by["Unity"]["folder_contains"]
assert by["QuickBooks Desktop"]["files"] and by["Microsoft Teams"]["app_data"] and by["HubSpot"]["csv_header"]
assert with_signals >= 40, with_signals
assert "Local signals" in md and "`local_signals`" in md
print("selftest: local_signals OK (%d of %d tools have local signals)" % (with_signals, len(tools)))
# domains and mail_domains: bare lowercase host names, each owned by one tool only.
host_re = re.compile(r"^(?=.{4,253}$)([a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,24}$")
generic = {"google.com", "microsoft.com", "facebook.com", "amazon.com", "apple.com", "gmail.com", "outlook.com",
           "live.com", "yahoo.com", "icloud.com", "office.com", "youtube.com", "sendgrid.net", "mcsv.net",
           "amazonses.com", "mailgun.org", "mandrillapp.com"}
for key in ("domains", "mail_domains"):
    owner = {}
    for t in tools:
        v = t[key]
        assert isinstance(v, list) and len(v) == len(set(v)), (t["tool"], key)
        for h in v:
            assert host_re.match(h) and h not in generic, (t["tool"], key, h)
            assert h not in owner, (key, h, owner.get(h), t["tool"])
            owner[h] = t["tool"]
    for h in owner:   # no host may sit under another tool's host, or visits would be ambiguous
        parts = h.split(".")
        for i in range(1, len(parts) - 1):
            parent = ".".join(parts[i:])
            assert parent not in owner or owner[parent] == owner[h], (key, h, parent)
nd = sum(1 for t in tools if t["domains"]); nm = sum(1 for t in tools if t["mail_domains"])
assert by["Slack"] and {"HubSpot", "Stripe", "Mixpanel"} <= {t["tool"] for t in tools if t["domains"]}
assert "slack.com" in [t for t in tools if t["tool"] == "Slack"][0]["mail_domains"]
assert nd >= 150 and nm >= 90, (nd, nm)
assert "`domains`" in md and "`mail_domains`" in md
cp_ = doc["connector_prompts"]; scm = doc["studio_category_map"]
assert set(cp_) == {"telemetry", "backends", "stores", "ads"} and all(set(v) <= set(by) for v in cp_.values()), cp_
for need in ("Mixpanel", "Amplitude", "Google Analytics", "GameAnalytics", "Unity Analytics", "PostHog", "Supabase", "Firebase",
             "PlayFab", "Nakama", "Cloudflare R2", "Cloudflare D1", "Cloudflare Workers", "Google Play Console",
             "App Store Connect", "Steam (Steamworks)", "AdMob", "Google Ads", "Meta Ads", "AppLovin", "Unity Ads"):
    assert any(need in v for v in cp_.values()), need
assert set(scm["by_category"]) == set(cats) and set(scm["by_tool"]) <= set(by), "studio_category_map"
assert set(scm["by_category"].values()) | set(scm["by_tool"].values()) <= set(m.CATEGORY_KEYS)
print("connectors and studio category map OK")
print("selftest: domains OK (%d tools with web domains, %d with mail sender domains)" % (nd, nm))
EOF

# 0.5.0: audit fixes. SQL formats, mbox edge cases, checkpoints keyed on the input, privacy of label and tags.
X="$WORK/fix05"; mkdir -p "$X/a" "$X/b"
printf 'CREATE TABLE users (id INTEGER PRIMARY KEY, name TEXT, created TEXT);\nINSERT INTO "users" VALUES(1,'"'"'a'"'"','"'"'2021-03-04'"'"');\nINSERT INTO "users" VALUES(2,'"'"'b'"'"','"'"'2023-05-06'"'"');\nINSERT INTO "users" VALUES(3,'"'"'c (x)'"'"','"'"'2025-02-01'"'"');\n' > "$X/lite.sql"
printf 'CREATE TABLE `t` (\n  `id` int,\n  `v` text\n);\nINSERT INTO `t` VALUES\n(1,'"'"'x'"'"'),\n(2,'"'"'y'"'"'),\n(3,'"'"'z'"'"');\nINSERT INTO `t` VALUES (4,'"'"'w'"'"'),(5,'"'"'v'"'"');\n' > "$X/multi.sql"
"$PY" -c "import sys; open(sys.argv[2],'wb').write(open(sys.argv[1],'rb').read().decode().encode('utf-16'))" "$X/lite.sql" "$X/u16.sql"
printf 'this is not sql at all\n%.0s' $(seq 1 50) > "$X/junk.sql"
"$PY" "$M" sql "$X/lite.sql"  --out "$X/o" --label lite
"$PY" "$M" sql "$X/multi.sql" --out "$X/o" --label multi
"$PY" "$M" sql "$X/u16.sql"   --out "$X/o" --label u16
"$PY" "$M" sql "$X/junk.sql"  --out "$X/o" --label junk
# mbox: an 8-bit From header and the same Message-ID twice
"$PY" - "$X/a/box.mbox" <<'PYM'
import sys
m = (b"From x Mon Jan  1 00:00:00 2024\nFrom: J\xf6rg <j@example.org>\nDate: Mon, 1 Jan 2024 10:00:00 +0000\nMessage-ID: <one@x>\n\nhello\n\n"
     b"From x Mon Jan  1 00:00:00 2024\nFrom: a@example.org\nDate: Mon, 1 Jan 2024 11:00:00 +0000\nMessage-ID: <one@x>\n\nhello again\n\n"
     b"From x Mon Jan  1 00:00:00 2024\nFrom: b@example.org\nDate: Tue, 2 Jan 2024 11:00:00 +0000\nMessage-ID: <two@x>\n\nthird\n\n")
open(sys.argv[1], "wb").write(m)
PYM
"$PY" "$M" mbox "$X/a" --out "$X/o" --label mail
# the same label pointed at a different export must not reuse the first one's checkpoint
cp "$X/a/box.mbox" "$X/b/box.mbox"; cat "$X/a/box.mbox" >> "$X/b/box.mbox"
"$PY" "$M" mbox "$X/b" --out "$X/o2" --label mail
"$PY" "$M" mbox "$X/a" --out "$X/o2" --label mail
if "$PY" "$M" mbox "$X/a" --out "$X/o3" --label "j@example.org" 2>/dev/null; then echo "label with an email was accepted"; exit 1; fi
if "$PY" "$M" mbox "$X/a" --out "$X/o3" --tag 'C:\Users\someone\mail' 2>/dev/null; then echo "tag with a Windows path was accepted"; exit 1; fi
if "$PY" "$M" mbox "$X/a" --out "$X/o3" --tag "key:AKIAABCDEFGHIJKLMNOP" 2>/dev/null; then echo "tag with a key was accepted"; exit 1; fi
"$PY" - "$X" <<'PYC'
import json, sys, pathlib
x = pathlib.Path(sys.argv[1])
ld = lambda o, n: json.loads((x / o / "sources" / n).read_text())
lite, multi, u16, junk = (ld("o", f"sql--{n}.json") for n in ("lite", "multi", "u16", "junk"))
assert lite["counts"]["rows"] == 3 and lite["pre_cutoff"] == 2, ("one-line CREATE TABLE (sqlite)", lite["counts"])
assert multi["counts"]["rows"] == 5, ("one tuple per line", multi["counts"])
assert u16["counts"]["rows"] == 3, ("utf-16 dump", u16["counts"])
assert junk["primary_count"] == 0 and junk["labels"]["primary_count"]["label"] == "unknown", junk["labels"]["primary_count"]
mb = ld("o", "mbox--mail.json")
assert mb["primary_count"] == 2 and mb["counts"]["raw_messages"] == 3, ("8-bit header read, repeated id once in the headline", mb["counts"])
assert ld("o2", "mbox--mail.json")["primary_count"] == 2, "checkpoint from another export reused"
print("selftest: 0.5.0 sql, mbox, checkpoint and privacy fixes OK")
PYC
# 0.5.1: round-2 audit fixes
Y="$WORK/fix051"; mkdir -p "$Y/gz" "$Y/jira" "$Y/bq" "$Y/notion/a" "$Y/notion/b" "$Y/mail"
"$PY" - "$Y" <<'PYF'
import gzip, json, sys, pathlib
y = pathlib.Path(sys.argv[1])
import os
body = b"CREATE TABLE t (\n  id int,\n  v text\n);\n" + b"".join(b"INSERT INTO t VALUES (%d,'%s');\n" % (i, os.urandom(200).hex().encode()) for i in range(3000))
full = gzip.compress(body)
(y / "gz" / "cut.sql.gz").write_bytes(full[: len(full) // 2])          # a truncated download
(y / "jira" / "a.csv").write_text("Issue key,Issue Type,Created,Status\nAB-1,Bug,2023-01-01,Done\nAB-2,Task,2023-02-01,Open\n")
(y / "jira" / "b.csv").write_text("Issue key,Issue Type,Created,Status\nAB-2,Task,2023-02-01,Open\nAB-3,Story,2024-01-01,Open\n")
t = {"tableReference": {"projectId": "p", "datasetId": "d", "tableId": "events"}, "numRows": "100", "type": "TABLE"}
(y / "bq" / "one.json").write_text(json.dumps([t])); (y / "bq" / "two.json").write_text(json.dumps([t]))
pid = "0123456789abcdef0123456789abcdef"
for sub in ("a", "b"):
    (y / "notion" / sub / f"Roadmap {pid}.md").write_text("# Roadmap\nCreated: 2022-01-01\n")
(y / "notion" / "a" / "Other 11111111111111111111111111111111.md").write_text("# Other\n")
(y / "mail" / "one.mbox").write_bytes(b"From x Mon Jan  1 00:00:00 2024\nFrom: a@example.org\nMessage-ID: <m@x>\nDate: Mon, 1 Jan 2024 10:00:00 +0000\n\nhi\n")
(y / "mail" / "two.mbox").write_bytes((y / "mail" / "one.mbox").read_bytes())
PYF
"$PY" "$M" sql "$Y/gz/cut.sql.gz" --out "$Y/o" --label cut 2>/dev/null
"$PY" "$M" jira "$Y/jira" --out "$Y/o" 2>/dev/null
"$PY" "$M" bigquery "$Y/bq" --out "$Y/o" 2>/dev/null
"$PY" "$M" notion "$Y/notion" --out "$Y/o" 2>/dev/null
"$PY" "$M" mbox "$Y/mail" --out "$Y/o" 2>/dev/null
for bad in "src:/home/jane/dump" "https://example.com/export" "owner:Jane Roe" "led by rahul"; do
  if "$PY" "$M" mbox "$Y/mail" --out "$Y/bad" --tag "$bad" 2>/dev/null; then echo "tag accepted: $bad"; exit 1; fi
done
if "$PY" "$M" mbox "$Y/mail" --out "$Y/bad" --label "rahul-mail" 2>/dev/null; then echo "label with a name accepted"; exit 1; fi
"$PY" "$M" status --out "$Y/o" --category audio=inspected --connector "Mixpanel=inspected" 2>/dev/null
"$PY" "$M" report --out "$Y/o" --no-dream 2>/dev/null
"$PY" - "$Y" "$HERE" <<'PYC'
import json, sys, pathlib, importlib.util
y, here = pathlib.Path(sys.argv[1]), pathlib.Path(sys.argv[2])
ld = lambda n: json.loads((y / "o" / "sources" / n).read_text())
cut = ld("sql--cut.json")
assert cut["counts"]["truncated_dumps"] == 1 and cut["primary_count"] > 0 and cut["labels"]["primary_count"]["label"] == "estimated", cut["labels"]
ji = ld("jira--jira.json")
assert ji["primary_count"] == 3 and ji["dedupe"]["duplicates_skipped"] == 1, (ji["primary_count"], ji.get("dedupe"))
bq = ld("bigquery--bigquery.json")
assert bq["counts"]["tables"] == 1 and bq["primary_count"] == 100, bq["counts"]
no = ld("notion--notion.json")
assert no["counts"]["pages"] == 2 and no["dedupe"]["duplicates_skipped"] == 1, no["counts"]
mb = ld("mbox--mbox.json")
assert mb["primary_count"] == 1 and mb["counts"]["raw_messages"] == 2, mb["counts"]
b = json.loads((y / "o" / "measure.json").read_text())
assert b["category_status"]["audio"]["status"] == "inspected" and b["category_status"]["audio"]["label"] == "self_reported"
assert b["category_status"]["telemetry"]["label"] == "verified", "measured by this run"
assert b["connectors"]["Mixpanel"]["label"] == "self_reported", b["connectors"]["Mixpanel"]
assert b["category_status"]["work_tracking"]["label"] == "verified"
spec = importlib.util.spec_from_file_location("ad", here / "scripts" / "add_dream.py"); ad = importlib.util.module_from_spec(spec); spec.loader.exec_module(ad)
p = ("The team kept a long record of its work. Jane Roe ran the servers for years. rahul handled the art. "
     "You can reach them at jane dot roe at studio dot com. It all still runs today.")
errs = ad.validate(p, "")[0]
assert any("person" in e for e in errs) and any("spelled-out" in e for e in errs), errs
print("selftest: 0.5.1 truncated dumps, cross-export dedupe, labels, owner-reported status, dream names OK")
PYC

# 0.5.2: no shared salt means bug->fix links are unknown, product names in labels, Jira empty comments, Notion
# database rows counted once, UTF-16 CSV, bulk-copied file dates, empty sources, simple mode never verified.
Z="$WORK/fix052"; mkdir -p "$Z/jira" "$Z/notion/Tasks 22222222222222222222222222222222" "$Z/u16" "$Z/bulk/a" "$Z/empty/e" "$Z/o"
"$PY" - "$Z" <<'PYZ'
import pathlib, sys, json, os
z = pathlib.Path(sys.argv[1])
json.dump({"issues": [
    {"key": "QA-1", "fields": {"created": "2023-01-01", "issuetype": {"name": "Bug"}, "status": {"name": "Done"},
                               "resolutiondate": "2023-01-02", "comment": {"comments": [], "total": 0}}},
    {"key": "QA-2", "fields": {"created": "2023-02-01", "issuetype": {"name": "Task"}, "comment": {"comments": [{"id": "1"}], "total": 1}}}]},
    open(z / "jira" / "issues.json", "w"))
nd = z / "notion"
rows = "Name,Created\nOne,2023-01-01\nTwo,2023-01-02\nThree,2023-01-03\n"
(nd / "Tasks 22222222222222222222222222222222.csv").write_text(rows)
(nd / "Tasks 22222222222222222222222222222222_all.csv").write_text(rows)
for i, n in enumerate(("One", "Two", "Three")):
    (nd / "Tasks 22222222222222222222222222222222" / f"{n} 3333333333333333333333333333333{i}.md").write_text(f"# {n}\nCreated: 2023-01-0{i+1}\n")
(nd / "Plan 44444444444444444444444444444444.md").write_text("# Plan\nCreated: 2022-01-01\n")
(z / "u16" / "t.csv").write_bytes("issue key,issue type,created,comments\nU-1,Bug,2022-03-01,2\nU-2,Task,2022-04-01,0\n".encode("utf-16"))
for i in range(30):
    (z / "bulk" / "a" / f"f{i}.txt").write_text("x" * (i + 1))
    os.utime(z / "bulk" / "a" / f"f{i}.txt", (1_500_000_000, 1_500_000_000))  # all in one minute: a bulk copy
PYZ
"$PY" "$M" jira "$Z/jira" --out "$Z/o" --label j 2>/dev/null
"$PY" "$M" notion "$Z/notion" --out "$Z/o" --label n 2>/dev/null
"$PY" "$M" jira "$Z/u16" --out "$Z/o" --label u 2>/dev/null
"$PY" "$M" files "$Z/bulk" --out "$Z/o" --label b 2>/dev/null
"$PY" "$M" files "$Z/empty" --out "$Z/o" --label e 2>/dev/null
"$PY" "$M" files "$Z/bulk" --out "$Z/os" --label bs --mode simple 2>/dev/null
"$PY" "$M" jira "$Z/jira" --out "$Z/o2" --label krishna-run --tag project:arjun-warrior --tag engine:Unreal 2>/dev/null
if "$PY" "$M" jira "$Z/jira" --out "$Z/o3" --tag "owner:jane roe" 2>/dev/null; then echo "person tag accepted"; exit 1; fi
"$PY" "$M" report --out "$Z/o" --no-dream 2>/dev/null
"$PY" "$M" report --out "$Z/os" --no-dream 2>/dev/null
"$PY" - "$Z" <<'PYC2'
import json, pathlib, sys
z = pathlib.Path(sys.argv[1])
ld = lambda o, n: json.loads((z / o / "sources" / n).read_text())
j = ld("o", "jira--j.json")
assert j["counts"].get("tickets_with_comments", 0) == 1, ("an empty Jira comment block is not a comment", j["counts"])
tr = j["traceable"]
assert tr["bug_fix_links"] == "unknown (no shared link salt)" and tr["bug_fix_links_label"] == "unknown", tr
n = ld("o", "notion--n.json")
assert n["counts"]["database_rows"] == 3 and n["counts"]["pages"] == 1, ("rows once, row pages not pages", n["counts"])
assert n["dedupe"]["duplicate_database_csvs_skipped"] == 1 and n["dedupe"]["database_row_pages_not_counted_as_pages"] == 3
u = ld("o", "jira--u.json")
assert u["primary_count"] == 2 and u["counts"].get("tickets_with_comments", 0) == 1, ("UTF-16 CSV read", u["counts"])
b = ld("o", "files--b.json")
assert b["dates"]["bulk_copy_suspected"] is True and b["pre_cutoff_share"] is None and b["labels"]["pre_cutoff"]["label"] == "unknown", b["dates"]
e = ld("o", "files--e.json")
assert e["labels"]["primary_count"]["label"] == "unknown", ("an empty source is unknown, never 0 verified", e["labels"]["primary_count"])
bs = ld("os", "files--bs.json")
assert bs["labels"]["primary_count"]["label"] == "estimated", ("simple mode is never verified", bs["labels"]["primary_count"])
cs = json.loads((z / "os" / "measure.json").read_text())["category_status"]
assert all(v["label"] != "verified" for v in cs.values()), ("simple-mode sources never verify a category", cs)
assert (z / "o2" / "sources" / "jira--krishna-run.json").exists(), "product names that are also given names are fine"
print("selftest: 0.5.2 salt, labels, comments, Notion rows, UTF-16, bulk dates, empty and simple OK")
PYC2
# 0.5.3: byte-identical dumps get the same content signature (also .sql against .sql.gz); a product slug label passes;
# an ascii console never crashes a run; a cloud-only file is recognised by its Windows attributes
CS="$WORK/cs"; mkdir -p "$CS/a" "$CS/b" "$CS/c"
cp "$FX/pg.sql" "$CS/a/dump.sql"; cp "$FX/pg.sql" "$CS/b/copy.sql"; gzip -c "$FX/pg.sql" > "$CS/c/dump.sql.gz"
for x in a b c; do PYTHONIOENCODING=ascii "$PY" "$M" sql "$CS/$x" --out "$CS/o-$x" --label zara-fashion-game >/dev/null 2>&1 || { echo "FAIL - sql run $x"; exit 1; }; done
PYTHONIOENCODING=ascii "$PY" "$M" report --out "$CS/o-a" >/dev/null 2>&1 || { echo "FAIL - report on an ascii console"; exit 1; }
"$PY" - "$CS" "$M" <<'PYC3'
import json, sys, pathlib, importlib.util, types
c = pathlib.Path(sys.argv[1])
sig = lambda x: json.loads((c / f"o-{x}" / "sources" / "sql--zara-fashion-game.json").read_text(encoding="utf-8"))
def find(d):
    for s_ in d.get("sources", [d]):
        if s_.get("source") == "sql":
            return s_["fingerprints"]["content_signatures"]
a, b, g = find(sig("a")), find(sig("b")), find(sig("c"))
assert a and a == b == g, (a, b, g)
spec = importlib.util.spec_from_file_location("md", sys.argv[2]); m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
st = types.SimpleNamespace(st_file_attributes=0x00400000, st_size=10, st_blocks=8)
assert m.is_cloud_only(st)
assert not m.is_cloud_only(types.SimpleNamespace(st_file_attributes=0, st_size=10, st_blocks=8))
print("selftest: 0.5.3 dump content signatures, product slug labels, ascii console, cloud-only attributes OK")
PYC3
echo "selftest: passed"
