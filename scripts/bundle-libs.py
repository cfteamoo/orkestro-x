#!/usr/bin/env python3
"""Copy the app's non-system dylibs (libssh2, OpenSSL from Homebrew) into Contents/Frameworks.

References are rewritten to @executable_path/../Frameworks/<name>, Homebrew rpaths removed,
everything signed ad-hoc. Fails if anything still points into Homebrew.

Usage: bundle-libs.py <path to Orkestro X.app>
"""
import os
import shutil
import subprocess
import sys

SYSTEM = ('/usr/lib/', '/System/')
BAD = ('/opt/homebrew', '/usr/local/')


def run(*a):
    return subprocess.run(a, check=True, capture_output=True, text=True).stdout


def deps(path):
    lines = run('otool', '-L', path).splitlines()[1:]
    own = None
    if path.endswith('.dylib'):
        d = run('otool', '-D', path).splitlines()
        own = d[1].strip() if len(d) > 1 else None
    out = []
    for l in lines:
        l = l.strip()
        if not l:
            continue
        p = l.split(' (')[0]
        if p == own:
            continue
        out.append(p)
    return out


def real(dep, ref):
    if dep.startswith('@loader_path/'):
        return os.path.realpath(os.path.join(os.path.dirname(ref), dep[len('@loader_path/'):]))
    if dep.startswith('@rpath/'):
        name = dep[len('@rpath/'):]
        for prefix in ('/opt/homebrew/lib', '/opt/homebrew/opt/openssl@3/lib'):
            p = os.path.join(prefix, name)
            if os.path.exists(p):
                return os.path.realpath(p)
        return None
    return os.path.realpath(dep) if dep.startswith('/') else None


def main():
    app = sys.argv[1]
    exe_dir = os.path.join(app, 'Contents', 'MacOS')
    fw = os.path.join(app, 'Contents', 'Frameworks')
    os.makedirs(fw, exist_ok=True)
    exe = os.path.join(exe_dir, os.listdir(exe_dir)[0])
    todo, done, copied = [exe], set(), {}
    while todo:
        f = todo.pop()
        if f in done:
            continue
        done.add(f)
        for d in deps(f):
            if d.startswith(SYSTEM) or d.startswith('@executable_path'):
                continue
            src = real(d, f if f == exe else copied.get(f, f))
            if not src:
                continue
            name = os.path.basename(src)
            dst = os.path.join(fw, name)
            if not os.path.exists(dst):
                shutil.copy2(src, dst)
                os.chmod(dst, 0o755)
                run('install_name_tool', '-id', '@executable_path/../Frameworks/' + name, dst)
                copied[dst] = src
                todo.append(dst)
            run('install_name_tool', '-change', d, '@executable_path/../Frameworks/' + name, f)
    for f in [exe] + [os.path.join(fw, n) for n in os.listdir(fw)]:
        for line in run('otool', '-l', f).splitlines():
            line = line.strip()
            if line.startswith('path ') and any(b in line for b in BAD):
                rp = line.split()[1]
                subprocess.run(['install_name_tool', '-delete_rpath', rp, f], capture_output=True)
    bad = []
    for f in [exe] + [os.path.join(fw, n) for n in os.listdir(fw)]:
        for d in deps(f):
            if any(b in d for b in BAD):
                bad.append(f'{f}: {d}')
    if bad:
        print('Still pointing into Homebrew:\n' + '\n'.join(bad))
        sys.exit(1)
    for n in os.listdir(fw):
        run('codesign', '--force', '-s', '-', os.path.join(fw, n))
    print('bundled:', ', '.join(sorted(os.listdir(fw))) or 'nothing')


main()
