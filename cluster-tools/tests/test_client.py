import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]


class ClientTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.base = Path(temp.name)
        self.log = self.base / 'calls.jsonl'
        self.env = dict(os.environ, PATH=str(self.base) + os.pathsep + os.environ['PATH'],
                        CALL_LOG=str(self.log), HOME=str(self.base))
        self.env.pop('CLUSTER_TOOLS_CLIENT', None)
        for name in ('kubectl', 'oc'):
            client = self.base / name
            client.write_text('''#!/usr/bin/env python3
import json, os, sys
with open(os.environ['CALL_LOG'], 'a') as log:
    print(json.dumps([os.path.basename(sys.argv[0]), *sys.argv[1:]]), file=log)
if os.path.basename(sys.argv[0]) == os.environ.get('FAIL_CLIENT'):
    sys.exit('Forbidden')
if sys.argv[1:3] == ['get', 'groups']:
    print('alice bob')
elif sys.argv[1:3] == ['get', 'user']:
    print('NAME FULLNAME')
''')
            client.chmod(0o755)

    def run_script(self, filename, *args):
        return subprocess.run(['bash', str(filename), *args], env=self.env,
                              capture_output=True, text=True)

    def calls(self):
        return [json.loads(line) for line in self.log.read_text().splitlines()]

    def test_resources_uses_client_precedence_and_preserves_args(self):
        source = ROOT / 'artresources.sh'
        result = self.run_script(source, '-n', 'demo')
        self.assertEqual(result.returncode, 0, result.stderr)
        result = self.run_script(ROOT.parent / 'run.sh', '-i')
        self.assertEqual(result.returncode, 0, result.stderr)
        bin_dir = self.base / '.local/bin'
        for name in ('oc-artresources', 'kubectl-artresources'):
            result = self.run_script(bin_dir / name, '-n', 'demo')
            self.assertEqual(result.returncode, 0, result.stderr)
        self.env['CLUSTER_TOOLS_CLIENT'] = 'oc'
        for args in [('-n', 'demo'), ('-n', 'demo', '--client', 'kubectl')]:
            result = self.run_script(bin_dir / 'kubectl-artresources', *args)
            self.assertEqual(result.returncode, 0, result.stderr)

        calls = self.calls()
        self.assertEqual([call[0] for call in calls], ['kubectl', 'oc', 'kubectl', 'oc', 'kubectl'])
        for call in calls:
            self.assertEqual(call[1:6], ['get', 'pods', '-n', 'demo', '-o'])
            self.assertTrue(call[6].startswith('custom-columns=NAMESPACE:.metadata.namespace'))

    def test_no_retry_after_api_error(self):
        self.env['FAIL_CLIENT'] = 'kubectl'
        result = self.run_script(ROOT / 'artresources.sh', '--client=kubectl')
        self.assertEqual(result.returncode, 1)
        self.assertIn('Forbidden', result.stderr)
        self.assertEqual([call[0] for call in self.calls()], ['kubectl'])

    def test_default_falls_back_only_if_kubectl_is_missing(self):
        (self.base / 'kubectl').unlink()
        env = dict(self.env, PATH=str(self.base))
        result = subprocess.run(
            [shutil.which('bash'), '-c', 'source "$1"; cluster-select-client',
             'artresources.sh', str(ROOT / 'modules/client.sh')],
            env=env, capture_output=True, text=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.strip(), 'oc')
        result = subprocess.run(
            [shutil.which('bash'), '-c', 'source "$1"; cluster-select-client',
             'kubectl-artresources', str(ROOT / 'modules/client.sh')],
            env=env, capture_output=True, text=True)
        self.assertEqual(result.returncode, 2)
        self.assertIn('Required client not found: kubectl', result.stderr)
        self.assertFalse(self.log.exists())

    def test_uninstall_removes_retired_connect_plugins(self):
        installer = ROOT.parent / 'run.sh'
        bin_dir = self.base / '.local/bin'
        result = self.run_script(installer, '-i')
        self.assertEqual(result.returncode, 0, result.stderr)
        retired = [bin_dir / name for name in ('oc-artconnect', 'kubectl-artconnect')]
        for plugin in retired:
            self.assertFalse(plugin.exists())
            plugin.touch()
        result = self.run_script(installer, '-u')
        self.assertEqual(result.returncode, 0, result.stderr)
        for plugin in retired:
            self.assertFalse(plugin.exists())

    def test_openshift_plugins_reject_explicit_kubectl(self):
        for name in ('artusers.sh', 'artalerts.sh'):
            with self.subTest(plugin=name):
                result = self.run_script(ROOT / name, '--client', 'kubectl', '-h')
                self.assertEqual(result.returncode, 2)
                self.assertIn('requires oc', result.stderr)
        self.assertFalse(self.log.exists())

    def test_users_queries_each_group_once_with_oc(self):
        self.env['CLUSTER_TOOLS_CLIENT'] = 'kubectl'
        result = self.run_script(ROOT / 'artusers.sh', 'devs')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.count('GROUP devs'), 1)
        self.assertEqual(self.calls(), [
            ['oc', 'get', 'groups', '-o', 'jsonpath={.users[*]}', '--', 'devs'],
            ['oc', 'get', 'user', '-o', 'custom-columns=NAME:.metadata.name,FULLNAME:.fullName',
             '--', 'alice', 'bob'],
        ])

    def test_missing_dependency_is_reported_by_shared_check(self):
        result = subprocess.run(
            ['bash', '-c', 'source "$1"; cluster-require-commands missing-cluster-tools-test-cli',
             'arthealth.sh', str(ROOT / 'modules/client.sh')],
            env=self.env, capture_output=True, text=True)
        self.assertEqual(result.returncode, 2)
        self.assertIn('Required command not found: missing-cluster-tools-test-cli', result.stderr)

    def test_invalid_client_does_not_contact_cluster(self):
        for args in [('--client',), ('--client=helm',)]:
            result = self.run_script(ROOT / 'artresources.sh', *args)
            self.assertEqual(result.returncode, 2)
        self.assertFalse(self.log.exists())


if __name__ == '__main__':
    unittest.main()
