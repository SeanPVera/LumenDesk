"""Flag known spelling regressions in app copy, including accessibility text.

Scan ordinary Swift string text, skipping comments, interpolated identifiers,
and source outside quotes. This is a targeted guard, not a language detector.
"""
from pathlib import Path
import re
import sys

ROOT = Path(__file__).resolve().parents[1] / "LumenDesk"
US = {
    "colour": "color", "grey": "gray", "centre": "center",
    "cancelled": "canceled", "cancelling": "canceling",
    "recognise": "recognize", "neighbour": "neighbor", "metre": "meter",
    "favourite": "favorite", "labelled": "labeled", "behaviour": "behavior",
    "quantise": "quantize", "customise": "customize", "optimise": "optimize",
    "organise": "organize", "analyse": "analyze", "catalogue": "catalog",
    "recognising": "recognizing", "customising": "customizing", "organising": "organizing",
    "labelling": "labeling", "centring": "centering", "customisable": "customizable",
}
SPELLING = re.compile(
    r"\b(?:un|re|dis|mis|multi)?(" + "|".join(US) + r")(?:s|ing|ed|d|ful|less|able|hood|hoods)?\b",
    re.IGNORECASE,
)
# Match strings before comment markers inside them, e.g. URLs. Ignore
# expression identifiers such as snapshot.metre and \(colour).
TOKEN = re.compile(r'//[^\n]*|/\*.*?\*/|"""(.*?)"""|"((?:\\.|[^"\\\n])*)"', re.DOTALL)
EXPRESSION = re.compile(r"\\\((?:[^()]|\([^()]*\))*\)")


def issues(source):
    for token in TOKEN.finditer(source):
        value = token[1] or token[2]
        if not value:
            continue
        text = EXPRESSION.sub(" ", value)
        for match in SPELLING.finditer(text):
            line = 1 + source.count("\n", 0, token.start()) + text.count("\n", 0, match.start())
            word = match[0]
            replacement = word.lower().replace(match[1].lower(), US[match[1].lower()])
            yield line, word, replacement.capitalize() if word[0].isupper() else replacement


def main():
    files = sorted(ROOT.rglob("*.swift"))
    if not files:
        sys.exit("No application sources found.")
    failed = False
    for path in files:
        for line, word, replacement in issues(path.read_text(encoding="utf-8")):
            print(f"{path.relative_to(ROOT.parent)}:{line}: use {replacement!r} for {word!r}")
            failed = True
    for name in ("README.md", "THEME_CATALOG.md"):
        for line, value in enumerate((ROOT.parent / name).read_text(encoding="utf-8").splitlines(), 1):
            for match in SPELLING.finditer(value):
                print(f"{name}:{line}: check US spelling of {match[0]!r}")
                failed = True
    if failed:
        sys.exit(1)
    print(f"US spelling check passed for {len(files)} app source files, the README, and the theme catalog.")


if __name__ == "__main__":
    main()
