import json
import os

from dt_common import banner


def handler(event, context):
    name = (event or {}).get("name", "world")
    greeting = os.environ.get("GREETING", "hello")
    return {
        "statusCode": 200,
        "body": json.dumps({"message": f"{greeting} {name}!", "lib": banner("lambda")}),
    }
