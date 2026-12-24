#!/usr/bin/env python3
"""Reads and writes the mode of the AppArmor profile files, for setup.sh.

  profiles.py learn             print the profiles that may go to complain, after recording them
  profiles.py coverage          print "<in complain mode> <recorded>"
  profiles.py restore           undo the switch; prints "reload <file>" or "enforce <file>"
  profiles.py repair [--legacy] undo the damage of kickstart v1.11.0 and older; prints "reload <file>"

The record is a folder with the profiles as they were before the switch. Notes for the user go to stderr.
"""
import hashlib
import itertools
import os
import re
import subprocess
import sys
import tempfile

PROFILE_DIR = '/etc/apparmor.d'
DISABLE_DIR = PROFILE_DIR + '/disable'
RECORD_DIR = '/var/lib/apparmor-setup/profiles'

# setup.sh keeps these unloaded when they break docker, so they never take part in the switch.
RUNTIME_PROFILES = ('runc', 'crun')
# The same names the AppArmor tools skip.
SKIPPED_SUFFIXES = ('.dpkg-new', '.dpkg-old', '.dpkg-dist', '.dpkg-bak', '.dpkg-remove',
                    '.pacsave', '.pacnew', '.rpmnew', '.rpmsave', '.orig', '.rej', '~')
# What the sed of v1.11.0 put in front of the first "{" of a profile line, on every run.
OLD_PATCH = 'flags=(attach_disconnected, mediate_deleted) '
STUB_MARKER = 'only exists to give the'

HEADER = re.compile(r'^(\s*(?:profile\s|hat\s|\^|[/"@:])[^#]*?)(?:\s+flags=\(([^)]*)\))?(\s*\{\s*(?:#.*)?)$')
MODES = ('complain', 'unconfined', 'default_allow', 'enforce', 'kill', 'prompt')


def note(text):
    print('  ' + text, file=sys.stderr)


def read(path):
    with open(path, encoding='utf-8', errors='surrogateescape', newline='') as f:
        return f.read()


def write(path, text):
    # A new modification time matters: with an older one the parser would load its stale cache.
    old = os.stat(path) if os.path.exists(path) else None
    fd, tmp = tempfile.mkstemp(dir=os.path.dirname(path), prefix='.kickstart-')
    with os.fdopen(fd, 'w', encoding='utf-8', errors='surrogateescape', newline='') as f:
        f.write(text)
    os.chmod(tmp, old.st_mode & 0o7777 if old else 0o644)
    if old:
        os.chown(tmp, old.st_uid, old.st_gid)
    os.replace(tmp, path)


def record(path, text):
    os.makedirs(RECORD_DIR, exist_ok=True)
    write(os.path.join(RECORD_DIR, os.path.basename(path)), text)


def profiles():
    for name in sorted(os.listdir(PROFILE_DIR)) if os.path.isdir(PROFILE_DIR) else []:
        path = os.path.join(PROFILE_DIR, name)
        if name.startswith('.') or name == 'README' or name.endswith(SKIPPED_SUFFIXES):
            continue
        if os.path.isfile(path) and not os.path.islink(path):
            yield path


def disabled(path):
    return os.path.lexists(os.path.join(DISABLE_DIR, os.path.basename(path)))


def split_flags(flags):
    return [f for f in re.split(r'[,\s]+', flags or '') if f]


def headers(text):
    """The flags of every profile, child profile and hat in the file."""
    found = (HEADER.match(line) for line in text.splitlines())
    return [split_flags(m.group(2)) for m in found if m]


def modes(text):
    return {next((f for f in flags if f in MODES), 'enforce') for flags in headers(text)}


def with_flags(text, change, sep, gap=None):
    out = []
    for line in text.splitlines(keepends=True):
        body = line.rstrip('\r\n')
        m = HEADER.match(body)
        if m:
            flags = change(m.group(1), split_flags(m.group(2)))
            group = ' flags=(' + sep.join(flags) + ')' if flags else ''
            tail = m.group(3) if gap is None else gap + m.group(3).lstrip()
            body = m.group(1) + group + tail
        out.append(body + line[len(line.rstrip('\r\n')):])
    return ''.join(out)


def without_mode(text):
    """The file with its flags in one fixed spelling and no complain, to compare two versions."""
    return with_flags(text, lambda _, flags: sorted(f for f in flags if f != 'complain'), ', ', ' ')


def is_broken(text):
    for line in text.splitlines():
        if line.startswith('profile ') and OLD_PATCH in line:
            rest = line.rsplit(OLD_PATCH, 1)[1]
            if line.count('flags=(') > 1 or not re.fullmatch(r'\{\s*(#.*)?', rest):
                return True
    return False


