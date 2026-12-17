"""Collect quota snapshots without importing provider credentials."""
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timedelta
import json
import os
import pwd
from pathlib import Path
import select
import re
import shlex
import signal
import subprocess
import sys
import tempfile
import time
from zoneinfo import ZoneInfo, ZoneInfoNotFoundError

HOME_DIR = Path.home()
SUPPORT_DIR = HOME_DIR / 'Library/Application Support'
WIDGET_DIR = SUPPORT_DIR / 'AI Usage Widget'
CODEX_APP = Path('/Applications/ChatGPT.app/Contents/Resources/codex-cli')
CODEX_LAUNCHER = Path('/Applications/ChatGPT 2.app/Contents/MacOS/Codex2')
AGY = HOME_DIR / '.local/bin/agy'
CLAUDE = HOME_DIR / '.local/bin/claude'
MAX_RESPONSE = 1024 * 1024
COLLECTION_TIMEOUT = 75  # seconds, including all provider calls and local reads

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

def claude_desktop_account(folder):
    metadata = profile_json(folder / 'config.json')
    return metadata.get('lastActiveOrgUuid'), metadata.get('lastKnownAccountUuid')

def claude_identity(config_path, organization, account_id=None):
    account = profile_json(config_path).get('oauthAccount')
    if not isinstance(account, dict) or not organization or account.get('organizationUuid') != organization:
        return None
    if account_id and account.get('accountUuid') != account_id:
        return None
    return account_identity(account.get('emailAddress'), account.get('displayName'))

CLAUDE_MONTHS = {name: index for index, name in enumerate(
    ('Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'), 1)}
CLAUDE_LINE = re.compile(r'^Current (session|week \(all models\)):\s*(?:(\d{1,3})% used)?\s*(?:·\s*resets (.+?))?\s*$', re.M)
CLAUDE_RESET = re.compile(r'(?:(\w{3}) (\d{1,2})(?:, (\d{4}))? at )?(\d{1,2})(?::(\d{2}))?\s*([ap]m)\s*(?:\(([^)]+)\))?', re.I)

def claude_reset(text, now=None):
    match = CLAUDE_RESET.fullmatch(text.strip())
    if not match:
        return None
    month_name, day, year, hour, minute, half, zone_name = match.groups()
    try:
        zone = ZoneInfo(zone_name) if zone_name else None
    except (ZoneInfoNotFoundError, ValueError):
        zone = None
    current = datetime.fromtimestamp(now or time.time(), zone).astimezone(zone)
    hour = int(hour) % 12 + (12 if half.lower() == 'pm' else 0)
    try:
        if month_name:
            month = CLAUDE_MONTHS.get(month_name.title())
            if not month:
                return None
            date = current.replace(year=int(year or current.year), month=month, day=int(day),
                                   hour=hour, minute=int(minute or 0), second=0, microsecond=0)
            if not year and date < current - timedelta(days=1):
                date = date.replace(year=date.year + 1)
        else:
            date = current.replace(hour=hour, minute=int(minute or 0), second=0, microsecond=0)
            if date < current:
                date += timedelta(days=1)
    except ValueError:
        return None
    return reset_timestamp(date.timestamp())

def claude_cli_windows(text):
    found = {}
    for kind, used, reset in CLAUDE_LINE.findall(text):
        used = numeric(int(used), 0, 100) if used else None
        found['5시간' if kind == 'session' else '주간'] = quota(
            '5시간' if kind == 'session' else '주간',
            None if used is None else 100 - used, claude_reset(reset) if reset else None)
    return [found[name] for name in ('5시간', '주간') if name in found]

def claude_login_state(env, cwd, organization, email):
    result, account_org, identity = claude_auth_status(env, cwd)
    if result != 'matched':
        return result
    if account_org != organization or identity['email'].casefold() != email.casefold():
        return 'login'
    return 'matched'

def claude_auth_status(env, cwd):
    status, out, _ = run_local([CLAUDE, 'auth', 'status', '--json'], env, cwd, 10)
    report = json.loads(out)
    if not isinstance(report, dict):
        return None, None, None
    if report.get('loggedIn') is False:
        return 'login', None, None
    identity = account_identity(report.get('email'))
    if status != 0 or report.get('loggedIn') is not True or not report.get('orgId') or not identity:
        return None, None, None
    return 'matched', report['orgId'], identity

