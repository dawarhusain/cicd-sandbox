import sys


def greet(name):
    return f"hi {name}"


def main(argv):
    print(greet("glue v2"))


if __name__ == "__main__":
    main(sys.argv)
