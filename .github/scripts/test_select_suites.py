"""Exercise coverage selection with real Git trees, including deleted paths."""
import io
import json
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch
import zipfile

import idle_mutations


class PlatformCoverageTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.repo = Path(directory.name)
        self.git('init', '-q')

    def git(self, *args):
        return subprocess.check_output(['git', *args], cwd=self.repo, text=True).strip()

    def tree(self, files):
        self.git('read-tree', '--empty')
        for name, data in files.items():
            path = self.repo / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(data)
            self.git('add', '--', name)
        return self.git('write-tree')

    def coverage(self, *args):
        return subprocess.run(
            ['python3', str(Path(__file__).with_name('select-suites.py').resolve()), *args],
            cwd=self.repo, capture_output=True, text=True, check=True,
        ).stdout.strip()

    def mutations(self, profile, *revisions):
        output = self.coverage('--mutations', profile, *revisions)
        return json.loads(output.removeprefix('matrix='))

    def test_mutations_select_only_changed_sources_linked_by_each_scheme(self):
        runtime = 'Sources/ABIBridgeRuntime/Lookup/Name With Spaces.swift'
        api = 'Sources/ABIBridge/API.swift'
        view = 'Sources/ABIBridgeSwiftUI/View.swift'
        base = self.tree({view: 'view', 'Sources/ABIBridge/Deleted.swift': 'old'})
        head = self.tree({view: 'view', api: 'api', runtime: 'runtime', 'Tests/Test.swift': 'test'})
        self.assertEqual(self.mutations('', base, head), [
            {'profile': 'runtime', 'files': [runtime]},
            {'profile': 'api', 'files': [api, runtime]},
        ])
        self.assertEqual(self.mutations('', head, head), [])
        self.assertEqual(self.mutations('swiftui'), [{'profile': 'swiftui', 'files': [view]}])
        self.assertEqual([job['profile'] for job in self.mutations('')], ['runtime', 'api', 'swiftui'])

    def test_docs_and_host_tests_only_use_macos(self):
        base = self.tree({'README.md': 'guide'})
        for path in ('Tests/ABIBridgeTests/LookupTests.swift', 'scripts/test-native-consumer.sh',
                     'scripts/build-documentation.sh', '.github/workflows/documentation.yml',
                     '.github/workflows/mutations.yml', 'xcmutate.yml'):
            with self.subTest(path=path):
                head = self.tree({path: 'test'})
                self.assertEqual(self.coverage(base, head), 'devices=false\nsimulator=false')

    def test_public_modules_need_device_builds_even_without_import_changes(self):
        for path in ('Sources/ABIBridge/ABIRuntime.swift', 'Sources/ABIBridgeSwiftUI/NativeSwiftView.swift'):
            with self.subTest(path=path):
                source = 'import Foundation\n'
                base = self.tree({path: source})
                head = self.tree({path: source + 'func example() { _ = Process() }\n'})
                self.assertEqual(self.coverage(base, head), 'devices=true\nsimulator=false')

    def test_runtime_tests_need_the_simulator_and_combine_with_public_module_changes(self):
        files = {'Tests/ABIBridgeRuntimeTests/RuntimeCallTests.swift': 'test'}
        base = self.tree({})
        self.assertEqual(self.coverage(base, self.tree(files)), 'devices=false\nsimulator=true')
        files['Sources/ABIBridge/NativeSwiftType.swift'] = 'changed'
        self.assertEqual(self.coverage(base, self.tree(files)), 'devices=true\nsimulator=true')

    def test_moving_assembly_to_docs_still_needs_all_jobs(self):
        base = self.tree({'Sources/ABIBridgeCore/SwiftCall.S': 'content'})
        head = self.tree({'Docs/moved.md': 'content'})
        self.assertEqual(self.coverage(base, head), 'devices=true\nsimulator=true')

    def test_shared_and_unknown_paths_alongside_docs_need_all_jobs(self):
        base = self.tree({})
        for path in ('Sources/ABIBridgeRuntime/RuntimeSwiftModuleEvidence.swift', 'Package.resolved',
                     'Tests/ManagedSwiftFixtures/Values.swift', '.github/workflows/ci.yml', 'NewSource.swift'):
            with self.subTest(path=path):
                head = self.tree({'README.md': 'guide', path: 'new'})
                self.assertEqual(self.coverage(base, head), 'devices=true\nsimulator=true')

    def test_missing_base_needs_all_jobs(self):
        self.assertEqual(self.coverage('missing', self.tree({})), 'devices=true\nsimulator=true')


class IdleMutationTests(unittest.TestCase):
    def test_only_the_previous_automatic_run_for_this_profile_advances_the_rotation(self):
        report = {'shard': {'index': 256, 'count': 256}, 'pendingKeys': []}
        archive = io.BytesIO()
        with zipfile.ZipFile(archive, 'w') as bundle:
            bundle.writestr('mutation.json', json.dumps(report))
        runs = [dict(id=i, run_attempt=2, event='workflow_dispatch', display_title=name, head_repository={'id': 42})
                for i, name in [(4, 'Idle mutations (api)'), (3, 'Idle mutations (runtime)'),
                                (2, 'Swift mutation testing'), (1, 'Idle mutations (api)')]]
        with patch.object(idle_mutations, 'download', side_effect=[
                json.dumps({'workflow_runs': runs}),
                json.dumps({'jobs': [dict(name='Mutation report (api)', conclusion='success', run_attempt=1),
                                     dict(name='Mutation report (runtime)', conclusion='success', run_attempt=2)]}),
                json.dumps({'artifacts': [{'id': 7, 'expired': False}]}),
                archive.getvalue()]) as download:
            previous = idle_mutations.previous_report('api', 'main', 4, 42)
        self.assertNotIn('status=', download.call_args_list[0].args[0])
        self.assertEqual(download.call_args_list[2].args, ('runs/1/artifacts?name=mutations-api-1',))
        self.assertEqual(idle_mutations.selection(previous, []), ['--shard', '1/256'])

    def test_late_start_does_not_repeat_a_newer_successful_run(self):
        run = dict(id=102, event='workflow_dispatch', display_title='Idle mutations (api)', head_repository={'id': 42})
        job = dict(name='Mutation report (api)', conclusion='success', run_attempt=1)
        with tempfile.TemporaryDirectory() as directory:
            output = Path(directory) / 'output'
            with patch.dict('os.environ', GITHUB_OUTPUT=str(output)), patch.object(
                    idle_mutations, 'download', side_effect=[json.dumps({'workflow_runs': [run]}),
                                                            json.dumps({'jobs': [job]})]):
                with self.assertRaises(SystemExit) as exit:
                    idle_mutations.previous_report('api', 'main', 101, 42)
            self.assertEqual(exit.exception.code, 0)
            self.assertEqual(output.read_text(), 'superseded=true\n')

    def test_continue_only_pending_keys_that_still_exist(self):
        report = {'shard': {'index': 78, 'count': 256}, 'pendingKeys': ['removed', 'pending']}
        listing = {'files': [{'mutants': [{'key': 'done'}, {'key': 'pending'}]}]}
        with patch.object(subprocess, 'check_output', return_value=json.dumps(listing)):
            self.assertEqual(idle_mutations.selection(report, ['File.swift']),
                             ['--shard', '78/256', '--only', 'pending'])
            report['pendingKeys'] = ['removed']
            self.assertEqual(idle_mutations.selection(report, ['File.swift']), ['--shard', '79/256'])


if __name__ == '__main__':
    unittest.main()