def claude_environment(config_dir):
    env = {key: value for key, value in os.environ.items() if not key.startswith(('CLAUDE', 'ANTHROPIC'))}
    # Disabling all nonessential traffic also blocks the subscription quota request.
    env.update(DISABLE_AUTOUPDATER='1', DISABLE_TELEMETRY='1', DISABLE_ERROR_REPORTING='1',
               DISABLE_NON_ESSENTIAL_MODEL_CALLS='1')
    env.setdefault('USER', pwd.getpwuid(os.getuid()).pw_name)  # the CLI looks up its keychain login by user
    if config_dir:
        env['CLAUDE_CONFIG_DIR'] = str(config_dir)
    return env

def claude_cli(config_dir, cwd, organization, email):
    # The CLI keeps its own login and performs the request; /usage runs locally without a model turn.
    if not CLAUDE.is_file():
        return [], False
    env = claude_environment(config_dir)
    try:
        state = claude_login_state(env, cwd, organization, email)
        if state != 'matched':
            return [], state == 'login'
        status, out, diagnostics = run_local([CLAUDE, '-p', '/usage', '--output-format', 'json', '--no-session-persistence',
                                             '--strict-mcp-config', '--setting-sources', ''], env, cwd, 30)
        report = json.loads(out) if status == 0 else None
        if (not isinstance(report, dict) or report.get('is_error') or report.get('local_command') != 'usage'
                or report.get('num_turns') != 0 or not isinstance(report.get('result'), str)):
            failure = (out + diagnostics).lower()
            needs_login = any(message in failure for message in (
                b'authentication_error', b'please run /login', b'oauth token has expired', b'not logged in',
            ))
            return [], needs_login or claude_login_state(env, cwd, organization, email) == 'login'
        windows = claude_cli_windows(report['result'])
        if not windows:
            return [], False
        state = claude_login_state(env, cwd, organization, email)
        return (windows, False) if state == 'matched' else ([], state == 'login')
    except (OSError, ValueError, subprocess.SubprocessError):
        return [], False

def claude_paths(number):
    if number == 1:
        return SUPPORT_DIR / 'Claude', HOME_DIR / '.claude.json', None
    profile = SUPPORT_DIR / f'Claude {number}'
    config_dir = profile / 'Code'
    return profile / 'Desktop', config_dir / '.claude.json', config_dir

def claude_code_only(config_dir, cwd):
    if not CLAUDE.is_file():
        return dict(status='claude_code_install')
    if config_dir and not config_dir.is_dir():
        return dict(status='claude_code_login', login='code')
    try:
        state, organization, identity = claude_auth_status(claude_environment(config_dir), cwd)
        if state == 'login':
            return dict(status='claude_code_login', login='code')
        if identity:
            windows, needs_login = claude_cli(config_dir, cwd, organization, identity['email'])
            if windows:
                return dict(reading(windows, source='Claude Code'), identity=identity)
            if needs_login:
                return dict(status='claude_code_login', login='code')
            return dict(status='claude_code_offline', identity=identity)
    except (OSError, ValueError, subprocess.SubprocessError):
        pass
    return dict(status='claude_code_offline')

def claude(number, cwd, configured=False):
    folder, config_path, config_dir = claude_paths(number)
    organization, account_id = claude_desktop_account(folder)
    if configured and not organization and not account_id:
        return claude_code_only(config_dir, cwd)
    identity = claude_identity(config_path, organization, account_id) if account_id else None
    login = None
    if identity:
        windows, needs_login = claude_cli(config_dir, cwd, organization, identity['email'])
        if windows and claude_desktop_account(folder) == (organization, account_id):
            return dict(reading(windows, source='Claude Code'), identity=identity)
        if needs_login:
            login = 'code'
    elif not organization or not account_id:
        login = 'desktop'
    elif CLAUDE.is_file():
        login = 'code'
    fallback = claude_desktop(folder, config_path)
    if login:
        fallback['login'] = login
    return fallback

