"""Offline transaction checks; all installs target isolated temporary directories."""
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

REPO = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(REPO / 'server/lib'))
import config_tx as tx


class Transactions(unittest.TestCase):
    def setUp(self):
        work = tempfile.TemporaryDirectory()
        self.addCleanup(work.cleanup)
        self.work = Path(work.name)
        self.root = self.work / 'conf'
        self.root.mkdir()
        (self.root / 'VERSION').write_text('old')
        (self.root / 'sing-box.json').write_text('{}')
        (self.root / 'local.txt').write_text('keep')
        # P0 managed entries: relay secret (0600) + share renderer in lib/.
        (self.root / 'relay-target.secret').write_text('old-secret')
        (self.root / 'relay-target.secret').chmod(0o600)
        (self.root / 'lib').mkdir()
        (self.root / 'lib/gen_clients.py').write_text('old-renderer')
        self.new = self.root / tx.TX / 'new'
        self.original = self.snapshot()

    def snapshot(self):
        return {str(p.relative_to(self.root)): (p.stat().st_mode, p.read_bytes())
                for p in self.root.rglob('*') if p.is_file()}

    def stage(self):
        tx.begin(self.root)
        for key in ('VERSION', 'client/a', 'nodes.json', 'hy2-cert.pem', 'hy2-key.pem',
                    'lib/gen_clients.py'):
            (self.new / key).write_text('new')
        (self.new / 'relay-target.secret').write_text('new-secret')
        (self.new / 'relay-target.secret').chmod(0o600)
        tls = {'certificate_path': str(self.new / 'hy2-cert.pem'),
               'key_path': str(self.new / 'hy2-key.pem')}
        (self.new / 'sing-box.json').write_text(json.dumps({'inbounds': [{'tls': tls}]}))

    def test_all_publication_cuts(self):
        real = os.replace
        for cut in range(1, 9):  # 8 managed changes incl. secret + lib renderer
            self.stage()
            count = 0
            def interrupt(a, b):
                nonlocal count
                real(a, b)
                if self.new in Path(a).parents:
                    count += 1
                    if count == cut:
                        raise InterruptedError
            with patch.object(os, 'replace', interrupt), self.assertRaises(InterruptedError):
                tx.publish(self.root)
            tx.recover(self.root)
            tx.recover(self.root)
            self.assertEqual(self.original, self.snapshot())
            self.assertFalse((self.root / 'client').exists())

    def test_sigkill_and_next_start(self):
        self.stage()
        program = """
import os, signal, sys
from pathlib import Path
sys.path.insert(0, sys.argv[1])
import config_tx as tx
root = Path(sys.argv[2])
real = os.replace
def stop(a, b):
    real(a, b)
    if b == root / 'nodes.json':
        os.kill(os.getpid(), signal.SIGKILL)
os.replace = stop
tx.publish(root)
"""
        run = subprocess.run([sys.executable, '-c', program, str(Path(tx.__file__).parent), str(self.root)])
        self.assertEqual(run.returncode, -9)
        self.assertTrue((self.root / 'nodes.json').exists())
        subprocess.run([sys.executable, tx.__file__, 'recover', str(self.root)], check=True)
        self.assertEqual(self.original, self.snapshot())

    def test_snapshot_failure(self):
        self.stage()
        with patch.object(shutil, 'copy2', side_effect=OSError(28, 'no space')):
            with self.assertRaises(OSError):
                tx.publish(self.root)
        tx.recover(self.root)
        self.assertEqual(self.original, self.snapshot())

    def test_recovery_cut(self):
        self.stage()
        tx.publish(self.root)
        real = os.replace
        def after_first(a, b):
            real(a, b)
            raise InterruptedError
        with patch.object(os, 'replace', after_first), self.assertRaises(InterruptedError):
            tx.recover(self.root)
        tx.recover(self.root)
        self.assertEqual(self.original, self.snapshot())

    def test_commit_and_noop(self):
        self.stage()
        tx.publish(self.root)
        tx.commit(self.root)
        self.assertNotIn(tx.TX, (self.root / 'sing-box.json').read_text())
        self.assertEqual('keep', (self.root / 'local.txt').read_text())
        inode = (self.root / 'VERSION').stat().st_ino
        self.stage()
        tx.publish(self.root)
        intent = json.loads((self.root / tx.TX / 'intent.json').read_text())
        self.assertEqual(intent['changes'], [])
        tx.commit(self.root)
        self.assertEqual(inode, (self.root / 'VERSION').stat().st_ino)

    def test_managed_set_and_tampered_intent(self):
        # Only lib/gen_clients.py may nest under lib/; anything else, dotfiles
        # and traversal are refused at publish and at recovery.
        for bad in ('lib/other.py', 'lib/sub/gen_clients.py', '../evil',
                    'client/../evil', '.hidden', 'client/.hidden'):
            self.assertFalse(tx.allowed(bad), bad)
        self.assertTrue(tx.allowed('lib/gen_clients.py'))
        self.assertTrue(tx.allowed('relay-target.secret'))
        self.stage()
        (self.new / 'lib/other.py').write_text('x')
        with self.assertRaises(RuntimeError):
            tx.publish(self.root)
        tx.recover(self.root)
        self.assertEqual(self.original, self.snapshot())
        # Tampered intent must not write outside the config directory.
        self.stage()
        tx.publish(self.root)
        intent = self.root / tx.TX / 'intent.json'
        plan = json.loads(intent.read_text())
        plan['changes'].append(['../evil', False])
        intent.write_text(json.dumps(plan))
        with self.assertRaises(RuntimeError):
            tx.recover(self.root)
        self.assertFalse((self.work / 'evil').exists())

    def test_lib_symlink_refused(self):
        self.stage()
        shutil.rmtree(self.root / 'lib')
        (self.root / 'lib').symlink_to(self.work)
        with self.assertRaises(RuntimeError):
            tx.publish(self.root)

    def test_commit_requires_publish_and_publish_once(self):
        tx.begin(self.root)
        with self.assertRaises(RuntimeError):
            tx.commit(self.root)
        tx.recover(self.root)
        self.stage()
        tx.publish(self.root)
        with self.assertRaises(RuntimeError):
            tx.publish(self.root)
        tx.recover(self.root)
        tx.recover(self.root)  # idempotent
        self.assertEqual(self.original, self.snapshot())

    def test_secret_mode_and_content_after_commit(self):
        self.stage()
        tx.publish(self.root)
        tx.commit(self.root)
        secret = self.root / 'relay-target.secret'
        self.assertEqual(secret.read_text(), 'new-secret')
        self.assertEqual(secret.stat().st_mode & 0o777, 0o600)
        self.assertEqual((self.root / 'lib/gen_clients.py').read_text(), 'new')

    def test_symlink_refused(self):
        self.stage()
        link = self.root / 'client'
        link.symlink_to(self.work)
        with self.assertRaises(RuntimeError):
            tx.publish(self.root)
        tx.recover(self.root)
        self.assertTrue(link.is_symlink())

    def test_lock(self):
        code = 'exec 9<"$1"; python3 "$2" lock "$1" || exit 2; python3 "$2" lock "$1" 9<"$1"'
        res = subprocess.run(['bash', '-c', code, '_', str(self.root), tx.__file__], capture_output=True)
        self.assertIn(b'already locked', res.stderr)
        self.assertEqual(res.returncode, 1)

    def test_inherited_lock(self):
        code = """exec 9<"$1"; python3 "$2" lock "$1" && bash -c 'python3 "$2" lock "$1"' _ "$1" "$2" """
        subprocess.run(['bash', '-c', code, '_', str(self.root), tx.__file__], check=True)

    def test_ctl_stopped_is_failure(self):
        src = REPO / 'server/lib/service.sh'
        cmd = '. "$1"; WR_CONF_DIR="$2"; WR_INIT=ctl; wr_write_service_files "$2" /bin/false dummy 0 /test'
        subprocess.run(['bash', '-ec', cmd, '_', str(src), str(self.root)], check=True)
        run = subprocess.run(['bash', str(self.root / 'windrush-ctl.sh'), 'status'], capture_output=True)
        self.assertEqual(run.returncode, 1)
        self.assertEqual(run.stdout.strip(), b'stopped')

    def test_installer(self):
        server = self.work / 'server'
        shutil.copytree(REPO / 'server', server)
        (self.work / 'VERSION').write_text('test')
        # Substitute only environment/deployment side effects, not generators or transaction logic.
        (server / 'lib/service.sh').write_text('wr_install_services() { test "$STOP" != restart; }\n')
        (server / 'lib/kernel.sh').write_text('wr_apply_sysctl() { :; }\n')
        (server / 'lib/pkg.sh').write_text('wr_ensure_deps() { :; }\nwr_ensure_singbox() { WR_SINGBOX_BIN="$HOME/check"; }\n')
        binary = self.work / 'check'
        binary.write_text('''#!/bin/sh
case "$3" in
  */.soliton-config-tx/*) test "$STOP" != stage || exit 31;;
  *) test "$STOP" != final || exit 32;;
esac
python3 -m json.tool "$3" >/dev/null
''')
        binary.chmod(0o700)
        for mode in ('stage', 'final', 'restart', 'ok'):
            env = dict(HOME=str(self.work), PATH=os.environ['PATH'], STOP=mode,
                       WINDRUSH_CONF_DIR=str(self.root), WINDRUSH_BIN_DIR=str(self.work / 'bin'),
                       WR_MOCK_INIT='ctl', WR_MOCK_IS_ROOT='0', WR_MOCK_CAN_SYSCTL='0',
                       WR_MOCK_IPV4='192.0.2.5', WR_MOCK_IPV6='', WR_MOCK_VIRT='container')
            run = subprocess.run(['bash', str(server / 'install.sh'), '--mode', 'relay', '--count', '1'],
                                 capture_output=True, env=env, timeout=20)
            self.assertEqual(run.returncode, {'stage': 31, 'final': 32, 'restart': 1, 'ok': 0}[mode],
                             (mode, run.returncode, run.stderr.decode()[-320:]))
            self.assertFalse((self.root / tx.TX).exists())
            if mode != 'ok':
                self.assertEqual(self.original, self.snapshot())
            else:
                self.assertEqual((self.root / 'VERSION').read_text().strip(), 'test')
                cfg = (self.root / 'config.env').read_text()
                self.assertIn("client_mux=auto", cfg)   # P0: not R8's on
                self.assertIn("remote_mux=off", cfg)    # P0: not R8's on
                self.assertTrue((self.root / 'lib/gen_clients.py').is_file())
        # Relay count>1: secret + renderer publish/roll back with the config.
        env = dict(HOME=str(self.work), PATH=os.environ['PATH'], STOP='restart',
                   WINDRUSH_CONF_DIR=str(self.root), WINDRUSH_BIN_DIR=str(self.work / 'bin'),
                   WINDRUSH_TARGET_PASSWORD='p@ss word!',
                   WR_MOCK_INIT='ctl', WR_MOCK_IS_ROOT='0', WR_MOCK_CAN_SYSCTL='0',
                   WR_MOCK_IPV4='192.0.2.5', WR_MOCK_IPV6='', WR_MOCK_VIRT='container')
        before = self.snapshot()
        run = subprocess.run(['bash', str(server / 'install.sh'), '--mode', 'relay', '--count', '3'],
                             capture_output=True, env=env, timeout=20)
        self.assertEqual(run.returncode, 1, run.stderr.decode()[-320:])
        self.assertEqual(before, self.snapshot())  # old secret/renderer intact
        env['STOP'] = 'ok'
        run = subprocess.run(['bash', str(server / 'install.sh'), '--mode', 'relay', '--count', '3'],
                             capture_output=True, env=env, timeout=20)
        self.assertEqual(run.returncode, 0, run.stderr.decode()[-320:])
        secret = self.root / 'relay-target.secret'
        self.assertEqual(secret.read_text(), 'p@ss word!')
        self.assertEqual(secret.stat().st_mode & 0o777, 0o600)
        self.assertNotIn('p@ss', (self.root / 'config.env').read_text())
        # Egress without a remote is P0 fail-closed before any transaction.
        before = self.snapshot()
        run = subprocess.run(['bash', str(server / 'install.sh'), '--mode', 'egress'],
                             capture_output=True, env=env, timeout=20)
        self.assertNotEqual(run.returncode, 0)
        self.assertFalse((self.root / tx.TX).exists())
        self.assertEqual(before, self.snapshot())


if __name__ == '__main__':
    unittest.main()
