# /// script
# requires-python = ">=3.10"
# dependencies = ["asyncssh>=2.21,<3"]
# ///
"""uv run tests/ssh_guard.py — реальный OpenSSH + одноразовый SSH-сервер.
Сервер исполняет только модель состояний, не запускает полученные команды.
"""
import asyncio
import os
from pathlib import Path
import re
import shutil
import tempfile

import asyncssh

SCRIPT = Path(__file__).resolve().parents[1] / 'scripts/ssh-guard.sh'


async def test(path, scenario, expected, events):
    identity = asyncssh.generate_private_key('ssh-ed25519')
    host_key = asyncssh.generate_private_key('ssh-ed25519')
    key_path = path / 'id_test'
    key_path.write_bytes(identity.export_private_key())
    key_path.chmod(0o600)
    trace = []

    class TestServer(asyncssh.SSHServer):
        def password_auth_supported(self):
            return scenario != 'unchanged' and ('apply' not in trace or scenario == 'still-password')

        def public_key_auth_supported(self):
            return True

        def validate_public_key(self, username, key):
            return (username == 'admin' and key == identity.convert_to_public()
                    and scenario != 'wrong-key'
                    and not (scenario == 'lost-access' and 'apply' in trace))

    async def respond(proc):
        cmd = proc.command or ''
        if 'id -un' in cmd:
            trace.append('probe')
            match = re.search(r"printf '%s' '([0-9-]+)'", cmd)
            proc.stdout.write('wrong' if scenario == 'wrong-command' else match[1])
        elif 'bash -s --' in cmd:
            trace.append('apply')
            body = await proc.stdin.read()
            assert body.index('systemd-run') < body.index('install -o root')
            assert 'AuthenticationMethods publickey' in body
            proc.stdout.write('unchanged' if scenario == 'unchanged' else 'armed')
        elif 'systemctl stop' in cmd:
            trace.append('disarm')
        else:
            proc.exit(1)
            return
        proc.exit(0)

    async with asyncssh.listen('127.0.0.1', 0, server_factory=TestServer,
                               server_host_keys=[host_key], process_factory=respond) as server:
        port = server.get_port()
        known = path / 'known_hosts'
        pinned = identity if scenario == 'wrong-host' else host_key
        known.write_bytes(f'[127.0.0.1]:{port} '.encode() + pinned.export_public_key())
        env = dict(os.environ, PATH=f"{path}:{os.environ['PATH']}", HOST_FILE=str(known))
        env.pop('SSH_AUTH_SOCK', None)
        proc = await asyncio.create_subprocess_exec(
            SCRIPT, 'apply', 'admin', '127.0.0.1', str(port), key_path, env=env,
            stdout=asyncio.subprocess.PIPE, stderr=asyncio.subprocess.STDOUT)
        output, _ = await asyncio.wait_for(proc.communicate(), 20)
        assert (proc.returncode == 0) == expected and trace == events.split(), (
            scenario, proc.returncode, trace, output.decode())
        print('OK:', scenario, trace)


async def main(path):
    # Изолируем known_hosts от пользовательского файла, не отключая проверку.
    ssh = path / 'ssh'
    ssh.write_text('#!/bin/sh\nexec "' + shutil.which('ssh') + '" -o GlobalKnownHostsFile=/dev/null '
                   '-o "UserKnownHostsFile=$HOST_FILE" "$@"\n')
    ssh.chmod(0o700)
    await test(path, 'wrong-host', False, '')
    await test(path, 'wrong-key', False, '')
    await test(path, 'wrong-command', False, 'probe')
    await test(path, 'lost-access', False, 'probe apply')
    await test(path, 'still-password', False, 'probe apply probe')
    await test(path, 'unchanged', True, 'probe apply probe')
    await test(path, 'success', True, 'probe apply probe disarm probe')


if __name__ == '__main__':
    with tempfile.TemporaryDirectory() as tmp:
        asyncio.run(main(Path(tmp)))
