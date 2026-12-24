"""Tests for local-keys.sh. All keys are made up."""
import os
import subprocess
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
TEXT = '# ours\r\nSENTRY_DSN=https://k@example.com/1?a=b\r\nPOSTHOG_KEY="phc_$(echo run)"\nPOSTHOG_HOST=https://h'


class LocalKeys(unittest.TestCase):
    def load(self, release, text, **env):
        with tempfile.TemporaryDirectory() as d:
            if text is not None:
                with open(os.path.join(d, "keys.env"), "w", newline="") as f:
                    f.write(text)
            script = (
                'set -euo pipefail; source ./local-keys.sh; load_local_keys "$1" "$2/keys.env"; '
                'printf "%s|%s|%s" "${SENTRY_DSN:-}" "${POSTHOG_KEY:-}" "${POSTHOG_HOST:-}"'
            )
            clean = {k: v for k, v in os.environ.items() if k not in ("SENTRY_DSN", "POSTHOG_KEY", "POSTHOG_HOST")}
            r = subprocess.run(
                [os.environ.get("TEST_BASH", "bash"), "-c", script, "test", release, d.replace("\\", "/")],
                cwd=HERE, env={**clean, **env}, capture_output=True, text=True, check=True,
            )
            return r.stdout.split("|")

    def test_a_local_build_takes_the_keys_as_plain_text(self):
        self.assertEqual(self.load("false", TEXT), ["https://k@example.com/1?a=b", "phc_$(echo run)", "https://h"])

    def test_a_release_never_uses_the_file(self):
        self.assertEqual(self.load("true", TEXT), ["", "", ""])

    def test_keys_that_are_set_are_never_mixed_with_the_file(self):
        self.assertEqual(self.load("false", TEXT, POSTHOG_KEY="phc_other"), ["", "phc_other", ""])

    def test_a_missing_or_damaged_file_gives_nothing(self):
        for text in (None, "", "SENTRY_DSN\n=x\n"):
            self.assertEqual(self.load("false", text), ["", "", ""], text)


if __name__ == "__main__":
    unittest.main()
