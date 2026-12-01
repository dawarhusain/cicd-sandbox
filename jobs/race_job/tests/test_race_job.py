import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

import race_main


def test_parse_args():
    assert race_main.parse_args(["x", "--a", "1", "--b", "2"]) == {"a": "1", "b": "2"}
