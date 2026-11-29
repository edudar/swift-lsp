"""Read-only saved-file navigation experiment using SourceKit-LSP."""

import argparse
import json
import os
from pathlib import Path
import selectors
import subprocess
import sys
import signal
import threading
import time

REQUEST_TIMEOUT = 30
EXIT_TIMEOUT = 5
MAX_FRAME_BYTES = 8 * 1024 * 1024
READ_BYTES = 65536
MAX_LOG_BYTES = READ_BYTES
QUERY_COUNT = 2
METHOD_NOT_FOUND = -32601
SCHEMA_VERSION = 1
OPERATIONS = {
    'status': (None, None),
    'definition': ('textDocument/definition', 'definitionProvider'),
    'hover': ('textDocument/hover', 'hoverProvider'),
    'symbols': ('textDocument/documentSymbol', 'documentSymbolProvider'),
}


class JsonArguments(argparse.ArgumentParser):
    def error(self, message):
        print(json.dumps({'schema_version': SCHEMA_VERSION, 'code': 'input', 'error': message}))
        self.exit(2)


class NavigationError(Exception):
    def __init__(self, code, message):
        super().__init__(message)
        self.code = code


class Session:
    def __init__(self, command, workspace):
        self.process = subprocess.Popen(command, cwd=workspace, stdin=subprocess.PIPE,
                                        stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                                        start_new_session=True)
        os.set_blocking(self.process.stdin.fileno(), False)
        self.selector = selectors.DefaultSelector()
        self.selector.register(self.process.stdout, selectors.EVENT_READ)
        self.pending = b''
        self.request_id = 0
        self.stderr = bytearray()
        self.is_log_truncated = False
        self.is_closed = False
        self.log_reader = threading.Thread(target=self.capture_stderr, daemon=True)
        self.log_reader.start()

    def capture_stderr(self):
        while True:
            chunk = self.process.stderr.read1(READ_BYTES)
            if not chunk:
                return
            remaining = MAX_LOG_BYTES - len(self.stderr)
            self.stderr.extend(chunk[:remaining])
            if len(chunk) > remaining:
                self.is_log_truncated = True

    def send(self, message, timeout_seconds=REQUEST_TIMEOUT):
        body = json.dumps({'jsonrpc': '2.0', **message}).encode()
        if len(body) > MAX_FRAME_BYTES:
            raise NavigationError('input', 'outgoing frame exceeds experiment limit')
        frame = memoryview(f'Content-Length: {len(body)}\r\n\r\n'.encode() + body)
        deadline = time.monotonic() + timeout_seconds
        with selectors.DefaultSelector() as writable:
            writable.register(self.process.stdin, selectors.EVENT_WRITE)
            while frame:
                remaining = deadline - time.monotonic()
                if remaining <= 0 or not writable.select(remaining):
                    raise TimeoutError('SourceKit-LSP stdin write timed out')
                try:
                    written = os.write(self.process.stdin.fileno(), frame)
                except BlockingIOError:
                    continue
                if written == 0:
                    raise NavigationError('server_exit', 'SourceKit-LSP stdin closed')
                frame = frame[written:]

    def receive(self, deadline):
        while True:
            if b'\r\n\r\n' in self.pending:
                header, body = self.pending.split(b'\r\n\r\n', 1)
                try:
                    fields = dict(line.split(':', 1) for line in header.decode().split('\r\n'))
                    length = int({key.lower(): value for key, value in fields.items()}['content-length'])
                except (ValueError, KeyError) as error:
                    raise NavigationError('protocol', 'invalid LSP frame header') from error
                if not 0 <= length <= MAX_FRAME_BYTES:
                    raise NavigationError('protocol', 'server frame exceeds experiment limit')
                if len(body) >= length:
                    self.pending = body[length:]
                    try:
                        message = json.loads(body[:length])
                    except ValueError as error:
                        raise NavigationError('protocol', 'invalid LSP JSON') from error
                    if not isinstance(message, dict):
                        raise NavigationError('protocol', 'expected an LSP object')
                    return message
            remaining = deadline - time.monotonic()
            if remaining <= 0 or not self.selector.select(remaining):
                raise TimeoutError('SourceKit-LSP request timed out')
            chunk = os.read(self.process.stdout.fileno(), READ_BYTES)
            if not chunk:
                raise NavigationError('server_exit', 'SourceKit-LSP closed stdout')
            self.pending += chunk
            if len(self.pending) > MAX_FRAME_BYTES:
                raise NavigationError('protocol', 'server buffer exceeds experiment limit')

    def request(self, method, params):
        self.request_id += 1
        identifier = self.request_id
        self.send({'id': identifier, 'method': method, 'params': params})
        deadline = time.monotonic() + REQUEST_TIMEOUT
        while True:
            try:
                if time.monotonic() >= deadline:
                    raise TimeoutError('SourceKit-LSP request timed out')
                message = self.receive(deadline)
            except TimeoutError:
                try:
                    self.send({'method': '$/cancelRequest', 'params': {'id': identifier}},
                              timeout_seconds=EXIT_TIMEOUT)
                except (OSError, TimeoutError) as error:
                    raise NavigationError('timeout', 'request expired; cancellation delivery failed') from error
                raise
            if 'method' in message:
                if 'id' in message:
                    self.respond(message)
                continue
            if message.get('id') != identifier:
                raise NavigationError('protocol', 'unexpected response ID')
            if 'error' in message:
                raise NavigationError('server_error', str(message['error']))
            if 'result' not in message:
                raise NavigationError('protocol', 'response has no result or error')
            return message['result']

    def respond(self, message):
        method = message['method']
        result = None
        if method == 'workspace/configuration':
            result = [None for _ in message.get('params', {}).get('items', [])]
        elif method == 'workspace/applyEdit':
            result = {'applied': False, 'failureReason': 'read-only experiment'}
        elif method != 'window/workDoneProgress/create':
            self.send({'id': message['id'], 'error': {
                'code': METHOD_NOT_FOUND, 'message': f'Unsupported request: {method}'}})
            return
        self.send({'id': message['id'], 'result': result})

    def signal_process_group(self, signal_number):
        try:
            os.killpg(self.process.pid, signal_number)
        except ProcessLookupError:
            pass  # The owned process group has already exited.

    def close(self):
        if self.is_closed:
            return
        self.is_closed = True
        try:
            if self.process.poll() is None:
                self.signal_process_group(signal.SIGTERM)
                try:
                    self.process.wait(timeout=EXIT_TIMEOUT)
                except subprocess.TimeoutExpired:
                    self.signal_process_group(signal.SIGKILL)
                    self.process.wait(timeout=EXIT_TIMEOUT)
        finally:
            self.signal_process_group(signal.SIGKILL)
            self.log_reader.join(timeout=EXIT_TIMEOUT)
            self.selector.close()
            self.process.stdin.close()
            self.process.stdout.close()
            self.process.stderr.close()


