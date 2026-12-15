"""Exercise runner failure reporting without building or touching a simulator."""
from contextlib import redirect_stdout
from io import StringIO
import json
import os
from pathlib import Path
import re
import shutil
import sys
import socket
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]


sys.path.insert(0, str(ROOT / 'scripts'))
from native_groups import selectors, timing


class SimulatorGroups(unittest.TestCase):
    def test_timing_separates_first_launch_from_slow_test_duration(self):
        with tempfile.TemporaryDirectory() as directory:
            log = Path(directory) / "xcode-tests.txt"
            log.write_text("""Test Case '-[GitTokUITests.Profile testFirst]' started.
    t =     1.47s     Launch dev.gittok.ios
    t =    86.67s         Setting up automation session
Test Case '-[GitTokUITests.Profile testFirst]' failed (130.615 seconds).
Test Case '-[GitTokUITests.Profile testNext]' started.
    t =     1.00s     Launch dev.gittok.ios
    t =     3.00s         Setting up automation session
Test Case '-[GitTokUITests.Profile testNext]' passed (12.432 seconds).
""")
            with redirect_stdout(StringIO()) as report:
                timing(log)
        summary = report.getvalue()
        self.assertIn("GitTokUITests.Profile | 2 | 143.0", summary)
        self.assertIn("automation setup took 85.2 seconds", summary)
        self.assertLess(summary.index("testFirst"), summary.index("testNext"))

    def test_parallel_groups_cover_each_original_suite_once(self):
        sources = [path.read_text() for path in (ROOT / 'GitTokUITests').glob('*.swift')]
        suites = {'GitTokUITests/' + name for text in sources
                  for name in re.findall(r'class\s+(\w+)\s*:\s*XCTestCase', text)}
        self.assertIn('GitTokUITests/WalkthroughCompositionUITests', suites)
        self.assertIn('GitTokUITests/PreviewProvenanceAccessibilityUITests', suites)
        workflow = (ROOT / '.github/workflows/ios.yml').read_text()
        matrices = [json.loads(value) for value in re.findall(r"groups: '(.+)'", workflow)]
        self.assertEqual(len(matrices), 2)
        self.assertEqual(selectors('all'), [])
        with self.assertRaises(ValueError):
            selectors('missing')

        def selected(group, suite):
            options = selectors(group)
            includes = [arg.split(':')[1] for arg in options if arg.startswith('-only-testing:')]
            return (not includes or suite in includes) and '-skip-testing:' + suite not in options

        for group in matrices[0] + matrices[1]:
            self.assertTrue(selectors(group))
            for option in selectors(group):
                self.assertIn(option.split(':')[1], suites)
        # Entire core target and new suites must keep running even before assignment.
        for suite in suites | {'GitTokCoreTests', 'GitTokUITests/FutureUITests'}:
            for original, groups in zip(('discovery', 'walkthrough'), matrices):
                self.assertEqual(sum(selected(group, suite) for group in groups),
                                 int(selected(original, suite)), (original, suite))


class NativeRunnerFailures(unittest.TestCase):
    def setUp(self):
        self.directory = tempfile.TemporaryDirectory(prefix='gittok-runner-check-')
        self.addCleanup(self.directory.cleanup)
        self.root = Path(self.directory.name)
        self.bin = self.root / 'bin'
        self.bin.mkdir()
        # Use real local HTTP tools, but never a real Xcode/simulator command.
        for tool in ('dirname', 'mkdir', 'mktemp', 'tee', 'node', 'python3', 'curl', 'sleep'):
            executable = shutil.which(tool)
            self.assertIsNotNone(executable, f'Install {tool} before running harness checks')
            (self.bin / tool).symlink_to(executable)
        for tool in ('xcodebuild', 'xcrun'):
            stub = self.bin / tool
            stub.write_text('#!/bin/bash\nexit 7\n')
            stub.chmod(0o755)
        self.output = self.root / 'results'
        self.environment = dict(os.environ, PATH=str(self.bin), GITTOK_TEST_OUTPUT=str(self.output))
        self.environment.pop('GITTOK_ALLOW_LIVE_TESTS', None)

    def run_runner(self, *arguments):
        result = subprocess.run(['/bin/bash', str(ROOT / 'scripts/test-ios.sh'), *arguments],
                                env=self.environment, capture_output=True, text=True, timeout=20)
        self.assertNotEqual(result.returncode, 0)
        return result

    def assert_failure(self, phase):
        status = json.loads((self.output / 'status.json').read_text())
        self.assertEqual(status['native'], 'failed')
        self.assertEqual(status['phase'], phase)
        return (self.output / 'runner.log').read_text()

    def test_missing_tool_retains_preflight_failure(self):
        (self.bin / 'xcodebuild').unlink()
        self.run_runner()
        self.assertIn('Missing xcodebuild', self.assert_failure('preflight'))

    def test_rejected_argument_retains_preflight_failure(self):
        self.run_runner('-destination=unowned-simulator')
        self.assertIn('Only -only-testing:', self.assert_failure('preflight'))

    def test_reused_output_preserves_previous_result(self):
        (self.output / 'Tests.xcresult').mkdir(parents=True)
        original = '{"native":"passed"}\n'
        (self.output / 'status.json').write_text(original)
        self.run_runner()
        self.assertEqual((self.output / 'status.json').read_text(), original)
        rejected = list(self.output.glob('rejected-invocation.*/status.json'))
        self.assertEqual(len(rejected), 1)
        self.assertEqual(json.loads(rejected[0].read_text())['native'], 'failed')

    def test_active_listener_is_not_replaced(self):
        address = ('127.0.0.1', 18580)
        with socket.socket() as listener:
            listener.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
            listener.bind(address)
            listener.listen()
            self.run_runner()
            self.assertIn('Port 18580 is occupied', self.assert_failure('server'))
            with socket.create_connection(address, timeout=1):
                pass

    def test_simulator_setup_failure_stops_owned_http_server(self):
        # A stub simctl fails after the actual fixture server has become ready.
        self.run_runner()
        self.assert_failure('simulator')
        self.assertIn('/gittok/healthz', (self.output / 'simulation.ndjson').read_text())
        with socket.socket() as probe:
            self.assertNotEqual(probe.connect_ex(('127.0.0.1', 18580)), 0)


if __name__ == '__main__':
    unittest.main()
