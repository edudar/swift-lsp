import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

SCRIPT = (Path(__file__).resolve().parents[1] / 'plugins' / 'swift-lsp'
          / 'skills' / 'swift-definition' / 'scripts' / 'definition.py')
PROCESS_DEADLINE = 60
DECLARATION_LINE = 0
CALL_LINE = 2
CALL_COLUMN = 15
SOURCE = 'func greeting() -> String { "hello" }\n\nlet message = greeting()\n'
MANIFEST = '''// swift-tools-version: 6.0
import PackageDescription
let package = Package(name: "NavigationFixture", targets: [.target(name: "Fixture")])
'''


class DefinitionTests(unittest.TestCase):
    def setUp(self):
        self.folder = tempfile.TemporaryDirectory(prefix='swift-lsp-fixture-')
        self.addCleanup(self.folder.cleanup)
        self.root = Path(self.folder.name).resolve()
        (self.root / 'Package.swift').write_text(MANIFEST)
        self.source = self.root / 'Sources' / 'Fixture' / 'Greeting.swift'
        self.source.parent.mkdir(parents=True)
        self.source.write_text(SOURCE)

    def invoke(self, line=CALL_LINE + 1, column=CALL_COLUMN + 1, operation='definition'):
        return subprocess.run(
            [sys.executable, str(SCRIPT), '--workspace', str(self.root),
             '--file', str(self.source), '--line', str(line),
             '--column', str(column), '--operation', operation],
            capture_output=True, text=True, timeout=PROCESS_DEADLINE)

    def test_resolves_call_to_declaration_twice_and_exits_server(self):
        result = self.invoke()
        self.assertEqual(result.returncode, 0, result.stderr)
        answer = json.loads(result.stdout)
        for locations in answer['results']:
            self.assertTrue(locations)
            self.assertEqual(locations[0]['uri'], self.source.as_uri())
            self.assertEqual(locations[0]['range']['start']['line'], DECLARATION_LINE)
        self.assertEqual(len(answer['results']), 2)
        self.assertEqual(answer['server_exit_code'], 0)
        self.assertEqual(self.source.read_text(), SOURCE)

    def test_converts_non_bmp_text_before_the_symbol_to_utf16(self):
        source = SOURCE.replace('let message', 'let icon = "🌊"; let message')
        self.source.write_text(source)
        call = source.splitlines()[CALL_LINE]
        result = self.invoke(column=call.index('greeting') + 1)
        self.assertEqual(result.returncode, 0, result.stderr)
        location = json.loads(result.stdout)['results'][0][0]
        self.assertEqual(location['range']['start']['line'], DECLARATION_LINE)

    def test_hover_reports_the_resolved_function_signature(self):
        result = self.invoke(operation='hover')
        self.assertEqual(result.returncode, 0, result.stderr)
        answer = json.loads(result.stdout)
        self.assertEqual(answer['operation'], 'hover')
        self.assertIn('greeting', json.dumps(answer['results'][0]['contents']))
        self.assertIn('String', json.dumps(answer['results'][0]['contents']))

    def test_symbols_returns_the_function_declaration(self):
        result = self.invoke(operation='symbols')
        self.assertEqual(result.returncode, 0, result.stderr)
        answer = json.loads(result.stdout)
        symbols = answer['results'][0]
        self.assertTrue(any(item['name'].startswith('greeting') for item in symbols))
        self.assertEqual(answer['schema_version'], 1)
        self.assertEqual(answer['output_position_encoding'], 'utf-16')

    def test_symbols_accepts_an_empty_source_file(self):
        self.source.write_text('')
        result = self.invoke(operation='symbols')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(json.loads(result.stdout)['results'], [[], []])

    def test_definition_resolves_the_selected_overload(self):
        self.source.write_text('func greeting(_ value: Int) {}\n'
                               'func greeting(_ value: String) {}\n'
                               'func use() { greeting("hello") }\n')
        result = self.invoke(column=14)
        self.assertEqual(result.returncode, 0, result.stderr)
        location = json.loads(result.stdout)['results'][0][0]
        self.assertEqual(location['range']['start']['line'], 1)

    def test_status_reports_executable_and_capabilities_without_a_source(self):
        result = subprocess.run(
            [sys.executable, '-B', str(SCRIPT), '--workspace', str(self.root),
             '--operation', 'status'], capture_output=True, text=True, timeout=PROCESS_DEADLINE)
        self.assertEqual(result.returncode, 0, result.stderr)
        answer = json.loads(result.stdout)
        self.assertTrue(Path(answer['results'][0]['executable']).is_file())
        self.assertTrue(answer['results'][0]['capabilities']['definitionProvider'])
        self.assertEqual(answer['server_exit_code'], 0)

    def test_unknown_operation_is_a_structured_usage_error(self):
        result = self.invoke(operation='write')
        self.assertEqual(result.returncode, 2)
        self.assertEqual(json.loads(result.stdout)['code'], 'input')
        self.assertEqual(self.source.read_text(), SOURCE)

    def test_rejects_position_outside_document(self):
        result = self.invoke(line=len(SOURCE.splitlines()) + 1)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('position', json.loads(result.stdout)['error'])
        self.assertNotIn('results', json.loads(result.stdout))


if __name__ == '__main__':
    unittest.main()