def read_source(source):
    with source.open('rb') as stream:
        contents = stream.read(MAX_FRAME_BYTES + 1)
    if len(contents) > MAX_FRAME_BYTES:
        raise NavigationError('input', 'source exceeds experiment size limit')
    return contents.decode('utf-8')


def lookup(arguments):
    workspace = Path(arguments.workspace).resolve(strict=True)
    if not (workspace / 'Package.swift').is_file():
        raise ValueError('workspace must be a SwiftPM package root')
    source = None
    if arguments.operation != 'status':
        if not arguments.file:
            raise ValueError('file is required for document operations')
        source = Path(arguments.file).resolve(strict=True)
        source.relative_to(workspace)
        text = read_source(source)
        lines = text.splitlines()
        line = arguments.line - 1
        column = arguments.column - 1
        if arguments.operation != 'symbols' and (
                not 0 <= line < len(lines) or not 0 <= column <= len(lines[line])):
            raise ValueError('position outside document')
        utf16_column = (len(lines[line][:column].encode('utf-16-le')) // 2
                        if arguments.operation != 'symbols' else 0)
        position = {'line': line, 'character': utf16_column}
    executable = arguments.server_path
    if not executable:
        discovery = subprocess.run(['xcrun', '--find', 'sourcekit-lsp'],
                                   check=True, capture_output=True, text=True,
                                   timeout=EXIT_TIMEOUT)
        executable = discovery.stdout.strip()
    executable = Path(executable).expanduser().resolve(strict=True)
    command = [str(executable)]
    session = Session(command, workspace)
    try:
        started = time.monotonic()
        initialized = session.request('initialize', {
            'processId': os.getpid(), 'rootUri': workspace.as_uri(),
            'capabilities': {}, 'workspaceFolders': [
                {'uri': workspace.as_uri(), 'name': workspace.name}]})
        if not isinstance(initialized, dict) or not isinstance(initialized.get('capabilities'), dict):
            raise NavigationError('protocol', 'initialize result has no capabilities object')
        capabilities = initialized['capabilities']
        method, capability = OPERATIONS[arguments.operation]
        if capability and (capabilities.get(capability) is None or capabilities.get(capability) is False):
            raise NavigationError('unsupported', f'server does not advertise {arguments.operation}')
        if source and capabilities.get('positionEncoding', 'utf-16') != 'utf-16':
            raise NavigationError('unsupported', 'experiment requires UTF-16 positions')
        session.send({'method': 'initialized', 'params': {}})
        initialization = time.monotonic() - started
        results, timings = [], []
        if source is None:
            results.append({'executable': str(executable), 'capabilities': capabilities,
                            'server_info': initialized.get('serverInfo')})
        else:
            session.send({'method': 'textDocument/didOpen', 'params': {'textDocument': {
                'uri': source.as_uri(), 'languageId': 'swift', 'version': 1, 'text': text}}})
            params = {'textDocument': {'uri': source.as_uri()}}
            if arguments.operation != 'symbols':
                params['position'] = position
            for _ in range(QUERY_COUNT):
                if read_source(source) != text:
                    raise NavigationError('source_changed', 'source changed during lookup; rerun the query')
                started = time.monotonic()
                results.append(session.request(method, params))
                timings.append(time.monotonic() - started)
            session.send({'method': 'textDocument/didClose', 'params': {
                'textDocument': {'uri': source.as_uri()}}})
        session.request('shutdown', None)
        session.send({'method': 'exit'})
        exit_code = session.process.wait(timeout=EXIT_TIMEOUT)
        if exit_code != 0:
            raise RuntimeError(f'server exited with status {exit_code}')
        return {'schema_version': SCHEMA_VERSION, 'operation': arguments.operation,
                'results': results, 'output_position_encoding': 'utf-16',
                'server_exit_code': exit_code,
                'seconds': {'initialize': initialization, 'queries': timings}}
    except Exception:
        session.close()
        sys.stderr.write(session.stderr.decode(errors='replace'))
        if session.is_log_truncated:
            sys.stderr.write('\n[server log truncated]\n')
        raise
    finally:
        session.close()


def main():
    """Print navigation results or server capabilities as JSON."""
    parser = JsonArguments(description=__doc__)
    parser.add_argument('--workspace', required=True)
    parser.add_argument('--file')
    parser.add_argument('--line', default=1, type=int)
    parser.add_argument('--column', default=1, type=int)
    parser.add_argument('--operation', choices=OPERATIONS, default='definition')
    parser.add_argument('--server-path', help='Explicit language server executable')
    arguments = parser.parse_args()
    try:
        answer = lookup(arguments)
    except (NavigationError, OSError, ValueError, RuntimeError, TimeoutError, subprocess.SubprocessError) as error:
        code = getattr(error, 'code', 'timeout' if isinstance(error, TimeoutError) else 'input_or_runtime')
        print(json.dumps({'schema_version': SCHEMA_VERSION, 'error': str(error), 'code': code}))
        return 1
    print(json.dumps(answer))
    return 0


if __name__ == '__main__':
    sys.exit(main())