def claude_desktop(folder, config_path):
    try:
        organization, account_id = claude_desktop_account(folder)
        samples = bounded_json(folder / 'plan-usage-history.json')['samples']
        latest_time = time.time() * 1000 + 300_000
        samples = [item for item in samples if isinstance(item, dict) and isinstance(item.get('u'), dict)
                   and numeric(item.get('t'), 1_000_000_000_000, latest_time)]
        if organization:
            samples = [item for item in samples if item.get('org') == organization]
        elif samples and any(item.get('org') != samples[0].get('org') for item in samples):
            return dict(status='claude_cache')
        row = max(samples, key=lambda item: item['t'], default=None)
        if row is None:
            return dict(status='claude_cache')
        windows = []
        for field, name in [('fh', '5시간'), ('sd', '주간')]:
            used = numeric(row['u'].get(field), 0, 100)
            if used is not None:
                windows.append(quota(name, 100 - used))
        result = reading(windows, row['t'] / 1000, 'Claude Desktop')
        return dict(result, identity=claude_identity(config_path, row.get('org'), account_id))
    except (OSError, ValueError, KeyError, TypeError):
        return dict(status='claude_cache')

def second_codex_home():
    try:
        with CODEX_LAUNCHER.open(encoding='utf-8') as stream:
            parts = shlex.split(stream.read(16_384), comments=True)
    except (OSError, ValueError):
        return None
    for part in parts:
        if part.startswith('CODEX_HOME='):
            target = Path(part.partition('=')[2]).expanduser()
            if target.is_absolute() and target.resolve() != (HOME_DIR / '.codex').resolve():
                return target
    return None

def codex_home(number):
    if number == 1:
        return HOME_DIR / '.codex'
    if number == 2:
        existing = second_codex_home()
        if existing:
            return existing
        if CODEX_LAUNCHER.parents[2].exists():
            raise ValueError('Invalid second ChatGPT launcher')
    return WIDGET_DIR / 'ChatGPT' / str(number) / 'Codex'

def codex_executable():
    return next((path for path in (CODEX_APP / 'CodexCLI.app/Contents/MacOS/codex', CODEX_APP / 'bin/codex')
                 if path.is_file()), None)

def codex_environment(profile):
    env = dict(os.environ, CODEX_HOME=str(profile))
    for key in ('OPENAI_API_KEY', 'CODEX_API_KEY', 'CODEX_ACCESS_TOKEN', 'CHATGPT_ACCESS_TOKEN', 'CODEX_SQLITE_HOME',
                'CODEX_ELECTRON_USER_DATA_PATH'):
        env.pop(key, None)
    return env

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
    env = codex_environment(profile)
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
        exe = codex_executable()
        if not exe:
            return dict(status='codex_install')
        profile = codex_home(number)
        if not profile.is_dir():
            return dict(status='codex_profile')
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

def antigravity_desktop_identity(number):
    desktop = SUPPORT_DIR / 'Antigravity' if number == 1 else HOME_DIR / 'AntigravityProfiles' / str(number) / 'data'
    profile = profile_json(desktop / 'app_storage.json')
    return account_identity(profile.get('agy.onboarding.lastLoginUsername'))

def agy_login_identity(output):
    match = re.search(r'^Signed in as ([^\s]+?)(?:[ \t]+\([^\r\n]*\))?\.?[ \t]*\r?$',
                      output.decode('utf-8', errors='replace'), re.M)
    return account_identity(match[1]) if match else None

def agy_email(identity):
    return identity['email'].casefold() if identity else None

def antigravity_accounts(cli_readings, desktop_identities):
    # CLI and desktop sessions can be signed in to different accounts under the same profile.
    by_email = {}
    for result in cli_readings.values():
        email = agy_email(result.get('identity'))
        if email and (email not in by_email or result['status'] == 'ok'):
            by_email[email] = result

    desktop_emails = {agy_email(identity) for identity in desktop_identities.values() if identity}
    results = {}
    for key, identity in desktop_identities.items():
        local = cli_readings[key]
        cli_email = agy_email(local.get('identity'))
        desktop_email = agy_email(identity)
        if desktop_email is None:
            results[key] = dict(status='agy_account_mismatch') if cli_email in desktop_emails else local
            continue

        matched = by_email.get(desktop_email)
        if cli_email == desktop_email and local['status'] == 'ok':
            matched = local
        if matched is None:
            matched = dict(status='agy_account_mismatch') if cli_email else local
        results[key] = dict(matched, identity=identity)
    return results

