import datetime
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]


class HealthTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.base = Path(self.temp.name)
        self.log = self.base / 'calls.jsonl'
        oc = self.base / 'oc'
        oc.write_text('''#!/usr/bin/env python3
import json, os, sys
args = sys.argv[1:]
with open(os.environ['CALL_LOG'], 'a') as f:
    f.write(json.dumps(args) + '\\n')
if 'get' not in args:
    sys.exit(f'Unexpected command: {args!r}')
if os.environ.get('LOGIN_FAIL'):
    sys.exit('Unauthorized')
kind = args[args.index('get') + 1]
if kind == os.environ.get('FAIL_KIND'):
    print('Forbidden', file=sys.stderr)
    sys.exit(1)
if kind == os.environ.get('BAD_JSON'):
    print('invalid json')
else:
    print(json.dumps({'items': json.loads(os.environ['FIXTURES'])[kind]}))
''')
        oc.chmod(0o755)
        (self.base / 'kubectl').symlink_to(oc)
        self.env = dict(os.environ, PATH=str(self.base) + os.pathsep + os.environ['PATH'],
                        CALL_LOG=str(self.log))
        self.env.pop('CLUSTER_TOOLS_CLIENT', None)
        self.data = {
            'nodes': [{'metadata': {'name': 'worker'}, 'status': {'conditions': [
                {'type': 'Ready', 'status': 'True'}]}}],
            'pods': [{'metadata': {'name': 'app', 'namespace': 'demo'}, 'status': {
                'phase': 'Running', 'conditions': [{'type': 'Ready', 'status': 'True'}],
                'containerStatuses': [{'name': 'app', 'restartCount': 0}]}}],
            'events': [],
        }

    def run_health(self, *args, script=None):
        self.env['FIXTURES'] = json.dumps(self.data)
        return subprocess.run(['bash', str(script or ROOT / 'arthealth.sh'), *args],
                              env=self.env, capture_output=True, text=True)

    def test_healthy_and_completed_pod(self):
        self.data['pods'].append({'metadata': {'name': 'job', 'namespace': 'demo'},
                                  'status': {'phase': 'Succeeded'}})
        for client in ('kubectl', 'oc'):
            with self.subTest(client=client):
                result = self.run_health('--client', client)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(result.stdout.count('No findings.'), 3)

    def test_findings_and_event_window(self):
        self.data['nodes'][0]['status']['conditions'][0]['status'] = 'Unknown'
        self.data['pods'][0]['status']['containerStatuses'][0]['restartCount'] = 4
        self.data['pods'].append({'metadata': {'name': 'pending', 'namespace': 'demo'},
                                  'status': {'phase': 'Pending'}})
        now = datetime.datetime.now(datetime.timezone.utc)
        for name, delta in [('recent-event', 0), ('old-event', 120)]:
            self.data['events'].append({
                'metadata': {'namespace': 'demo'}, 'type': 'Warning', 'reason': name,
                'message': 'test', 'series': {'lastObservedTime':
                    (now - datetime.timedelta(minutes=delta)).isoformat().replace('+00:00', 'Z')},
            })
        result = self.run_health()
        self.assertEqual(result.returncode, 1, result.stderr)
        for value in ['Ready=Unknown', 'Restarts=app=4', 'pending', 'recent-event']:
            self.assertIn(value, result.stdout)
        self.assertNotIn('old-event', result.stdout)
        self.assertEqual(self.run_health('--minutes', '180', '--restarts', '5').returncode, 1)

    def test_context_and_scope(self):
        result = self.run_health('--context', 'staging', '-n', 'demo')
        self.assertEqual(result.returncode, 0, result.stderr)
        calls = [json.loads(line) for line in self.log.read_text().splitlines()]
        for call in calls:
            self.assertEqual(call[:2], ['--context', 'staging'])
            self.assertNotIn('use-context', call)
            if 'get' in call:
                if 'nodes' in call:
                    self.assertNotIn('-n', call)
                else:
                    self.assertEqual(call[-2:], ['-n', 'demo'])

    def test_permission_error_continues_and_overrides_findings(self):
        self.env['FAIL_KIND'] = 'nodes'
        self.data['pods'][0]['status']['phase'] = 'Failed'
        result = self.run_health()
        self.assertEqual(result.returncode, 2)
        self.assertIn('incomplete', result.stderr)
        self.assertIn('Failed', result.stdout)
        self.assertIn('=== events ===', result.stdout)

    def test_bad_json_and_authentication(self):
        self.env['BAD_JSON'] = 'pods'
        self.assertEqual(self.run_health().returncode, 2)
        self.env['LOGIN_FAIL'] = '1'
        result = self.run_health()
        self.assertEqual(result.returncode, 2)
        self.assertIn('Unauthorized', result.stderr)

    def test_arguments_and_help_do_not_contact_cluster(self):
        for args in [('--minutes', '0'), ('--restarts', 'abc'), ('-n',), ('--unknown',)]:
            self.assertEqual(self.run_health(*args).returncode, 2)
        self.assertEqual(self.run_health('-h').returncode, 0)
        self.assertFalse(self.log.exists())

    def test_health_logic_is_split_into_helper_functions(self):
        result = subprocess.run(
            ['bash', '-c',
             'source "$1"; declare -F health-parse-options health-fetch-kind '
             'health-jq-filter health-report-kind',
             'bash', str(ROOT / 'modules' / 'health.sh')],
            capture_output=True, text=True)
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_install_and_uninstall(self):
        home = self.base / 'home'
        home.mkdir()
        (home / '.bashrc').write_text('# preserved\n')
        env = dict(self.env, HOME=str(home))
        for flag in ['-i', '-u']:
            result = subprocess.run(
                ['bash', str(ROOT.parent / 'run.sh'), flag], cwd=self.base, env=env,
                capture_output=True, text=True)
            self.assertEqual(result.returncode, 0, result.stderr)
            bin_dir = home / '.local/bin'
            for name in ('oc-arthealth', 'kubectl-arthealth', 'oc-artalerts'):
                plugin = bin_dir / name
                if flag == '-i':
                    result = subprocess.run([str(plugin), '-h'], env=env,
                                            capture_output=True, text=True)
                    self.assertEqual(result.returncode, 0, result.stderr)
                else:
                    self.assertFalse(plugin.exists())
            self.assertEqual((bin_dir / 'cluster-tools-bootstrap.sh').is_file(), flag == '-i')
            self.assertFalse((bin_dir / 'kubectl-artalerts').exists())
        self.assertEqual((home / '.bashrc').read_text(), '# preserved\n')


if __name__ == '__main__':
    unittest.main()
