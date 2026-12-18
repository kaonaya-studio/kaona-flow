"""Tests for NetGuard and UIPI bridge hardening.

Run: engine\\.venv\\Scripts\\python.exe -m unittest discover -s engine/tests -t .
"""

import socket
import unittest

from engine import net_guard


class NetGuardTests(unittest.TestCase):
    def setUp(self):
        net_guard.set_strict(False)

    def tearDown(self):
        net_guard.set_strict(False)

    def test_local_addresses_allowed(self):
        self.assertTrue(net_guard.is_local_address("127.0.0.1"))
        self.assertTrue(net_guard.is_local_address("::1"))
        self.assertTrue(net_guard.is_local_address("192.168.5.10"))
        self.assertTrue(net_guard.is_local_address("10.0.0.5"))
        self.assertTrue(net_guard.is_local_address("172.16.0.1"))
        # CGNAT range (mesh VPN)
        self.assertTrue(net_guard.is_local_address("100.64.0.1"))
        self.assertTrue(net_guard.is_local_address("100.100.100.100"))

    def test_public_addresses_rejected(self):
        self.assertFalse(net_guard.is_local_address("8.8.8.8"))
        self.assertFalse(net_guard.is_local_address("1.1.1.1"))
        self.assertFalse(net_guard.is_local_address("142.250.190.46"))

    def test_strict_mode_blocks_public_socket_connect(self):
        net_guard.set_strict(True)
        s = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        try:
            with self.assertRaises(net_guard.StrictLocalBlocked):
                s.connect(("8.8.8.8", 53))
        finally:
            s.close()


if __name__ == "__main__":
    unittest.main()