def package_sums():
    out = subprocess.run(['dpkg-query', '-W', '-f=${Conffiles}\n'], capture_output=True, text=True).stdout
    rows = (line.split() for line in out.splitlines())
    return {row[0]: row[1] for row in rows if len(row) > 1 and row[0].startswith(PROFILE_DIR + '/')}


def md5(text):
    return hashlib.md5(text.encode('utf-8', 'surrogateescape')).hexdigest()


def shipped(text, want):
    """The package's own file, when it differs from this one only in flags. dpkg's checksum proves it."""
    def change(drop_patch, mode, first):
        def f(head, flags):
            flags = [x for x in flags if x not in MODES]
            if drop_patch and head.startswith('profile ') and flags == ['attach_disconnected', 'mediate_deleted']:
                flags = []
            return ([mode] + flags if first else flags + [mode]) if mode else flags
        return f
    spellings = itertools.product((', ', ',', ' '), (None, ''), (False, True),
                                  (None, 'unconfined', 'default_allow', 'complain'), (False, True))
    for sep, gap, drop_patch, mode, first in spellings:
        candidate = with_flags(text, change(drop_patch, mode, first), sep, gap)
        if md5(candidate) == want:
            return candidate
    return None


def parses(text):
    with tempfile.NamedTemporaryFile('w', encoding='utf-8', errors='surrogateescape', newline='') as f:
        f.write(text)
        f.flush()
        return subprocess.run(['apparmor_parser', '-Q', '-K', f.name], capture_output=True).returncode == 0


def repair(legacy):
    sums = package_sums()
    texts = {path: read(path) for path in profiles()}
    # Broken lines are a trace of v1.11.0 too: its uninstall removed its script but left them.
    legacy = legacy or any(is_broken(t) for t in texts.values())
    records = {}
    for path, text in texts.items():
        want = sums.get(path)
        if want and md5(text) == want:
            continue
        broken = is_broken(text)
        clean = text.replace(OLD_PATCH, '') if broken else text
        now = modes(clean)
        new, own = None, shipped(clean, want) if want else None
        if own:
            ships = modes(own)
            if broken or now == ships or (now <= {'enforce', 'complain'} and ships <= {'unconfined', 'default_allow'}):
                new = own
            elif legacy and now == {'complain'} and ships == {'enforce'}:
                records[path] = own
            elif legacy and now == {'enforce'} and ships == {'complain'}:
                note(f'{path}: enforced, though the package ships it in complain mode; left as it is')
        elif broken:
            new = clean if parses(clean) else None
            if new is None:
                note(f'{path}: damaged by an older kickstart and not repaired, its first lines need a look')
        elif STUB_MARKER in text and all(set(flags) <= {'complain'} for flags in headers(text)):
            stub = with_flags(text, lambda _, flags: ['unconfined'], ', ')
            new = stub if parses(stub) else None
        elif legacy and want and now == {'complain'}:
            note(f'{path}: edited since the package installed it, stays in complain mode')
        if new is not None:
            write(path, new)
            note(f'repaired {path}')
            if not disabled(path):
                print('reload', path)
    for path, own in records.items():
        record(path, own)


def learn():
    os.makedirs(RECORD_DIR, exist_ok=True)
    for path in profiles():
        if disabled(path) or os.path.basename(path) in RUNTIME_PROFILES:
            continue
        text = read(path)
        now = modes(text)
        # A profile shipped as unconfined holds almost no rules: complain would strip that flag for good.
        if 'enforce' in now and now <= {'enforce', 'complain'}:
            record(path, text)
            print(path)


def recorded():
    for name in sorted(os.listdir(RECORD_DIR)) if os.path.isdir(RECORD_DIR) else []:
        path = os.path.join(PROFILE_DIR, name)
        if os.path.isfile(path):
            yield path, os.path.join(RECORD_DIR, name)


def coverage():
    paths = [path for path, _ in recorded() if not disabled(path)]
    print(sum(modes(read(path)) == {'complain'} for path in paths), len(paths))


def restore():
    for path, copy in recorded():
        text, before = read(path), read(copy)
        if without_mode(text) == without_mode(before):
            if text != before:
                write(path, before)
                if not disabled(path):
                    print('reload', path)
        elif 'complain' in modes(text):
            if disabled(path):
                note(f'{path}: edited and disabled, left as it is')
            else:
                print('enforce', path)


def main():
    commands = {'learn': learn, 'coverage': coverage, 'restore': restore,
                'repair': lambda: repair('--legacy' in sys.argv[2:])}
    if len(sys.argv) < 2 or sys.argv[1] not in commands:
        sys.exit(__doc__)
    commands[sys.argv[1]]()


if __name__ == '__main__':
    main()
