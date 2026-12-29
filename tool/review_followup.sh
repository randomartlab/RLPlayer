#!/usr/bin/env bash
# From the Flutter project root after source freeze: bash tool/review_followup.sh
# --plan validates and prints the same manifest/commands without loading Flutter.
set -e
cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.."
if [[ $# == 0 ]]; then
  source tool/dev-env.sh
fi
exec python3 - "$@" <<'PY'
import argparse
from collections import Counter, defaultdict
from datetime import datetime, timezone
import hashlib
import json
import os
from pathlib import Path
import re
import shlex
import signal
import subprocess
import tempfile
import time


MANIFEST = Path('tool/review_followup.json')
BASELINE = Path('/tmp/rlplayer-final-analyze.log')
ROOT = Path.cwd()
GROUPS = ('historical_command', 'historical_prepared_only', 'added_scope')
SEVERITIES = ('error', 'warning', 'info')
FINGERPRINT_PATHS = (
    'lib', 'test', 'integration_test', 'third_party', 'assets', 'android',
    'ios', 'macos', 'linux', 'windows', 'web', 'tool', 'pubspec.yaml',
    'pubspec.lock', 'analysis_options.yaml', '.metadata',
)
LOCAL_ONLY = re.compile(
    r'(^|/)(?:\.env[^/]*|key\.properties|local\.properties|[^/]*credentials[^/]*|'
    r'[^/]*\.(?:pem|p12|jks|keystore|log))$', re.I
)
ANSI = re.compile(r'\x1b\[[0-?]*[ -/]*[@-~]')


def load_manifest():
    manifest = json.loads(MANIFEST.read_text(encoding='utf-8'))
    if set(manifest) != {*GROUPS, 'subtitle_alignment'}:
        raise ValueError('unexpected manifest keys')
    if any(not isinstance(manifest[key], list) or not manifest[key] for key in GROUPS):
        raise ValueError('expected nonempty manifest file groups')
    files = [path for key in GROUPS for path in manifest[key]]
    subtitles = manifest['subtitle_alignment']
    cases = subtitles['cases']
    if (not isinstance(cases, list) or len(cases) != 3
        or any(not isinstance(name, str) or not name.strip() or not name.isprintable() for name in cases)
        or len(set(cases)) != len(cases)):
        raise ValueError('expected three distinct nonempty subtitle case names')
    seen = set()
    missing = []
    for name in [*files, subtitles['file']]:
        if not isinstance(name, str) or not re.fullmatch(r'test/[a-z0-9_]+_test\.dart', name):
            raise ValueError('invalid test file path in manifest')
        path = Path(name)
        actual = path.resolve()
        if ROOT not in actual.parents or actual in seen:
            raise ValueError(f'duplicate or out-of-project test file: {name}')
        seen.add(actual)
        if not path.is_file():
            missing.append(name)
    return manifest, files, subtitles, missing


def print_command(argv):
    return ' '.join(shlex.quote(value) for value in argv)


def fingerprint():
    def git(*args):
        return subprocess.check_output(['git', *args], stderr=subprocess.DEVNULL)

    head = git('rev-parse', 'HEAD').decode('ascii').strip()
    paths = set(git('ls-files', '-z', '--cached', '--others', '--exclude-standard', '--',
                    *FINGERPRINT_PATHS).split(b'\0')) - {b''}
    digest = hashlib.sha256()
    count = 0
    # Use the live bytes, not the index. Include deleted tracked inputs and modes.
    for name in sorted(paths):
        decoded = os.fsdecode(name)
        if LOCAL_ONLY.search(decoded):
            continue
        path = Path(decoded)
        if path.is_symlink():
            mode, content = b'link', os.fsencode(os.readlink(path))
        elif path.is_file():
            mode = b'exec' if path.stat().st_mode & 0o111 else b'file'
            content = path.read_bytes()
        elif not path.exists():
            mode, content = b'missing', b''
        else:
            raise ValueError('unexpected non-file in fingerprint inputs')
        digest.update(name + b'\0' + mode + b'\0' + hashlib.sha256(content).digest())
        count += 1
    return {'head': head, 'inputs_sha256': digest.hexdigest(), 'input_paths': count,
            'scope': FINGERPRINT_PATHS}


def read_command(argv, output, timeout, env=None):
    start = time.monotonic()
    timed_out = False
    try:
        child = subprocess.Popen(argv, stdout=output, stderr=subprocess.STDOUT,
                                 start_new_session=True, env=env)
    except OSError:
        return {'exit_code': None, 'launch_failed': True, 'seconds': 0}
    try:
        child.wait(timeout=timeout)
    except (subprocess.TimeoutExpired, KeyboardInterrupt) as exc:
        timed_out = isinstance(exc, subprocess.TimeoutExpired)
        os.killpg(child.pid, signal.SIGKILL)
        child.wait()
        if not timed_out:
            raise
    output.seek(0)
    return {'exit_code': child.returncode if child.returncode >= 0 else 128 - child.returncode,
            'signal': -child.returncode if child.returncode < 0 else None, 'timed_out': timed_out,
            'seconds': round(time.monotonic() - start, 3)}


def flutter_version(output):
    # Never copy the SDK repository URL, install path, or unstructured output.
    text = output.read().decode('utf-8', errors='replace')
    fields = {}
    for match in re.finditer(r'(?m)^\{', text):
        try:
            obj, _ = json.JSONDecoder().raw_decode(text, match.start())
        except ValueError:
            continue
        for key in ('frameworkVersion', 'frameworkRevision', 'engineRevision', 'dartSdkVersion'):
            value = obj.get(key)
            if isinstance(value, str) and re.fullmatch(r'[a-zA-Z0-9][a-zA-Z0-9.+_-]{0,79}', value):
                fields[key] = value
        if fields:
            break
    return fields


def test_counts(output, files, exact_name):
    outcomes = {'success': 'passed', 'failure': 'failed', 'error': 'failed'}
    counts = {path: dict(passed=0, failed=0, skipped=0) for path in files}
    suites, tests, finished = {}, {}, set()
    done = None
    valid = True
    for line in output:
        if not line.lstrip().startswith(b'{'):
            continue
        try:
            event = json.loads(line)
        except ValueError:
            valid = False
            continue
        kind = event.get('type')
        if kind == 'suite':
            suite = event['suite']
            path = suite.get('path')
            if isinstance(path, str):
                suites[suite['id']] = os.path.relpath(path, ROOT)
        elif kind == 'testStart':
            item = event['test']
            tests[item['id']] = (item['suiteID'], item['name'])
        elif kind == 'testDone' and not event['hidden']:
            test_id = event['testID']
            suite_id, name = tests.get(test_id, (None, None))
            path = suites.get(suite_id)
            result = 'skipped' if event['skipped'] else outcomes.get(event['result'])
            if path not in counts or result is None or test_id in finished or (
                exact_name is not None and name != exact_name
            ):
                valid = False
                continue
            finished.add(test_id)
            counts[path][result] += 1
        elif kind == 'done':
            if done is not None:
                valid = False
            done = event['success']
    total = {key: sum(row[key] for row in counts.values()) for key in ('passed', 'failed', 'skipped')}
    covered = all(sum(row.values()) for row in counts.values())
    ok = valid and done is True and covered and total['failed'] == 0 and total['passed'] > 0
    if exact_name is not None:
        ok = ok and total == dict(passed=1, failed=0, skipped=0)
    return dict(counts=total, counts_by_file=counts, reporter_done=done,
                counts_complete=valid and isinstance(done, bool), result_ok=ok)


def analyzer_diagnostics(output, copied_root=None):
    diagnostic = re.compile(r'\s*(info|warning|error)\s+•\s+(.*?)\s+•\s+(.+):(\d+):(\d+)\s+•\s+([a-zA-Z0-9_]+)\s*')
    records = defaultdict(list)
    totals = []
    for line in output:
        line = ANSI.sub('', line.decode('utf-8', errors='replace')).strip()
        issue = diagnostic.fullmatch(line)
        if issue:
            severity, message, path, row, col, code = issue.groups()
            if os.path.isabs(path):
                for base in filter(None, (str(ROOT), copied_root)):
                    if path.startswith(base + os.sep):
                        path = path[len(base) + 1:]
                        break
            if not re.fullmatch(r'(?:[a-zA-Z0-9_-]+/)*[a-zA-Z0-9_.-]+\.(?:dart|ya?ml)', path):
                path = 'path-sha256:' + hashlib.sha256(path.encode()).hexdigest()
            message_id = hashlib.sha256(' '.join(message.split()).encode()).hexdigest()
            records[severity, path, code, message_id].append((int(row), int(col)))
        elif line.startswith('No issues found!'):
            totals.append(0)
        else:
            summary = re.match(r'(\d+) issues? found\.', line)
            if summary:
                totals.append(int(summary[1]))
    counts = Counter({severity: 0 for severity in SEVERITIES})
    for key, locations in records.items():
        counts[key[0]] += len(locations)
    return records, dict(counts), totals == [sum(counts.values())]


def diagnostic_diff(old, new):
    diff = dict(unchanged=[], shifted=[], added=[], removed=[])
    for key in sorted(old.keys() | new.keys()):
        info = dict(zip(('severity', 'file', 'code', 'message_sha256'), key))
        before, after = Counter(old.get(key, [])), Counter(new.get(key, []))
        for location in sorted((before & after).elements()):
            diff['unchanged'].append(dict(info, location=location))
        before, after = sorted((before - after).elements()), sorted((after - before).elements())
        # Only pair identical diagnostic identities; keep multiplicities and both locations.
        paired = min(len(before), len(after))
        for index in range(paired):
            diff['shifted'].append(dict(info, before=before[index], after=after[index]))
        diff['removed'].extend(dict(info, location=loc) for loc in before[paired:])
        diff['added'].extend(dict(info, location=loc) for loc in after[paired:])
    return diff


def save_json(path, value):
    path.write_text(json.dumps(value, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')


def main():
    parser = argparse.ArgumentParser(description='Run the scoped 018 gate after source freeze.')
    parser.add_argument('--plan', action='store_true', help='print and validate scope without Flutter')
    args = parser.parse_args()
    try:
        manifest, files, subtitles, missing = load_manifest()
    except (ValueError, OSError, KeyError, TypeError) as exc:
        parser.error(f'{MANIFEST}: {exc}')
    test = ['flutter', 'test', '--no-pub', '--reporter=json', '--concurrency=1']
    batch = [('crosspage', test + files, files, None, 3600)]
    for index, name in enumerate(subtitles['cases'], 1):
        # Escape only Dart RegExp metacharacters, not spaces, punctuation, etc.
        pattern = '^' + re.sub(r'([\\.^$|?*+()\[\]{}])', r'\\\1', name) + '$'
        batch.append((f'subtitle_{index}', test + [subtitles['file'], '--name', pattern],
                      [subtitles['file']], name, 600))
    version = ['flutter', '--version', '--machine']
    analyze = ['bash', 'tool/analyze.sh', '--no-fatal-infos', '--no-pub']
    analyze_display = "TMPDIR=\"$(mktemp -d /tmp/kiko-review-analyze.XXXXXXXX)\" " + print_command(analyze)
    scope = dict(crosspage_files=len(files), subtitle_files=1, unique_test_files=len(files) + 1,
                 subtitle_cases=len(subtitles['cases']), groups={key: len(manifest[key]) for key in GROUPS})
    print(f"Cross-page scope: {scope['crosspage_files']} files "
          f"({', '.join(f'{key}={value}' for key, value in scope['groups'].items())}); "
          f"{scope['subtitle_cases']} exact cases in 1 separate file; "
          f"{scope['unique_test_files']} distinct test files total.", flush=True)
    commands = {'flutter_version': print_command(version),
                **{key: print_command(argv) for key, argv, _, _, _ in batch},
                'analyze': analyze_display}
    print('source tool/dev-env.sh', flush=True)
    for key, command in commands.items():
        print(f'{key}: {command}', flush=True)
    if missing:
        parser.exit(2, 'Missing required test file(s): ' + ', '.join(missing) + '\n')
    if args.plan:
        return 0

    before = fingerprint()
    base = ROOT / 'build' / 'review-followup'
    base.mkdir(parents=True, exist_ok=True)
    report_dir = Path(tempfile.mkdtemp(prefix='run-', dir=base))
    print(f'Sanitized reports: {report_dir.relative_to(ROOT)}', flush=True)
    report = dict(schema_version=1, started_utc=datetime.now(timezone.utc).isoformat(),
                  manifest=str(MANIFEST), scope=scope, selection=manifest, commands=commands,
                  worktree_before=before, tests={})
    with tempfile.TemporaryFile() as output:
        result = read_command(version, output, 120)
        report['flutter'] = dict(result, version=flutter_version(output))
    for key, argv, paths, name, timeout in batch:
        with tempfile.TemporaryFile() as output:
            result = read_command(argv, output, timeout)
            report['tests'][key] = dict(result, **test_counts(output, paths, name))
        item = report['tests'][key]
        print(f"{key}: exit={item['exit_code']}; {item['counts']}; "
              f"complete={item['counts_complete']}", flush=True)
    with tempfile.TemporaryDirectory(prefix='kiko-review-analyze.', dir='/tmp') as tmp:
        with tempfile.TemporaryFile() as output:
            result = read_command(analyze, output, 600, dict(os.environ, TMPDIR=tmp))
            new, counts, complete = analyzer_diagnostics(output, tmp + '/kiko_analyze')
    comparison = 'missing'
    baseline_counts = None
    diff = None
    try:
        with BASELINE.open('rb') as output:
            old, baseline_counts, baseline_complete = analyzer_diagnostics(output, '/tmp/kiko_analyze')
        if baseline_complete and complete:
            comparison, diff = 'compared', diagnostic_diff(old, new)
        else:
            comparison = 'incomplete'
    except FileNotFoundError:
        pass
    except OSError:
        comparison = 'unreadable'
    report['analyze'] = dict(result, counts=counts, counts_complete=complete,
                             baseline=str(BASELINE), baseline_counts=baseline_counts,
                             comparison=comparison,
                             diff_counts=None if diff is None else {k: len(v) for k, v in diff.items()})
    print(f"analyze: exit={result['exit_code']}; {counts}; baseline={comparison}; "
          f"diff={report['analyze']['diff_counts']}", flush=True)
    report['worktree_after'] = fingerprint()
    report['worktree_unchanged'] = before == report['worktree_after']
    report['gate_passed'] = (
        report['worktree_unchanged'] and report['flutter']['exit_code'] == 0
        and bool(report['flutter']['version'].get('frameworkVersion'))
        and all(step['exit_code'] == 0 and step['result_ok'] for step in report['tests'].values())
        and result['exit_code'] == 0 and complete and not (counts['error'] or counts['warning'])
        and (comparison == 'missing' or comparison == 'compared'
             and not diff['added'])
    )
    # Keep current diagnostics inspectable even if historical comparison is unavailable.
    save_json(report_dir / 'analyzer-diff.json', dict(
        status=comparison, diff=diff,
        current=None if diff is not None else diagnostic_diff({}, new)['added'],
    ))
    save_json(report_dir / 'summary.json', report)
    print('Gate: ' + ('PASS' if report['gate_passed'] else 'FAIL'), flush=True)
    return 0 if report['gate_passed'] else 1


if __name__ == '__main__':
    raise SystemExit(main())
PY
