import importlib.util
from pathlib import Path
import unittest
from unittest.mock import MagicMock, patch

module_path = Path(__file__).resolve().parents[2] / "personal" / "access.py"
spec = importlib.util.spec_from_file_location("cloudpage_access", module_path)
access = importlib.util.module_from_spec(spec)
spec.loader.exec_module(access)


class PublicAccessTests(unittest.TestCase):
    def test_external_mode_only_checks_selected_ports(self):
        with patch.object(access.socket, "socket", return_value=MagicMock()) as socket:
            self.assertEqual(access.auto_origin("8.8.4.4", "64444", "8080"), "https://8.8.4.4:64444")
            bind = socket.return_value.__enter__.return_value.bind
            self.assertEqual([call.args[0] for call in bind.call_args_list],
                             [("0.0.0.0", 8080), ("0.0.0.0", 64444)])

    def test_original_mode_retains_port_80(self):
        with patch.object(access.socket, "socket", return_value=MagicMock()) as socket:
            self.assertEqual(access.auto_origin("8.8.4.4", "443"), "https://8.8.4.4")
            bind = socket.return_value.__enter__.return_value.bind
            self.assertEqual([call.args[0] for call in bind.call_args_list],
                             [("0.0.0.0", 80), ("0.0.0.0", 443)])

    def test_conflicting_public_ports_are_rejected(self):
        with self.assertRaises(ValueError):
            access.auto_origin("8.8.4.4", "8080", "8080")

    def test_external_mode_selects_provided_pem_without_caddy_issuance(self):
        config = access.caddy_config("https://8.8.4.4:64444", external_cert=True)
        self.assertIn("auto_https off", config)
        self.assertIn("tls /external-tls/server.pem /external-tls/server.pem", config)
        self.assertIn("redir https://8.8.4.4:64444{uri} 308", config)
        self.assertNotIn("issuer acme", config)


if __name__ == "__main__":
    unittest.main()
