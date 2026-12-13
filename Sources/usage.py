"""Collect quota snapshots without importing provider credentials."""
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime
import json
import os
from pathlib import Path
import select
import re
import shlex
import signal
import subprocess
import tempfile
import time

HOME_DIR = Path.home()
SUPPORT_DIR = HOME_DIR / 'Library/Application Support'
CODEX_APP = Path('/Applications/ChatGPT.app/Contents/Resources/codex-cli')
CODEX_LAUNCHER = Path('/Applications/ChatGPT 2.app/Contents/MacOS/Codex2')
AGY = HOME_DIR / '.local/bin/agy'
MAX_RESPONSE = 1024 * 1024

def bounded_json(path, size=4 * MAX_RESPONSE):
    with path.open('rb') as stream:
        data = stream.read(size + 1)
    if len(data) > size:
        raise ValueError('Oversized input')
    return json.loads(data)

def numeric(value, minimum, maximum):
    if type(value) in (int, float) and minimum <= value <= maximum:
        return value
    return None

def reset_timestamp(value):
    if isinstance(value, str):
        try:
            date = datetime.fromisoformat(value.replace('Z', '+00:00'))
            value = date.timestamp() if date.tzinfo else None
        except (ValueError, OverflowError):
            return None
    return numeric(value, 1_000_000_000, 32_503_680_000)

def quota(title, percent=None, reset=None, amount=None, limit=None, unit=None):
    return dict(title=title, percent=percent, reset=reset, amount=amount, limit=limit, unit=unit)

def reading(windows, observed=None, source=None):
    if not windows:
        return dict(status='no_data')
    return dict(status='ok', windows=windows, observed=observed or time.time(), source=source)

def account_identity(email, name=''):
    if not isinstance(email, str) or not re.fullmatch(r'[^\s@]+@[^\s@]+\.[^\s@]+', email.strip()):
        return None
    return {'email': email.strip(), 'name': name.strip() if isinstance(name, str) else ''}

def profile_json(path):
    try:
        value = bounded_json(path)
        return value if isinstance(value, dict) else {}
    except (OSError, ValueError, TypeError):
        return {}

def claude_identity(config_path, organization):
    account = profile_json(config_path).get('oauthAccount')
    if not isinstance(account, dict) or not organization or account.get('organizationUuid') != organization:
        return None
    return account_identity(account.get('emailAddress'), account.get('displayName'))

def claude(folder, config_path):
    try:
        samples = bounded_json(folder / 'plan-usage-history.json')['samples']
        row = max((item for item in samples if isinstance(item, dict)
                   and numeric(item.get('t'), 1_000_000_000_000, time.time() * 1000 + 300_000)),
                  key=lambda item: item['t'], default=None)
        if row is None or not isinstance(row.get('u'), dict):
            return dict(status='claude_cache')
        windows = []
        for field, name in [('fh', '5시간'), ('sd', '주간')]:
            used = numeric(row['u'].get(field), 0, 100)
            if used is not None:
                windows.append(quota(name, 100 - used))
        result = reading(windows, row['t'] / 1000, 'Claude Desktop')
        return dict(result, identity=claude_identity(config_path, row.get('org')))
    except (OSError, ValueError, KeyError, TypeError):
        return dict(status='claude_cache')

def second_codex_home():
    with CODEX_LAUNCHER.open(encoding='utf-8') as stream:
        command = stream.read(16_384)
    for part in shlex.split(command, comments=True):
        if part.startswith('CODEX_HOME='):
            target = Path(part.partition('=')[2]).expanduser()
            if target.is_absolute() and target.resolve() != (HOME_DIR / '.codex').resolve():
                return target
    return None

