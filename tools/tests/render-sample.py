import json, sqlite3, re, sys
from pathlib import Path

if sys.stdout.isatty():
    sys.exit("Use run-renderer-bench.sh to keep local replies off the terminal")

db = sqlite3.connect(Path(sys.argv[1]).resolve().as_uri() + "?mode=ro", uri=True)
db.execute("pragma query_only=on")
sessions = []
for (data,) in db.execute(
    "SELECT ZTRANSCRIPT FROM ZHISTORYENTRY WHERE ZTRANSCRIPT IS NOT NULL ORDER BY Z_PK DESC"
):
    t = []
    for row in json.loads(data):
        s = row.get("answer", "")
        if not s:
            continue
        s = re.sub(r"(?is)<svg\b.*?</svg>", "[vector]", s)
        s = re.sub(r"!\[.*?\]\([^\n]*?\)|(?:https?|file|data):[^\s]+", "[link]", s)
        s = re.sub(r"(?i)<(?:img|iframe|video|audio|source)\b[^>]*>", "[media]", s)
        if s.strip() and len(s) < 16000:
            t.append(s)
    if t:
        sessions.append(t)
db.close()
rows = list(dict.fromkeys(s for t in sessions for s in t))
tables = [s for s in rows if "|--" in s or "| --" in s]
codes = [s for s in rows if "```" in s]
math = [s for s in rows if "\\[" in s or "$$" in s or "\\(" in s]
if not sessions:
    sys.exit("No eligible history")
longest = max(sessions, key=len)
sample = list(
    dict.fromkeys(
        longest
        + sorted(tables, key=len, reverse=True)[:3]
        + sorted(codes, key=len, reverse=True)[:3]
        + math[:2]
        + sorted(rows, key=len, reverse=True)[:3]
        + rows[:8]
    )
)
print(json.dumps(sample))
