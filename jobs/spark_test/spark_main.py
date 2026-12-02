"""Spark test job (glueetl, Glue 5.0).

Prints the script, config and lib it got. If READ_INPUT is true, reads the JSON files under the
config's input path with a job bookmark and prints which files it processed. If SLEEP_SECONDS > 0,
sleeps and then fails on purpose so Glue retries once (race test). Otherwise commits the bookmark.
"""
import json
import sys
import time

SCRIPT_VERSION = "spark script v1"


def read_s3_json(path):
    import boto3

    bucket, key = path[len("s3://"):].split("/", 1)
    return json.loads(boto3.client("s3").get_object(Bucket=bucket, Key=key)["Body"].read())


def main():
    from awsglue.context import GlueContext
    from awsglue.job import Job
    from awsglue.utils import getResolvedOptions
    from pyspark.context import SparkContext

    args = getResolvedOptions(sys.argv, ["JOB_NAME", "config_path", "SLEEP_SECONDS", "READ_INPUT"])
    glue = GlueContext(SparkContext.getOrCreate())
    job = Job(glue)
    job.init(args["JOB_NAME"], args)

    cfg = read_s3_json(args["config_path"])
    print("SPARK", SCRIPT_VERSION)
    print("SPARK config_path", args["config_path"])
    print("SPARK config", cfg)
    import dt_common
    from dt_common import banner

    print("SPARK lib", banner("spark"), dt_common.__file__)
    print("SPARK argv", sys.argv)

    if args["READ_INPUT"] == "true":
        dyf = glue.create_dynamic_frame.from_options(
            connection_type="s3",
            connection_options={"paths": [cfg["input"]]},
            format="json",
            transformation_ctx="input",
        )
        files = sorted({r["file"] for r in dyf.toDF().collect()}) if dyf.count() else []
        print("SPARK processed files", files)

    sleep = int(args["SLEEP_SECONDS"])
    if sleep > 0:
        time.sleep(sleep)
        raise RuntimeError("deliberate failure so Glue retries; check what the retry got")
    job.commit()


if __name__ == "__main__":
    main()
