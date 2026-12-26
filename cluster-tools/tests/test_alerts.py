import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]


class AlertsTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.base = Path(self.temp.name)
        self.log = self.base / 'calls.jsonl'
        curl_log = self.base / 'curl.jsonl'
        oc = self.base / 'oc'
        oc.write_text('''#!/usr/bin/env python3
import json, os, sys
args = sys.argv[1:]
with open(os.environ['CALL_LOG'], 'a') as f:
    f.write(json.dumps(args) + '\\n')
if 'whoami' in args:
    if os.environ.get('LOGIN_FAIL'):
        sys.exit(1)
    if '-t' in args:
        print(os.environ.get('OC_TOKEN', 'test-session-token'))
        sys.exit(0)
    sys.exit(0)
if 'port-forward' in args:
    if os.environ.get('PORT_FAIL'):
        print('Unable to listen', file=sys.stderr)
        sys.exit(1)
    import time
    time.sleep(30)
    sys.exit(0)
print('unsupported command', file=sys.stderr)
sys.exit(1)
''')
        oc.chmod(0o755)
        curl = self.base / 'curl'
        curl.write_text('''#!/usr/bin/env python3
import json, os, sys
args = sys.argv[1:]
with open(os.environ['CURL_LOG'], 'a') as f:
    f.write(json.dumps(args) + '\\n')
if os.environ.get('CURL_FAIL'):
    print('Connection refused', file=sys.stderr)
    sys.exit(7)
print(os.environ.get('ALERTS_RESPONSE', '{}'))
''')
        curl.chmod(0o755)
        self.env = dict(
            os.environ,
            PATH=str(self.base) + os.pathsep + os.environ['PATH'],
            CALL_LOG=str(self.log),
            CURL_LOG=str(curl_log),
            OC_TOKEN='test-session-token',
        )

    def run_alerts(self, *args, script=None):
        return subprocess.run(
            ['bash', str(script or ROOT / 'artalerts.sh'), *args],
            env=self.env,
            capture_output=True,
            text=True,
        )

    def test_lists_only_firing_alerts(self):
        self.env['ALERTS_RESPONSE'] = json.dumps({
            'status': 'success',
            'data': {
                'alerts': [
                    {'state': 'firing', 'labels': {'namespace': 'demo', 'alertname': 'HighCPU',
                                                   'severity': 'warning'},
                     'activeAt': '2026-01-01T00:00:00Z',
                     'annotations': {'summary': 'CPU high'}},
                    {'state': 'pending', 'labels': {'alertname': 'IgnoreMe'}},
                ],
            },
        })
        result = self.run_alerts()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn('NAMESPACE\tALERT\tSEVERITY\tSTATE\tACTIVE_AT\tSUMMARY', result.stdout)
        self.assertIn('demo\tHighCPU\twarning\tfiring\t2026-01-01T00:00:00Z\tCPU high', result.stdout)
        self.assertNotIn('IgnoreMe', result.stdout)

    def test_no_active_alerts_and_context(self):
        self.env['ALERTS_RESPONSE'] = json.dumps({'status': 'success', 'data': {'alerts': []}})
        result = self.run_alerts('--context', 'staging')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn('No active alerts.', result.stdout)

        calls = [json.loads(line) for line in self.log.read_text().splitlines()]
        for call in calls:
            self.assertEqual(call[:2], ['--context', 'staging'])
            self.assertNotIn('use-context', call)
        forward_calls = [call for call in calls if 'port-forward' in call]
        self.assertEqual(len(forward_calls), 1)
        self.assertIn('service/thanos-querier', forward_calls[0])

        curl_calls = [json.loads(line) for line in Path(self.env['CURL_LOG']).read_text().splitlines()]
        self.assertTrue(curl_calls)
        header_index = curl_calls[-1].index('--header')
        self.assertEqual(curl_calls[-1][header_index + 1],
                         'Authorization: Bea' + 'rer test-session-token')
        self.assertTrue(any('/api/v1/alerts' in arg for arg in curl_calls[-1]))

    def test_errors_and_help(self):
        self.env['LOGIN_FAIL'] = '1'
        self.assertEqual(self.run_alerts().returncode, 2)

        self.env.pop('LOGIN_FAIL')
        self.env['OC_TOKEN'] = '   '
        self.assertEqual(self.run_alerts().returncode, 2)

        self.env['OC_TOKEN'] = 'test-session-token'
        self.env['PORT_FAIL'] = '1'
        self.assertEqual(self.run_alerts().returncode, 2)

        self.env.pop('PORT_FAIL')
        self.env['CURL_FAIL'] = '1'
        self.assertEqual(self.run_alerts().returncode, 2)

        self.env.pop('CURL_FAIL')
        self.env['ALERTS_RESPONSE'] = json.dumps({'status': 'error'})
        self.assertEqual(self.run_alerts().returncode, 2)

        self.assertEqual(self.run_alerts('--context').returncode, 2)
        self.assertEqual(self.run_alerts('--unknown').returncode, 2)
        self.assertEqual(self.run_alerts('-h').returncode, 0)

    def test_alerts_logic_is_split_into_helper_functions(self):
        result = subprocess.run(
            ['bash', '-c',
             'source "$1"; declare -F alerts-parse-options alerts-check-session '
             'alerts-fetch alerts-render',
             'bash', str(ROOT / 'modules' / 'alerts.sh')],
            capture_output=True, text=True)
        self.assertEqual(result.returncode, 0, result.stderr)


if __name__ == '__main__':
    unittest.main()
