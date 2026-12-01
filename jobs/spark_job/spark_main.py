import sys


def row_count_label(n):
    return f"rows={n}"


def main(argv):
    from awsglue.context import GlueContext
    from pyspark.context import SparkContext
    from dt_common import banner

    glue = GlueContext(SparkContext.getOrCreate())
    df = glue.spark_session.range(10)
    print(banner("spark"), row_count_label(df.count()))


if __name__ == "__main__":
    main(sys.argv)
