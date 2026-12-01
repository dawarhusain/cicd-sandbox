import sys


def greet(name):
    return f"hello {name}"


def main(argv):
    print(greet("glue v2"))


if __name__ == "__main__":
    main(sys.argv)