def antigravity_reading(number, cwd):
    if not AGY.is_file():
        return dict(status='agy_install')
    if number > 1 and not antigravity_home(number).is_dir():
        return dict(status='agy_profile')
    env = antigravity_environment(number)
    identity = None
    login_status = [AGY, 'login', '--status']
    try:
        status, output, diagnostics = run_local(login_status, env, cwd, 12)
        if status != 0:
            return dict(status=agy_failure(output + diagnostics, checking_login=True))
        identity = agy_login_identity(output)
        if identity is None:
            return dict(status='agy_identity')
        status, data, diagnostics = run_local([AGY, 'usage', '--json'], env, cwd, 30)
        if status != 0:
            return dict(status=agy_failure(data + diagnostics), identity=identity)
        windows = agy_windows(json.loads(data))
        if not windows:
            return dict(status='agy_no_quota', identity=identity)

        # Usage output has no account identifier. Confirm the login still matches afterward.
        status, output, diagnostics = run_local(login_status, env, cwd, 12)
        if status != 0:
            return dict(status=agy_failure(output + diagnostics, checking_login=True))
        confirmed = agy_login_identity(output)
        if confirmed is None:
            return dict(status='agy_identity')
        if agy_email(confirmed) != agy_email(identity):
            return dict(status='agy_account_mismatch')
        return dict(reading(windows, source='Antigravity CLI'), identity=identity)
    except subprocess.TimeoutExpired:
        return dict(status='agy_timeout', identity=identity)
    except (OSError, ValueError, subprocess.SubprocessError):
        return dict(status='agy_offline', identity=identity)

def antigravity_home(number):
    return HOME_DIR if number == 1 else HOME_DIR / 'AntigravityProfiles' / str(number)

def antigravity_environment(number):
    env = dict(os.environ, AGY_CLI_DISABLE_AUTO_UPDATE='1', BROWSER='/usr/bin/false')
    for key in ('GEMINI_API_KEY', 'GOOGLE_API_KEY'):
        env.pop(key, None)
    if number > 1:
        env.update(HOME=str(antigravity_home(number)), AGY_CLI_FORCE_FILE_TOKEN_STORAGE='1')
    return env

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

def main(configured):
    profiles = {f'{provider}{n}': (provider, n) for provider, count in (('codex', 2), ('claude', 3), ('agy', 4))
                for n in range(1, count + 1)}
    for key in configured:
        if match := re.fullmatch(r'(codex|claude|agy)([1-9][0-9]*)', key):
            profiles[key] = (match[1], int(match[2]))
    collectors = {'codex': codex, 'claude': claude, 'agy': antigravity_reading}
    with tempfile.TemporaryDirectory(prefix='desktop-quota-') as cwd, ThreadPoolExecutor(max_workers=16) as pool:
        jobs = {key: pool.submit(collectors[provider], number, cwd, **({'configured': key in configured}
                if provider == 'claude' else {})) for key, (provider, number) in profiles.items()}
        results = {}
        for key, future in jobs.items():
            try:
                results[key] = future.result()
            except Exception:
                results[key] = dict(status='collector_error')
    legacy_desktops = {}
    for key, (provider, number) in profiles.items():
        if provider != 'agy':
            continue
        desktop = antigravity_desktop_identity(number)
        if key in configured:
            local = results[key]
            if desktop and local.get('identity') and agy_email(desktop) != agy_email(local['identity']):
                local.update(status='agy_account_mismatch', windows=None)
            local['desktopIdentity'] = desktop
        else:
            legacy_desktops[key] = desktop
    results.update(antigravity_accounts({key: results[key] for key in legacy_desktops}, legacy_desktops))
    print(json.dumps(results, ensure_ascii=False, allow_nan=False))

if __name__ == '__main__':
    signal.alarm(COLLECTION_TIMEOUT)
    main(set(sys.argv[1:]))
