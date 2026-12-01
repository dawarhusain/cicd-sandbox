import json
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

import lambda_function


def test_handler_default():
    out = lambda_function.handler({}, None)
    assert out["statusCode"] == 200
    assert json.loads(out["body"])["message"] == "hello world!"


def test_handler_name():
    out = lambda_function.handler({"name": "dawar"}, None)
    assert json.loads(out["body"])["message"] == "hello dawar!"
