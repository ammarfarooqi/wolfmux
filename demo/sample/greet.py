"""greet: print a greeting."""
import sys


def main(argv):
    name = argv[0] if argv else "world"
    print("Hello, %s!" % name)


if __name__ == "__main__":
    main(sys.argv[1:])
