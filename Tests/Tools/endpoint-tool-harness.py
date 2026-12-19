#!/usr/bin/python3
"""Runs one of the endpoint's root tools (scripts/endpoint/: the trust helper, the guard, the updater) on a test's
seams. A tool's input in production is its arguments alone: its paths, programs and deadlines are the constants in its
own CONFIG table. A test runs the same bytes through this harness, which loads the tool without running it, lays the
test's values over CONFIG (a JSON object: scratch folders, fixture programs, the test's own uid as the owner every
root check expects, short deadlines) and calls its main with the arguments after the two paths.

    python3 -I -S Tests/Tools/endpoint-tool-harness.py TOOL CONFIG.json [ARGUMENT...]
"""
import json
import sys

tool, config = sys.argv[1], sys.argv[2]
with open(tool, "rb") as handle:
    source = handle.read()
space = {"__name__": "vibeswitcher_tool", "__file__": tool}
exec(compile(source, tool, "exec"), space)
with open(config, "rb") as handle:
    space["CONFIG"].update(json.loads(handle.read().decode("utf-8")))
sys.exit(space["main"](sys.argv[3:]))
