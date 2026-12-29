#!/usr/bin/env python3
"""Install pinned CocoaPods under .build-tools without changing system Ruby."""
import concurrent.futures
import hashlib
import json
import os
from pathlib import Path
import subprocess

project = Path(__file__).resolve().parent.parent
root = project / '.build-tools'
downloads = root / 'downloads'
downloads.mkdir(parents=True, exist_ok=True)
packages = json.loads((project / 'tool/macos-gems.json').read_text())


def fetch(item):
    name, spec = item
    filename = f"{name}-{spec['version']}.gem"
    output = downloads / filename
    cached = root / 'gems/cache' / filename
    if not output.exists() and cached.exists():
        output.write_bytes(cached.read_bytes())
    if not output.exists() or hashlib.sha256(output.read_bytes()).hexdigest() != spec['sha256']:
        temporary = output.with_suffix('.tmp')
        subprocess.run(['/usr/bin/curl', '--fail', '--location', '--silent',
                        '--show-error', '--retry', '3', '--max-time', '90',
                        f'https://rubygems.org/downloads/{filename}',
                        '--output', str(temporary)], check=True)
        data = temporary.read_bytes()
        if hashlib.sha256(data).hexdigest() != spec['sha256']:
            raise RuntimeError(f'Checksum mismatch: {filename}')
        output.write_bytes(data)
        temporary.unlink()
    return str(output)


with concurrent.futures.ThreadPoolExecutor(max_workers=6) as pool:
    gems = list(pool.map(fetch, packages.items()))
env = dict(os.environ, GEM_HOME=str(root / 'gems'), GEM_PATH=str(root / 'gems'),
           RUBYOPT='-rlogger')
subprocess.run(['/usr/bin/gem', 'install', '--local', '--ignore-dependencies',
                '--no-document', '--bindir', str(root / 'bin')] + gems,
               env=env, cwd=project, check=True)
subprocess.run([str(root / 'bin/pod'), '--version'], env=env, check=True)
print('CocoaPods ready. Run: bash tool/build-macos.sh')
