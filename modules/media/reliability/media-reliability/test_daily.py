import unittest

from daily import verify_vpn, playback_proof


class Daily(unittest.TestCase):
    def test_bootstrap_reconnects_only_for_readiness(self):
        from daily import await_ready
        from unittest.mock import Mock, patch
        for error in (ConnectionRefusedError(), ConnectionResetError(), ValueError()):
            probe = Mock(side_effect=[error, True])
            with patch('daily.time.sleep'):
                await_ready(probe, 'server')
            self.assertEqual(probe.call_count, 2)
        with patch('daily.time.sleep'), self.assertRaises(RuntimeError):
            await_ready(lambda: False, 'server')

    def test_no_fallback_to_host_or_unverified_bytes(self):
        with self.assertRaises(RuntimeError):
            verify_vpn()
        for received in (b'', b'<html>', b'partial'):
            with self.assertRaises(ValueError):
                playback_proof(b'partial-content', received)

    def test_dynamic_user_state_path_is_canonical_for_both_services(self):
        from daily import exercise
        from tempfile import TemporaryDirectory
        from pathlib import Path
        from unittest.mock import patch
        with TemporaryDirectory() as tmp:
            private = Path(tmp).resolve() / 'private'
            private.mkdir()
            alias = Path(tmp) / 'state'
            alias.symlink_to(private)
            with patch('acquisition.generate', side_effect=InterruptedError) as generate:
                with self.assertRaises(InterruptedError):
                    exercise(alias, alias / 'claim')
                generate.assert_called_once_with(private)

    def test_preserve_disk_reserve(self):
        from daily import require_space
        for filesystem, free in [('tmpfs', 500), ('ext4', 99), ('ext4', 1)]:
            with self.assertRaises(RuntimeError):
                require_space(filesystem, free * 1024**3)

    def test_disk_backed_bcachefs_only_with_reserve(self):
        from daily import require_space
        require_space('bcachefs', 102 * 1024**3)
        for fs, gib in [('tmpfs', 500), ('bcachefs', 101)]:
            with self.assertRaises(RuntimeError):
                require_space(fs, gib * 1024**3)

    def test_failed_monitored_request_keeps_exclusive_claim(self):
        from acquisition import submit
        from tempfile import TemporaryDirectory
        from pathlib import Path
        from unittest.mock import Mock
        with TemporaryDirectory() as tmp:
            claim = Path(tmp) / 'day.started'
            def fail(name, kind, values, fields):
                self.assertTrue(claim.exists())
                self.assertEqual(name, 'addTitle')
                self.assertTrue(values['monitored'])
                self.assertNotIn('sourceHint', values)
                raise TimeoutError
            mutate = Mock(side_effect=fail)
            with self.assertRaises(TimeoutError):
                submit(claim, mutate, 'library', 'folder')
            with self.assertRaises(FileExistsError):
                submit(claim, mutate, 'library', 'folder')
            mutate.assert_called_once()

    def test_one_real_grab_even_if_retries_were_rejected(self):
        from acquisition import grab
        from types import SimpleNamespace
        index = SimpleNamespace(path='/manifest', payload=b'nzb', searches=['query'], fetches=['/manifest'])
        post = ('addfile', b'--nzb--')
        result = dict(status=True, nzo_ids=['job'])
        self.assertEqual(grab(index, SimpleNamespace(attempts=['addfile'], posts=[post], results=[result])), 'job')
        for posts, results in [([post, post], [result]), ([post], [dict(result, status=False)]),
                               ([post], [dict(result, nzo_ids=['a','b'])]), ([('addfile', b'wrong')], [result])]:
            with self.assertRaises((ValueError, RuntimeError)):
                grab(index, SimpleNamespace(attempts=['addfile'], posts=posts, results=results))
