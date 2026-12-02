#!/usr/bin/env python3
"""Bundle the RDP helper with all its libraries (macOS).

Takes the built helper, recursively collects its non-system dylibs (FreeRDP, WinPR,
OpenSSL, ffmpeg, ...) into <dist>/libs, rewrites references to @executable_path/libs/<name>,
removes Homebrew rpaths, signs ad-hoc, and checks that:
  - no file references /opt/homebrew, /usr/local, @rpath or @loader_path any more;
  - the helper starts (prints usage and exits with code 2 without arguments);
  - the OpenSSL legacy module works (MD4 for NTLM/NLA) with the bundled libraries.
If a check fails it exits with an error and the .dmg build stops.

Usage: bundle.py <helper path> <dist folder>
"""
from __future__ import annotations

import glob
import os
import shutil
import subprocess
import sys

SYSTEM_PREFIXES = ('/usr/lib/', '/System/')
BAD_MARKERS = ('/opt/homebrew', '/usr/local/', '@rpath', '@loader_path')


def run(*args: str) -> str:
    return subprocess.run(args, check=True, capture_output=True, text=True).stdout


def deps_of(path: str) -> list[str]:
    """Dependencies from otool -L (without the library's own id)."""
    out = run('otool', '-L', path).splitlines()[1:]
    deps = []
    own_id = None
    if path.endswith('.dylib'):
        id_out = run('otool', '-D', path).splitlines()
        own_id = id_out[1].strip() if len(id_out) > 1 else None
    for line in out:
        line = line.strip()
        if not line:
            continue
        dep = line.split(' (compatibility')[0].strip()
        if dep == own_id:
            continue
        deps.append(dep)
    return deps


def rpaths_of(path: str) -> list[str]:
    lines = run('otool', '-l', path).splitlines()
    res = []
    for i, line in enumerate(lines):
        if line.strip() == 'cmd LC_RPATH':
            for j in range(i + 1, min(i + 4, len(lines))):
                s = lines[j].strip()
                if s.startswith('path '):
                    res.append(s[5:].split(' (offset')[0].strip())
                    break
    return res


def brew_prefix() -> str:
    try:
        return run('brew', '--prefix').strip()
    except Exception:
        return '/opt/homebrew'


def resolve(dep: str, ref_orig: str, helper_orig: str) -> str | None:
    """Find the real file for dependency dep, referenced by the file originally at ref_orig."""
    ref_dir = os.path.dirname(ref_orig)
    if dep.startswith('@loader_path/'):
        p = os.path.join(ref_dir, dep[len('@loader_path/'):])
        return os.path.realpath(p) if os.path.exists(p) else None
    if dep.startswith('@executable_path/'):
        p = os.path.join(os.path.dirname(helper_orig), dep[len('@executable_path/'):])
        return os.path.realpath(p) if os.path.exists(p) else None
    if dep.startswith('@rpath/'):
        rest = dep[len('@rpath/'):]
        candidates = []
        for rp in rpaths_of(ref_orig):
            rp = rp.replace('@loader_path', ref_dir).replace('@executable_path', os.path.dirname(helper_orig))
            candidates.append(os.path.join(rp, rest))
        bp = brew_prefix()
        candidates.append(os.path.join(bp, 'lib', rest))
        candidates += glob.glob(os.path.join(bp, 'opt', '*', 'lib', rest))
        for c in candidates:
            if os.path.exists(c):
                return os.path.realpath(c)
        return None
    return os.path.realpath(dep) if os.path.exists(dep) else None


