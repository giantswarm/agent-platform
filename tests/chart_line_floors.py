"""A copy of the meta chart whose agent chart line floors admit an older
agent-manager.

The chart renders the agent chart 4.x line only from
agent-platform.agentManager.agentChartV4Floor and, with muster on,
agent-platform.agentManager.agentChartV3Floor: an agent-manager below them
cannot render on this line. A check of an agent-manager feature floor below
them runs on line_floor_copy, where both floors sit at LINE_FLOOR, so the
feature floor itself is what the render reads.
"""
from __future__ import annotations

import atexit
import os
import re
import shutil
import tempfile

LINE_FLOOR = "2.0.0"
FLOORS = ("agentManager.agentChartV3Floor", "agentManager.agentChartV4Floor")


def line_floor_copy(meta_dir: str, floor: str = LINE_FLOOR) -> str:
    """The path of a copy of meta_dir with the line floors at floor, removed
    when the process exits. The charts beside meta_dir are linked beside the
    copy, so a path relative to it reaches them as from meta_dir."""
    tmp = tempfile.mkdtemp(prefix="chart-line-floors-")
    atexit.register(shutil.rmtree, tmp, True)
    source = os.path.abspath(meta_dir)
    parent, name = os.path.split(source)
    chart = os.path.join(tmp, name)
    shutil.copytree(source, chart)
    for sibling in os.listdir(parent):
        if sibling != name:
            os.symlink(os.path.join(parent, sibling), os.path.join(tmp, sibling))
    path = os.path.join(chart, "templates", "_helpers.tpl")
    with open(path, encoding="utf-8") as f:
        text = f.read()
    for name in FLOORS:
        text, n = re.subn(r'(\{\{- define "agent-platform\.' + re.escape(name) + r'" -\}\})[^{]*(\{\{- end -\}\})',
                          r"\g<1>" + floor + r"\g<2>", text)
        if n != 1:
            raise SystemExit(f"agent-platform.{name}: no one-line define in {path}")
    with open(path, "w", encoding="utf-8") as f:
        f.write(text)
    return chart