def terminate(process):
    try:
        os.killpg(process.pid, signal.SIGTERM)
    except ProcessLookupError:
        return
    try:
        process.wait(timeout=0.8)
    except subprocess.TimeoutExpired:
        try:
            os.killpg(process.pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
        process.wait()

def run_local(args, environment, cwd, limit):
    with subprocess.Popen(args, env=environment, cwd=cwd, stdin=subprocess.DEVNULL,
                          stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                          start_new_session=True) as process:
        try:
            out, diagnostics = process.communicate(timeout=limit)
        except subprocess.TimeoutExpired:
            terminate(process)
            raise
        if len(out) > MAX_RESPONSE:
            raise ValueError('Oversized response')
        return process.returncode, out, diagnostics

def codex_rpc(exe, profile, cwd):
    # The CLI retains its own login and performs the network request itself.
    env = dict(os.environ, CODEX_HOME=str(profile))
    env.pop('OPENAI_API_KEY', None)
    env.pop('CODEX_API_KEY', None)
    messages = [
        {'id': 0, 'method': 'initialize', 'params': {
            'clientInfo': {'name': 'desktop_quota_widget', 'title': 'Desktop Quota Widget', 'version': '1.0'}}},
        {'method': 'initialized', 'params': {}},
        {'id': 1, 'method': 'account/rateLimits/read'},
        {'id': 2, 'method': 'account/read', 'params': {'refreshToken': False}},
    ]
    with subprocess.Popen([exe, 'app-server', '--listen', 'stdio://'], env=env, cwd=cwd,
                          stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                          start_new_session=True) as process:
        def send(message):
            process.stdin.write(json.dumps(message).encode() + b'\n')
            process.stdin.flush()

        try:
            send(messages[0])
            pending = b''
            responses = {}
            deadline = time.monotonic() + 18
            total = 0
            while time.monotonic() < deadline:
                readable, _, _ = select.select([process.stdout], [], [], max(0, deadline - time.monotonic()))
                if not readable:
                    break
                chunk = os.read(process.stdout.fileno(), 8192)
                total += len(chunk)
                if not chunk or total > MAX_RESPONSE:
                    break
                pending += chunk
                while b'\n' in pending:
                    line, pending = pending.split(b'\n', 1)
                    try:
                        reply = json.loads(line)
                    except ValueError:
                        continue
                    if not isinstance(reply, dict):
                        continue
                    if reply.get('id') == 0 and reply.get('result') is not None:
                        send(messages[1])
                        send(messages[2])
                        send(messages[3])
                    elif reply.get('id') in (1, 2):
                        responses[reply['id']] = reply.get('result')
                        if len(responses) == 2:
                            return responses
                    elif reply.get('id') == 0 and reply.get('error'):
                        break
            return responses
        finally:
            terminate(process)

def duration_name(minutes):
    if not numeric(minutes, 1, 365 * 24 * 60):
        return '한도'
    if minutes == 10080:
        return '주간'
    if minutes % 1440 == 0:
        return f'{minutes // 1440:g}일'
    if minutes % 60 == 0:
        return f'{minutes // 60:g}시간'
    return f'{minutes:g}분'

def codex_windows(result):
    if not isinstance(result, dict):
        return []
    all_limits = result.get('rateLimitsByLimitId')
    if not isinstance(all_limits, dict) or not all_limits:
        all_limits = {'codex': result.get('rateLimits')}
    if all_limits.get('codex') is None and isinstance(result.get('rateLimits'), dict):
        base = result['rateLimits']
        group_id = base.get('limitId') or 'codex'
        if group_id not in all_limits:
            all_limits = {group_id: base, **all_limits}
    windows = []
    for group_id, group in sorted(all_limits.items(), key=lambda pair: pair[0] != 'codex'):
        if not isinstance(group, dict):
            continue
        for key in ('primary', 'secondary'):
            item = group.get(key)
            if not isinstance(item, dict):
                continue
            used = numeric(item.get('usedPercent'), 0, 100)
            reset = reset_timestamp(item.get('resetsAt'))
            if used is None and not reset:
                continue
            duration = duration_name(item.get('windowDurationMins'))
            title = duration if group_id == 'codex' else f'{group.get("limitName") or group_id} · {duration}'
            windows.append(quota(title, 100 - used if used is not None else None, reset))
    return windows

def codex(number, cwd):
    try:
        profile = HOME_DIR / '.codex' if number == 1 else second_codex_home()
        if not profile or not profile.is_dir():
            return dict(status='codex_profile')
        exe = CODEX_APP / 'CodexCLI.app/Contents/MacOS/codex'
        if not exe.is_file():
            exe = CODEX_APP / 'bin/codex'
        if not exe.is_file():
            return dict(status='codex_install')
        responses = codex_rpc(exe, profile, cwd)
        windows = codex_windows(responses.get(1))
        account = (responses.get(2) or {}).get('account')
        identity = (account_identity(account.get('email'), account.get('name'))
                    if isinstance(account, dict) and account.get('type') == 'chatgpt' else None)
        result = reading(windows, source='Codex') if windows else dict(status='codex_offline')
        return dict(result, identity=identity)
    except (OSError, ValueError, subprocess.SubprocessError):
        return dict(status='codex_offline')

def agy_windows(report):
    if not isinstance(report, dict) or str(report.get('status', 'SUCCESS')).upper() != 'SUCCESS':
        return []
    if report.get('num_turns', 0) != 0:
        return []
    command = report.get('command')
    if command is not None:
        if not isinstance(command, dict) or command.get('name') != 'usage':
            return []
        report = command.get('data')
    groups = report.get('groups') if isinstance(report, dict) else None
    if not isinstance(groups, list):
        return []
    windows = []
    for group in groups:
        if not isinstance(group, dict) or not isinstance(group.get('buckets'), list):
            continue
        name = group.get('name') or group.get('displayName') or '모델'
        for item in group['buckets']:
            if not isinstance(item, dict):
                continue
            window = str(item.get('window') or '')
            label = {'5h': '5시간', 'weekly': '주간'}.get(window, item.get('name') or '한도')
            reset = reset_timestamp(item.get('reset_time', item.get('resetTime')))
            fraction = numeric(item.get('remaining_fraction', item.get('remainingFraction')), 0, 1)
            amount = numeric(item.get('remaining_amount', item.get('remainingAmount')), 0, 1e18)
            limit = numeric(item.get('max_amount', item.get('maxAmount', item.get('limit'))), 1, 1e18)
            if item.get('disabled') is True:
                fraction, amount = None, None
            if fraction is None and amount is not None and limit is not None and amount <= limit:
                fraction = amount / limit
            if fraction is not None or amount is not None or reset:
                windows.append(quota(f'{name} · {label}', None if fraction is None else fraction * 100,
                                     reset, amount, limit))
    return windows

def antigravity(number, cwd):
    desktop = SUPPORT_DIR / 'Antigravity' if number == 1 else HOME_DIR / 'AntigravityProfiles' / str(number) / 'data'
    profile = profile_json(desktop / 'app_storage.json')
    identity = account_identity(profile.get('agy.onboarding.lastLoginUsername'))
    return dict(antigravity_reading(number, cwd), identity=identity)

def antigravity_reading(number, cwd):
    if not AGY.is_file():
        return dict(status='agy_install')
    env = dict(os.environ, AGY_CLI_DISABLE_AUTO_UPDATE='1', BROWSER='/usr/bin/false')
    for key in ('GEMINI_API_KEY', 'GOOGLE_API_KEY'):
        env.pop(key, None)
    if number > 1:
        profile = HOME_DIR / 'AntigravityProfiles' / str(number)
        if not profile.is_dir():
            return dict(status='agy_profile')
        env.update(HOME=str(profile), AGY_CLI_FORCE_FILE_TOKEN_STORAGE='1')
    try:
        status, output, diagnostics = run_local([AGY, 'login', '--status'], env, cwd, 12)
        if status != 0:
            return dict(status=agy_failure(output + diagnostics, checking_login=True))
        status, data, diagnostics = run_local([AGY, 'usage', '--json'], env, cwd, 30)
        if status != 0:
            return dict(status=agy_failure(data + diagnostics))
        windows = agy_windows(json.loads(data))
        return reading(windows, source='Antigravity CLI') if windows else dict(status='agy_no_quota')
    except subprocess.TimeoutExpired:
        return dict(status='agy_timeout')
    except (OSError, ValueError, subprocess.SubprocessError):
        return dict(status='agy_offline')

def agy_failure(diagnostics, checking_login=False):
    message = diagnostics.lower()
    if any(term in message for term in (
        b'no such host', b'network is unreachable', b'connection refused',
        b'could not verify saved credentials', b'tls handshake',
    )):
        return 'agy_connection'
    if any(term in message for term in (b'operation not permitted', b'permission denied')):
        return 'agy_permission'
    if any(term in message for term in (
        b'not signed in', b'not logged in', b'please sign in', b'authentication required',
        b'no saved credentials', b'invalid_grant',
    )):
        return 'agy_login'
    return 'agy_status' if checking_login else 'agy_offline'

def main():
    with tempfile.TemporaryDirectory(prefix='desktop-quota-') as cwd, ThreadPoolExecutor(max_workers=8) as pool:
        jobs = {
            'codex1': pool.submit(codex, 1, cwd),
            'codex2': pool.submit(codex, 2, cwd),
            'claude1': pool.submit(claude, SUPPORT_DIR / 'Claude', HOME_DIR / '.claude.json'),
            'claude2': pool.submit(claude, SUPPORT_DIR / 'Claude 2/Desktop', SUPPORT_DIR / 'Claude 2/Code/.claude.json'),
            **{f'agy{n}': pool.submit(antigravity, n, cwd) for n in range(1, 5)},
        }
        results = {}
        for key, future in jobs.items():
            try:
                results[key] = future.result()
            except Exception:
                results[key] = dict(status='collector_error')
    print(json.dumps(results, ensure_ascii=False, allow_nan=False))

if __name__ == '__main__':
    main()
