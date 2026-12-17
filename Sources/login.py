"""Run one provider's official login or verify a single profile."""
import json
import os
from pathlib import Path
import re
import signal
import subprocess
import sys
import tempfile
from urllib.parse import urlsplit

sys.path.insert(0, str(Path(__file__).resolve().parent))
import usage


def emit(**event):
    print(json.dumps(event), flush=True)


def authorize(link, domains, manual=False):
    url = urlsplit(link)
    if url.scheme != 'https' or url.hostname not in domains or url.username or url.port not in (None, 443):
        raise ValueError('Unexpected login URL')
    emit(url=link, manual=manual)


def codex_login(process):
    def send(**message):
        process.stdin.write(json.dumps(message).encode() + b'\n')
        process.stdin.flush()

    send(id=0, method='initialize', params={'clientInfo': {'name': 'desktop_quota_widget', 'version': '1.0'}})
    login_id = None
    for line in process.stdout:
        message = json.loads(line)
        if message.get('error'):
            break
        if message.get('id') == 0:
            send(method='initialized')
            send(id=1, method='account/login/start', params={'type': 'chatgpt'})
        elif message.get('id') == 1:
            result = message['result']
            login_id = result['loginId']
            authorize(result['authUrl'], {'auth.openai.com', 'chatgpt.com', 'auth0.openai.com'})
        elif message.get('method') == 'account/login/completed':
            params = message['params']
            if login_id and params.get('loginId') == login_id:
                return params.get('success') is True
    return False


def cli_login(process, provider):
    domains = {'accounts.google.com', 'antigravity.google', 'auth.antigravity.google'} if provider == 'agy' else {
        'claude.ai', 'platform.claude.com', 'console.anthropic.com', 'claude.com'}
    opened = False
    for line in process.stdout:
        if opened:
            continue
        for link in re.findall(rb'https://[^\s\x00-\x20\x7f<>"]+', line):
            url = link.decode()
            if urlsplit(url).hostname not in domains:
                continue
            manual = provider == 'agy'
            authorize(url, domains, manual)
            opened = True
            if manual:
                code = sys.stdin.buffer.readline(8192)
                if not code.strip():
                    return False
                process.stdin.write(code)
                process.stdin.flush()
            break
    return opened and process.wait() == 0


def login(provider, number, cwd):
    if provider == 'codex':
        profile = usage.codex_home(number)
        env = usage.codex_environment(profile)
        args = [usage.codex_executable(), 'app-server', '--listen', 'stdio://']
    elif provider == 'agy':
        profile = usage.antigravity_home(number)
        env = usage.antigravity_environment(number)
        args = [usage.AGY, 'login', '--no-browser']
    else:
        profile = usage.claude_paths(number)[2]
        env = usage.claude_environment(profile)
        env['BROWSER'] = '/usr/bin/false'
        # Suppress macOS auto-open when the CLI invokes open via PATH.
        (Path(cwd) / 'open').symlink_to('/usr/bin/false')
        env['PATH'] = cwd + os.pathsep + env.get('PATH', os.defpath)
        args = [usage.CLAUDE, 'auth', 'login', '--claudeai']
    if profile:
        profile.mkdir(mode=0o700, parents=True, exist_ok=True)
    errors = subprocess.DEVNULL if provider == 'codex' else subprocess.STDOUT
    process = subprocess.Popen(args, cwd=cwd, env=env, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                               stderr=errors, start_new_session=True)
    try:
        return codex_login(process) if provider == 'codex' else cli_login(process, provider)
    finally:
        usage.terminate(process)


def check(provider, number, cwd):
    if provider == 'codex':
        return usage.codex(number, cwd)
    if provider == 'claude':
        return usage.claude(number, cwd, configured=True)
    result = usage.antigravity_reading(number, cwd)
    result['desktopIdentity'] = usage.antigravity_desktop_identity(number)
    return result


def interrupt(*_):
    raise InterruptedError()


if __name__ == '__main__':
    signal.signal(signal.SIGTERM, interrupt)
    signal.signal(signal.SIGALRM, interrupt)
    signal.alarm(360)
    action, key = sys.argv[1:]
    match = re.fullmatch(r'(agy|codex|claude)([1-9][0-9]*)', key)
    if not match or action not in ('login', 'check'):
        sys.exit(2)
    provider, number = match[1], int(match[2])
    try:
        with tempfile.TemporaryDirectory(prefix='quota-login-') as cwd:
            if action == 'login' and not login(provider, number, cwd):
                sys.exit(1)
            signal.alarm(75)
            emit(reading=check(provider, number, cwd))
    except (OSError, ValueError, TypeError, KeyError, subprocess.SubprocessError):
        sys.exit(1)
