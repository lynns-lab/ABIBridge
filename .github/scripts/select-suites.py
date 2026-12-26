"""Select platform checks and mutation tests from the targets they cover."""
import json
import subprocess
import sys


def mutation_jobs(profile, *revisions):
    command = (['diff', '--no-renames', '--no-ext-diff', '--diff-filter=AMT', '--name-only', *revisions]
               if revisions else ['ls-files'])
    paths = subprocess.check_output(['git', *command, '-z', '--', 'Sources/*.swift'])
    sources = paths.decode('utf-8', 'surrogateescape').split('\0')[:-1]
    jobs = []
    for name, directories in (
        ('runtime', ('Sources/ABIBridgeRuntime/',)),
        ('api', ('Sources/ABIBridge/', 'Sources/ABIBridgeRuntime/')),
        ('swiftui', ('Sources/ABIBridgeSwiftUI/',)),
    ):
        if profile and name != profile:
            continue
        files = [path for path in sources if path.startswith(directories)]
        if files:
            jobs.append({'profile': name, 'files': files})
    return jobs


def platform_jobs(base, head):
    # The PR checkout is the merge commit and its parents. Include both sides
    # of a rename so moving a file out of a target still tests that target.
    paths = subprocess.run(
        ['git', 'diff', '--no-renames', '--no-ext-diff', '--name-only', '-z', base, head, '--'],
        stdout=subprocess.PIPE,
    )
    if paths.returncode:
        return True, True

    devices = simulator = False
    for path in paths.stdout.decode('utf-8', 'surrogateescape').split('\0')[:-1]:
        if path in {'.swift-format', '.gitignore', 'LICENSE'} or path.endswith('.md'):
            continue
        if path.startswith(('Docs/', 'Sources/ABIBridge/ABIBridge.docc/',
                            'Sources/ABIBridgeSwiftUI/ABIBridgeSwiftUI.docc/')):
            continue
        # Only macOS jobs use these inputs.
        if path in ('scripts/test-native-consumer.sh', 'scripts/build-documentation.sh',
                    '.github/workflows/documentation.yml', '.github/workflows/mutations.yml',
                    'xcmutate.yml'):
            continue
        if path.endswith('.swift') and path.startswith((
            'Tests/ABIBridgeTests/', 'Tests/ABIBridgeLocalTests/', 'Tests/NativeConsumer/Sources/',
            'Tools/RuntimeBenchmarks/Sources/',
        )):
            continue
        # The Simulator runs the ABIBridgeRuntime scheme. Neither test target
        # in that scheme links the public ABIBridge or ABIBridgeSwiftUI module.
        if path.endswith('.swift') and path.startswith(('Sources/ABIBridge/', 'Sources/ABIBridgeSwiftUI/')):
            devices = True
        elif path.endswith('.swift') and path.startswith(('Tests/ABIBridgeCoreTests/', 'Tests/ABIBridgeRuntimeTests/')):
            simulator = True
        else:
            # Core, Runtime, shared fixtures, package, shared CI and unknown paths.
            return True, True
    return devices, simulator


if __name__ == '__main__':
    if sys.argv[1] == '--mutations':
        print('matrix=' + json.dumps(mutation_jobs(*sys.argv[2:])))
    else:
        devices, simulator = platform_jobs(*sys.argv[1:])
        print('devices=' + str(devices).lower())
        print('simulator=' + str(simulator).lower())
