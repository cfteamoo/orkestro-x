#!/usr/bin/env python3
"""Copy the app's non-system dylibs (libssh2, OpenSSL from Homebrew) into Contents/Frameworks.

References are rewritten to @executable_path/../Frameworks/<name>, Homebrew rpaths removed,
everything signed ad-hoc. Fails if a library the app needs is not found (the build then stops:
an app without it would not start, or would start without SSH or files), or if anything still
points into Homebrew.

Programs in Contents/Helpers given as further arguments are handled like the app's own
executable (Contents/Helpers is next to Contents/MacOS, so @executable_path/../Frameworks is the
same folder for them).

Usage: bundle-libs.py <path to Orkestro X.app> [helper executable ...]
"""
import os
import shutil
import subprocess
import sys

SYSTEM = ('/usr/lib/', '/System/')
BAD = ('/opt/homebrew', '/usr/local/')


def run(*a):
    return subprocess.run(a, check=True, capture_output=True, text=True).stdout


def dep_lines(path):
    """(dependency, weak) pairs from otool -L, without the library's own id. A weak dependency
    may be missing: the app starts without it."""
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
        out.append((p, l.endswith(', weak)')))
    return out


def deps(path):
    return [p for p, _ in dep_lines(path)]


def rpaths(path):
    lines = run('otool', '-l', path).splitlines()
    out = []
    for i, line in enumerate(lines):
        if line.strip() == 'cmd LC_RPATH':
            for s in lines[i + 1:i + 4]:
                s = s.strip()
                if s.startswith('path '):
                    out.append(s[5:].split(' (offset')[0].strip())
                    break
    return out


def from_system(dep, ref):
    """An @rpath dependency of a file that looks for its libraries in macOS itself (/usr/lib/swift):
    such libraries are part of the system and are not files on disk."""
    return dep.startswith('@rpath/') and any(rp.startswith(SYSTEM) for rp in rpaths(ref))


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
    exes = [exe] + sys.argv[2:]
    todo, done, copied, missing = list(exes), set(), {}, []
    while todo:
        f = todo.pop()
        if f in done:
            continue
        done.add(f)
        for d, weak in dep_lines(f):
            if d.startswith(SYSTEM) or d.startswith('@executable_path'):
                continue
            ref = f if f in exes else copied.get(f, f)
            src = real(d, ref)
            if not src or not os.path.exists(src):
                # Not found. Fine for a library macOS itself provides and for a weak one;
                # anything else is a library the app can't run without.
                if weak or from_system(d, ref):
                    print(f'not bundled (system or optional): {d}')
                else:
                    missing.append(f'{ref}: {d}')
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
    if missing:
        print('::error::Libraries the app needs were not found:\n' + '\n'.join(missing))
        sys.exit(1)
    for f in exes + [os.path.join(fw, n) for n in os.listdir(fw)]:
        for line in run('otool', '-l', f).splitlines():
            line = line.strip()
            if line.startswith('path ') and any(b in line for b in BAD):
                rp = line.split()[1]
                subprocess.run(['install_name_tool', '-delete_rpath', rp, f], capture_output=True)
    bad = []
    for f in exes + [os.path.join(fw, n) for n in os.listdir(fw)]:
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
