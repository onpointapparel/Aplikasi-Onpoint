from html.parser import HTMLParser
from pathlib import Path
import subprocess, tempfile, sys

class Scripts(HTMLParser):
    def __init__(self):
        super().__init__()
        self.in_script = False
        self.current = []
        self.items = []
    def handle_starttag(self, tag, attrs):
        if tag.lower() == "script":
            self.in_script = True
            self.current = []
    def handle_data(self, data):
        if self.in_script:
            self.current.append(data)
    def handle_endtag(self, tag):
        if tag.lower() == "script" and self.in_script:
            code = "".join(self.current)
            if code.strip():
                self.items.append(code)
            self.in_script = False
            self.current = []

html = Path("index.html")
if not html.exists():
    sys.exit("index.html not found")
parser = Scripts()
parser.feed(html.read_text(encoding="utf-8"))
if not parser.items:
    sys.exit("No inline JavaScript blocks found")
with tempfile.TemporaryDirectory() as tmp:
    for i, code in enumerate(parser.items, 1):
        path = Path(tmp) / f"inline-{i}.js"
        path.write_text(code, encoding="utf-8")
        result = subprocess.run(["node", "--check", str(path)], text=True, capture_output=True)
        if result.returncode:
            print(f"Inline script #{i} failed syntax check:")
            print(result.stderr)
            sys.exit(result.returncode)
print(f"PASS: {len(parser.items)} inline JavaScript blocks parsed by Node.js")
