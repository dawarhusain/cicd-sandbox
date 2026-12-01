import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

import spark_main as main


def test_row_count_label():
    assert main.row_count_label(3) == "rows=3"
