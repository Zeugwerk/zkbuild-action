#!/usr/bin/env python3
"""Shows the findings of SARIF files as annotations of the GitHub run, at their line in the source.

usage: sarif.py <file>...

GitHub shows at most 10 errors and 10 warnings per step, so errors come first and the rest is plain text in the log.
"""
import json
import sys
from urllib.parse import unquote

LIMIT = 10
COMMANDS = {"error": "error", "note": "notice"}


def data(text):
    return text.replace("%", "%25").replace("\r", "%0D").replace("\n", "%0A")


def prop(text):
    return data(text).replace(":", "%3A").replace(",", "%2C")


def findings(path):
    with open(path, encoding="utf-8-sig") as file:
        sarif = json.load(file)
    for run in sarif.get("runs", []):
        tool = run["tool"]["driver"]["name"]
        for result in run.get("results") or []:
            if result.get("suppressions"):
                continue
            place = result["locations"][0]["physicalLocation"]
            yield {
                "command": COMMANDS.get(result.get("level", "warning"), "warning"),
                "title": "{} {}".format(tool, result.get("ruleId", "")).strip(),
                "file": unquote(place["artifactLocation"]["uri"]),
                "line": place.get("region", {}).get("startLine", 1),
                "text": result["message"]["text"],
            }


def main(paths):
    found = []
    for path in paths:
        try:
            # TwinCAT can report one mistake for the property and for its getter, with the same line and text.
            found.extend(x for x in findings(path) if x not in found)
        except (OSError, ValueError, KeyError, IndexError, TypeError) as error:
            print("WARNING: could not read {}: {!r}".format(path, error))

    shown = {}
    for finding in sorted(found, key=lambda x: ["error", "warning", "notice"].index(x["command"])):
        command = finding["command"]
        shown[command] = shown.get(command, 0) + 1
        if shown[command] <= LIMIT:
            print("::{} file={},line={},title={}::{}".format(
                command, prop(finding["file"]), finding["line"], prop(finding["title"]), data(finding["text"])))
        else:
            print("{file}({line}): {command}: {title}: {text}".format(**finding))


if __name__ == "__main__":
    sys.stdout.reconfigure(encoding="utf-8")
    main(sys.argv[1:])