def main() -> int:
    helper_src, dist = sys.argv[1], sys.argv[2]
    libs = os.path.join(dist, 'libs')
    shutil.rmtree(dist, ignore_errors=True)
    os.makedirs(libs)

    helper = os.path.join(dist, os.path.basename(helper_src))
    shutil.copy2(helper_src, helper)
    os.chmod(helper, 0o755)

    orig = {helper: os.path.realpath(helper_src)}  # file in dist → original path
    queue = [helper]
    done = set()

    def bundle_queue() -> int:
        """Process the queue: copy dependencies into libs and rewrite references to them."""
        while queue:
            cur = queue.pop()
            if cur in done:
                continue
            done.add(cur)
            for dep in deps_of(cur):
                if dep.startswith(SYSTEM_PREFIXES):
                    continue
                real = resolve(dep, orig[cur], orig[helper])
                if not real:
                    print(f'ERROR: dependency not found: {dep} (from {orig[cur]})', file=sys.stderr)
                    return 1
                name = os.path.basename(dep)
                dest = os.path.join(libs, name)
                if not os.path.exists(dest):
                    shutil.copy2(real, dest)
                    os.chmod(dest, 0o755)
                    orig[dest] = real
                    run('install_name_tool', '-id', f'@executable_path/libs/{name}', dest)
                    queue.append(dest)
                run('install_name_tool', '-change', dep, f'@executable_path/libs/{name}', cur)
        return 0

    if bundle_queue():
        return 1

    # The OpenSSL legacy module (MD4 for NTLM/NLA) sits next to libcrypto in ossl-modules.
    crypto = [d for d in orig if os.path.basename(d).startswith('libcrypto')]
    if not crypto:
        print('ERROR: libcrypto not found among dependencies', file=sys.stderr)
        return 1
    legacy_src = os.path.join(os.path.dirname(orig[crypto[0]]), 'ossl-modules', 'legacy.dylib')
    if not os.path.exists(legacy_src):
        print(f'ERROR: OpenSSL legacy module missing: {legacy_src}', file=sys.stderr)
        return 1
    mods = os.path.join(libs, 'ossl-modules')
    os.makedirs(mods)
    legacy = os.path.join(mods, 'legacy.dylib')
    shutil.copy2(legacy_src, legacy)
    os.chmod(legacy, 0o755)
    orig[legacy] = os.path.realpath(legacy_src)
    run('install_name_tool', '-id', '@executable_path/libs/ossl-modules/legacy.dylib', legacy)
    queue.append(legacy)
    if bundle_queue():
        return 1

    # Remove rpaths pointing outside the bundle.
    for f in list(done):
        for rp in rpaths_of(f):
            if any(m in rp for m in ('/opt/homebrew', '/usr/local', '@loader_path', '@executable_path')):
                subprocess.run(['install_name_tool', '-delete_rpath', rp, f], capture_output=True)

    # Ad-hoc signature (install_name_tool invalidates the previous one).
    for f in sorted(done, key=lambda p: p == helper):  # helper last
        run('codesign', '--force', '--sign', '-', '--timestamp=none', f)

    # Check: no external references.
    bad = []
    for f in done:
        for dep in deps_of(f):
            if any(m in dep for m in BAD_MARKERS):
                bad.append(f'{os.path.relpath(f, dist)} → {dep}')
        for rp in rpaths_of(f):
            if '/opt/homebrew' in rp or '/usr/local' in rp:
                bad.append(f'{os.path.relpath(f, dist)} rpath {rp}')
    if bad:
        print('ERROR: external references remain:\n  ' + '\n  '.join(bad), file=sys.stderr)
        return 1

    # Smoke test: the helper must load with its own libraries.
    r = subprocess.run([helper], capture_output=True, timeout=30)
    if r.returncode != 2 or b'usage' not in r.stdout:
        print(f'ERROR: helper did not start (code {r.returncode})\n{r.stderr.decode(errors="replace")}', file=sys.stderr)
        return 1

    # Self-test: with its libraries and the legacy module the helper must support MD4 (NTLM).
    r = subprocess.run([helper, '--selftest'], capture_output=True, timeout=30)
    if r.returncode != 0 or b'selftest ok md4' not in r.stdout:
        print(f'ERROR: MD4 self-test failed (code {r.returncode})\n{r.stdout!r}\n{r.stderr.decode(errors="replace")}', file=sys.stderr)
        return 1

    print(f'OK: helper + {len(done) - 1} libraries in {dist}, MD4 available')
    for f in sorted(done):
        print('  ', os.path.relpath(f, dist), os.path.getsize(f) // 1024, 'KB')
    return 0


if __name__ == '__main__':
    sys.exit(main())
