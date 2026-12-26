import os
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]


class DisksTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        oc = Path(temp.name) / 'oc'
        oc.write_text(r'''#!/usr/bin/env python3
import os
import sys

args = sys.argv[1:]
if args[:2] == ['get', 'nodes']:
    selector = ['-l', 'pool=workers'] if os.environ.get('EXPECT_SELECTOR') else []
    if args[2:] == selector + ['-o', r'jsonpath={range .items[*]}{.metadata.name}{"\n"}{end}']:
        print('node-a\nnode-b')
        sys.exit(0)
elif args == ['get', 'volumeattachments.storage.k8s.io', '-o',
              r'jsonpath={range .items[*]}{.spec.nodeName}{"\t"}{.spec.attacher}{"\n"}{end}']:
    if os.environ.get('ATTACHMENTS_FORBIDDEN'):
        sys.exit('Forbidden')
    if not os.environ.get('EMPTY_ATTACHMENTS'):
        print('node-a\tdisk.csi.azure.com')
        print('node-a\tdisk.csi.azure.com')
        print('node-b\tother.csi.example')
        print('outside-selection\tdisk.csi.azure.com')
    sys.exit(0)

sys.exit(f'Unexpected arguments: {args!r}')
''')
        oc.chmod(0o755)
        (Path(temp.name) / 'kubectl').symlink_to(oc)
        self.env = dict(os.environ, PATH=temp.name + os.pathsep + os.environ['PATH'])
        self.env.pop('CLUSTER_TOOLS_CLIENT', None)

    def run_disks(self, *args):
        return subprocess.run(['bash', str(ROOT / 'artdisks.sh'), *args], env=self.env,
                              capture_output=True, text=True)

    def test_jsonpath_counts_only_matching_attachments(self):
        self.env['EXPECT_SELECTOR'] = '1'
        for client in ('kubectl', 'oc'):
            with self.subTest(client=client):
                result = self.run_disks('--client', client, '-l', 'pool=workers', '-o', 'csv')
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(result.stdout.splitlines(), [
                    'node,csi_driver,attached_disks',
                    'node-a,disk.csi.azure.com,2',
                    'node-b,disk.csi.azure.com,0',
                    'TOTAL,disk.csi.azure.com,2',
                ])

    def test_empty_attachments_have_zero_total(self):
        self.env['EMPTY_ATTACHMENTS'] = '1'
        result = self.run_disks()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.splitlines()[-1].split(), ['TOTAL', 'disk.csi.azure.com', '0'])

    def test_volumeattachment_api_error_is_reported(self):
        self.env['ATTACHMENTS_FORBIDDEN'] = '1'
        result = self.run_disks()
        self.assertEqual(result.returncode, 1)
        self.assertIn('Forbidden', result.stderr)
        self.assertIn('Failed to read VolumeAttachments', result.stderr)
        self.assertEqual(result.stdout, '')


if __name__ == '__main__':
    unittest.main()
