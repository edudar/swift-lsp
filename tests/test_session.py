import importlib.util
import json
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch
from argparse import Namespace

SCRIPT = (Path(__file__).resolve().parents[1] / 'plugins' / 'swift-lsp'
          / 'skills' / 'swift-definition' / 'scripts' / 'definition.py')
spec = importlib.util.spec_from_file_location('navigation', SCRIPT)
navigation = importlib.util.module_from_spec(spec)
spec.loader.exec_module(navigation)


def frame(message):
    body = json.dumps(message, ensure_ascii=False).encode()
    return f'Content-Length: {len(body)}\r\n\r\n'.encode() + body


class ProtocolTests(unittest.TestCase):
    def setUp(self):
        self.session = navigation.Session(
            [sys.executable, '-c', 'import sys; sys.stdin.buffer.read()'],
            Path.cwd())
        self.addCleanup(self.session.close)

    def test_fragmented_header_and_unicode_body(self):
        message = {'id': 1, 'result': '🌊'}
        encoded = frame(message)
        fragments = [encoded[:9], encoded[9:-2], encoded[-2:]]
        with patch.object(self.session.selector, 'select', return_value=[True]):
            with patch.object(navigation.os, 'read', side_effect=fragments):
                self.assertEqual(self.session.receive(float('inf')), message)

    def test_combined_frames_preserve_the_next_response(self):
        first, second = {'id': 1, 'result': []}, {'id': 2, 'result': None}
        with patch.object(self.session.selector, 'select', return_value=[True]):
            with patch.object(navigation.os, 'read', return_value=frame(first) + frame(second)):
                self.assertEqual(self.session.receive(float('inf')), first)
                self.assertEqual(self.session.receive(float('inf')), second)

    def test_malformed_header_is_a_protocol_error(self):
        with patch.object(self.session.selector, 'select', return_value=[True]):
            with patch.object(navigation.os, 'read', return_value=b'Other: 1\r\n\r\n{}'):
                with self.assertRaises(navigation.NavigationError) as error:
                    self.session.receive(float('inf'))
        self.assertEqual(error.exception.code, 'protocol')

    def test_subprocess_exit_is_explicit(self):
        with patch.object(self.session.selector, 'select', return_value=[True]):
            with patch.object(navigation.os, 'read', return_value=b''):
                with self.assertRaises(navigation.NavigationError) as error:
                    self.session.request('test', {})
        self.assertEqual(error.exception.code, 'server_exit')

    def test_expired_request_sends_cancellation(self):
        with patch.object(navigation, 'REQUEST_TIMEOUT', 0):
            with patch.object(self.session, 'send') as send:
                with self.assertRaises(TimeoutError):
                    self.session.request('test', {})
        self.assertEqual(send.call_args.args[0]['method'], '$/cancelRequest')
        self.assertEqual(send.call_args.args[0]['params'], {'id': 1})

    def test_interleaved_edit_request_is_refused_without_losing_response(self):
        request = {'id': 'server-request', 'method': 'workspace/applyEdit', 'params': {}}
        response = {'id': 1, 'result': ['resolved']}
        with patch.object(self.session, 'receive', side_effect=[request, response]):
            with patch.object(self.session, 'send') as send:
                self.assertEqual(self.session.request('test', {}), ['resolved'])
        reply = send.call_args.args[0]
        self.assertFalse(reply['result']['applied'])
        self.assertEqual(reply['id'], 'server-request')

    def test_close_reaps_the_server_process(self):
        self.session.close()
        self.assertIsNotNone(self.session.process.returncode)

    def test_notifications_do_not_extend_the_request_deadline(self):
        notification = {'method': '$/progress', 'params': {}}
        with patch.object(navigation.time, 'monotonic', side_effect=[0, 0, navigation.REQUEST_TIMEOUT]):
            with patch.object(self.session, 'receive', side_effect=[notification, TimeoutError]) as receive:
                with patch.object(self.session, 'send'):
                    with self.assertRaises(TimeoutError):
                        self.session.request('test', {})
        self.assertEqual(receive.call_count, 1)

    def test_blocked_stdin_write_times_out_without_sleeping(self):
        with patch.object(navigation.os, 'write', side_effect=BlockingIOError):
            with patch.object(navigation.selectors, 'DefaultSelector') as selector:
                selector.return_value.__enter__.return_value.select.return_value = []
                with self.assertRaises(TimeoutError):
                    self.session.send({'method': 'test'})

    def test_unadvertised_dynamic_registration_is_rejected(self):
        with patch.object(self.session, 'send') as send:
            self.session.respond({'id': 9, 'method': 'client/registerCapability', 'params': {}})
        self.assertEqual(send.call_args.args[0]['error']['code'], navigation.METHOD_NOT_FOUND)

    def test_server_logs_are_drained_but_capture_is_bounded(self):
        log_size = navigation.READ_BYTES * 2
        response = frame({'id': 1, 'result': 'ready'})
        peer = ('import sys; sys.stdin.buffer.read(1); '
                f'sys.stderr.buffer.write(b"x" * {log_size}); sys.stderr.flush(); '
                f'sys.stdout.buffer.write({response!r}); sys.stdout.flush(); '
                'sys.stdin.buffer.read()')
        session = navigation.Session([sys.executable, '-c', peer], Path.cwd())
        try:
            self.assertEqual(session.request('test', {}), 'ready')
        finally:
            session.close()
        self.assertEqual(len(session.stderr), navigation.MAX_LOG_BYTES)
        self.assertTrue(session.is_log_truncated)

    def test_non_object_json_is_rejected(self):
        with patch.object(self.session.selector, 'select', return_value=[True]):
            with patch.object(navigation.os, 'read', return_value=frame([])):
                with self.assertRaises(navigation.NavigationError) as error:
                    self.session.receive(float('inf'))
        self.assertEqual(error.exception.code, 'protocol')


class SnapshotTests(unittest.TestCase):
    def test_changed_source_aborts_before_the_repeat_query(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            (root / 'Package.swift').write_text('fixture')
            source = root / 'Example.swift'
            source.write_text('let value = 1')
            args = Namespace(workspace=str(root), file=str(source), line=1, column=1,
                             operation='definition', server_path=sys.executable)
            def reply(method, params):
                if method == 'initialize':
                    return {'capabilities': {'definitionProvider': True}}
                source.write_text('let value = 2')
                return []
            with patch.object(navigation, 'Session') as session_type:
                session_type.return_value.request.side_effect = reply
                session_type.return_value.stderr = bytearray()
                session_type.return_value.is_log_truncated = False
                with self.assertRaises(navigation.NavigationError) as error:
                    navigation.lookup(args)
                session_type.return_value.close.assert_called()
            self.assertEqual(error.exception.code, 'source_changed')
