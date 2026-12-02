#!/usr/bin/env python3
"""Run ChemStock's local checks by feature or suggest checks from Git changes."""

import argparse
from fnmatch import fnmatchcase
from os import fsdecode
from pathlib import Path
import runpy
import subprocess
import sys

ROOT = Path(__file__).resolve().parent.parent

VERIFY_COMMANDS = {
    'auth': (
        ('node', 'scripts/verify_account_login.mjs'),
        ('node', 'scripts/verify_account_login_sdk.mjs'),
    ),
    'inventory': (
        (sys.executable, '-E', 'scripts/verify_core_schema.py'),
        (sys.executable, '-E', 'scripts/verify_inventory_commands.py'),
    ),
    'usage': (
        ('node', '--disable-warning=MODULE_TYPELESS_PACKAGE_JSON', 'scripts/verify_usage_collection.mjs'),
        (sys.executable, '-E', 'scripts/verify_usage_collection.py'),
    ),
    'mail': (
        ('node', '--test', 'scripts/verify_email_worker.mjs', 'scripts/verify_google_mail_script.mjs'),
    ),
}

VERIFY_PATHS = {
    'auth': (
        'app/actions.ts', 'app/auth/*', 'proxy.ts', 'components/sign-out-button.tsx',
        'lib/account-login.ts', 'lib/auth-redirect.ts', 'lib/chemstock-session.ts',
        'lib/supabase/server.ts', 'lib/supabase/proxy.ts', 'lib/supabase/middleware.ts',
        'scripts/verify_account_login_action.mjs', 'scripts/verify_auth_actions.mjs',
        'scripts/verify_auth_redirect.mjs', 'scripts/verify_chemstock_session.mjs',
    ),
    'inventory': (
        'app/inventory/*', 'lib/supabase/inventory-logs.ts',
        'supabase/migrations/*_core_schema.sql', 'supabase/migrations/*_inventory_commands.sql',
    ),
    'usage': (
        'components/usage-collection.tsx', 'lib/usage-collection.ts',
        'supabase/migrations/*_usage_collection_snapshot.sql',
    ),
    'mail': (
        'supabase/functions/send-notification-emails/*',
        'supabase/migrations/*_email_delivery.sql',
    ),
}


def commands_for(group):
    commands = VERIFY_COMMANDS[group]
    if group != 'auth':
        return commands
    legacy_action = 'scripts/verify_account_login_action.mjs'
    current_action = 'scripts/verify_auth_actions.mjs'
    helpers = (
        'scripts/verify_auth_redirect.mjs',
        'scripts/verify_chemstock_session.mjs',
    )
    if (ROOT / legacy_action).is_file() and not any(
        (ROOT / script).is_file() for script in (current_action, *helpers)
    ):
        return (*commands, ('node', legacy_action))
    return (
        *commands,
        ('node', current_action),
        *(('node', '--disable-warning=MODULE_TYPELESS_PACKAGE_JSON', script) for script in helpers),
    )


def check_postgres():
    find_bin = runpy.run_path(str(ROOT / 'scripts/verify_core_schema.py'))['find_bin']
    for name in ('initdb', 'pg_ctl', 'psql'):
        find_bin(name)


def verify(group, dry_run):
    failed = False
    for command in commands_for(group):
        scripts = [arg for arg in command if arg.startswith('scripts/')]
        label = ' '.join((Path(command[0]).name, *command[1:]))
        if dry_run:
            print(label)
            continue
        missing = [script for script in scripts if not (ROOT / script).is_file()]
        if missing:
            print(f'SKIP (missing script): {", ".join(missing)}', flush=True)
            failed = True
            continue
        if command[0] == sys.executable:
            try:
                check_postgres()
            except RuntimeError as error:
                print(f'SKIP (DB verification not run): {label} ({error})', flush=True)
                failed = True
                continue
        print(f'RUN  {label}', flush=True)
        try:
            result = subprocess.run(command, cwd=ROOT, check=False)
        except FileNotFoundError:
            print(f'SKIP (missing executable): {command[0]}', flush=True)
            failed = True
            continue
        if result.returncode:
            print(f'FAIL (exit {result.returncode}) {label}', flush=True)
            failed = True
        else:
            print(f'PASS {label}', flush=True)
    return int(failed)


def suggest_verification():
    paths = set()
    for args in (
        ('diff', '--cached', '--name-only', '-z', '--no-renames', '--'),
        ('diff', '--name-only', '-z', '--no-renames', '--'),
        ('ls-files', '--others', '--exclude-standard', '-z', '--'),
    ):
        output = subprocess.run(
            ['git', '-C', str(ROOT), *args], check=True, capture_output=True,
        ).stdout
        paths.update(fsdecode(path) for path in output.split(b'\0') if path)

    if not paths:
        print('No tracked changes or untracked files.')
    for path in sorted(paths):
        groups = []
        for group, patterns in VERIFY_PATHS.items():
            scripts = {arg for command in VERIFY_COMMANDS[group] for arg in command
                       if arg.startswith('scripts/')}
            if path in scripts or any(fnmatchcase(path, pattern) for pattern in patterns):
                groups.append(group)
        print(f'{", ".join(groups) or "要確認"} ← {path}')


def main():
    verification = argparse.ArgumentParser(description=__doc__)
    target = verification.add_mutually_exclusive_group(required=True)
    target.add_argument('group', nargs='?', choices=VERIFY_COMMANDS)
    target.add_argument('--changed', action='store_true', help='Suggest groups from Git changes')
    verification.add_argument('--dry-run', action='store_true', help='Show commands without running them')
    args = verification.parse_args()
    if args.changed and not args.dry_run:
        verification.error('--changed requires --dry-run')
    try:
        if args.changed:
            suggest_verification()
        else:
            return verify(args.group, args.dry_run)
    except (OSError, ValueError, KeyError, subprocess.CalledProcessError) as error:
        print(f'ERROR: {error}', file=sys.stderr)
        return 1
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
