import os
import subprocess
import sys
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))


def run(*args):
    out = subprocess.run([sys.executable, os.path.join(HERE, "greet.py"), *args],
                         capture_output=True, text=True, cwd=HERE)
    return out.stdout.strip()


class GreetTest(unittest.TestCase):
    def test_plain(self):
        self.assertEqual(run("Ada"), "Hello, Ada!")

    def test_shout(self):
        self.assertEqual(run("--shout", "Ada"), "HELLO, ADA!")


if __name__ == "__main__":
    unittest.main()
