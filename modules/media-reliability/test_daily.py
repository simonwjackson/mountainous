import unittest

from daily import verify_vpn, playback_proof


class Daily(unittest.TestCase):
    def test_no_fallback_to_host_or_unverified_bytes(self):
        with self.assertRaises(RuntimeError):
            verify_vpn()
        for received in (b'', b'<html>', b'partial'):
            with self.assertRaises(ValueError):
                playback_proof(b'partial-content', received)
