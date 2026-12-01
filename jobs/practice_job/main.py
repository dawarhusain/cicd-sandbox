import sys

from dt_common import banner


def greet(name):
    return f"hello {name}"


def main(argv):
    print(banner("glue"))
    print(greet("glue v2"))


if __name__ == "__main__":
    main(sys.argv)
