import json
import sys
import time

SCRIPT_VERSION = "script v2"


def parse_args(argv):
    out = {}
    for i, a in enumerate(argv):
        if a.startswith("--") and i + 1 < len(argv):
            out[a[2:]] = argv[i + 1]
    return out


def read_s3_json(path):
    import boto3

    bucket, key = path[len("s3://"):].split("/", 1)
    return json.loads(boto3.client("s3").get_object(Bucket=bucket, Key=key)["Body"].read())


def main(argv):
    from importlib.metadata import version

    from dt_common import banner

    args = parse_args(argv)
    print("RACE", SCRIPT_VERSION)
    print("RACE lib", version("dt_common"), banner("race"))
    print("RACE config_path", args.get("config_path"))
    print("RACE config", read_s3_json(args["config_path"]))
    print("RACE argv", argv)
    time.sleep(int(args.get("SLEEP_SECONDS", "240")))
    raise RuntimeError("deliberate failure so Glue retries; check what the retry got")


if __name__ == "__main__":
    main(sys.argv)
