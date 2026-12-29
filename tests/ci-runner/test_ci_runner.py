"""Evaluate the Nix-managed headless CI user and daemon; never activate."""
import json
import os
from pathlib import Path
import re
import signal
import stat
import subprocess
import sys
import tempfile
import textwrap
import time
import tomllib
import unittest
from functools import lru_cache

ROOT = Path(__file__).resolve().parents[2]
GUARD_SCRIPT = ROOT / 'darwin' / 'ci-colima-ensure.sh'
CONFIG_PUBLISHER_SCRIPT = ROOT / 'darwin' / 'ci-runner-config-publisher.sh'
AGE_RECIPIENT = 'age1m2j9773er9hwv2twsfe8a5fwfc4ya0ex56cpsrk8jrfjgduy4fcs3c0gla'


def evaluate(host, expression, extend=''):
    flake = str(ROOT)
    source = (f'let f = builtins.getFlake "{flake}"; lib = f.inputs.nixpkgs.lib; '
              f'h = f.darwinConfigurations.{host}{extend}; '
              f'in let config = h.config; in {expression}')
    result = subprocess.run(['nix', 'eval', '--json', '--no-write-lock-file', '--impure',
                             '--expr', source], cwd=ROOT, capture_output=True, text=True, timeout=180)
    if result.returncode:
        raise AssertionError(result.stderr[-5000:])
    return json.loads(result.stdout)


def enabled(expression):
    return evaluate('mac-home', expression,
                    '.extendModules { modules = [ { services.ciRunner.enable = lib.mkForce true; } ]; }')


def disabled(expression):
    return evaluate('mac-home', expression,
                    '.extendModules { modules = [ { services.ciRunner.enable = lib.mkForce false; } ]; }')


@lru_cache(maxsize=None)
def config_daemon_script():
    # Keep behavioral tests independent of the host flake. HostIsolation
    # separately checks the evaluated daemon and its service account.
    module = (ROOT / 'darwin' / 'ci-runner.nix').read_text()
    daemon = module.split('launchd.daemons."local.weekenduo-ci-config" = {', 1)[1]
    return (daemon.split("script = ''", 1)[1].split("'';", 1)[0]
            .replace('${ciUser}', 'weekenduo-ci')
            .replace('${ciHome}', '/Users/weekenduo-ci'))


@lru_cache(maxsize=None)
def nightly_guard_script():
    return enabled('''let
      p = builtins.head (builtins.filter
        (p: (p.pname or p.name or "") == "nightly-power-guard")
        config.users.users.weekenduo-ci.packages);
    in builtins.readFile "${p}/bin/nightly-power-guard"''')


@lru_cache(maxsize=None)
def runner_config():
    content = enabled('config.sops.templates."gitlab-runner-config".content')
    return tomllib.loads(content)


def user_expression():
    return '''let
      user = config.users.users.weekenduo-ci;
    in {
      uid = user.uid;
      home = toString user.home;
      createHome = user.createHome;
      isHidden = user.isHidden;
      shell = toString user.shell;
      packages = map (p: { name = p.pname or p.name or ""; version = p.version or ""; }) user.packages;
      known = config.users.knownUsers;
      hasHmUser = config.home-manager.users ? weekenduo-ci;
      hasDaemon = config.launchd.daemons ? "local.weekenduo-ci-runner";
      hasWakeDaemon = config.launchd.daemons ? "local.weekenduo-ci-wake";
      failed = map (a: a.message) (builtins.filter (a: !a.assertion) config.assertions);
    }'''


class HostIsolation(unittest.TestCase):
    def test_account_is_managed_but_runner_is_disabled_by_default(self):
        value = disabled(user_expression())
        self.assertEqual(value['uid'], 599)
        self.assertEqual(value['home'], '/Users/weekenduo-ci')
        self.assertTrue(value['createHome'])
        self.assertTrue(value['isHidden'])
        self.assertEqual(value['shell'], '/bin/bash')
        self.assertIn('weekenduo-ci', value['known'])
        self.assertFalse(value['hasHmUser'])
        self.assertFalse(value['hasDaemon'])
        self.assertFalse(value['hasWakeDaemon'])
        self.assertEqual(value['failed'], [])
        packages = {p['name']: p['version'] for p in value['packages']}
        self.assertIn('nodejs', packages)
        self.assertIn('go', packages)
        self.assertIn('gitlab-runner', packages)
        work = evaluate('mac-work', '''{
          hasOption = config.services ? ciRunner;
          hasUser = config.users.users ? weekenduo-ci;
          failed = map (a: a.message) (builtins.filter (a: !a.assertion) config.assertions);
        }''')
        self.assertFalse(work['hasOption'])
        self.assertFalse(work['hasUser'])
        self.assertEqual(work['failed'], [])

    def test_enabled_daemon_profile_and_sops_contract(self):
        value = enabled('''let
          user = config.users.users.weekenduo-ci;
          daemon = config.launchd.daemons."local.weekenduo-ci-runner";
          configDaemon = config.launchd.daemons."local.weekenduo-ci-config";
          wakeDaemon = config.launchd.daemons."local.weekenduo-ci-wake";
          template = config.sops.templates."gitlab-runner-config";
        in {
          user = {
            inherit (user) uid createHome isHidden;
            home = toString user.home;
            shell = toString user.shell;
            packages = map (p: { name = p.pname or p.name or ""; version = p.version or ""; }) user.packages;
          };
          known = config.users.knownUsers;
          hasHmUser = config.home-manager.users ? weekenduo-ci;
          daemon = {
            script = daemon.script;
            environment = daemon.environment;
            serviceConfig = {
              inherit (daemon.serviceConfig) UserName GroupName RunAtLoad KeepAlive
                WorkingDirectory StandardOutPath StandardErrorPath ProcessType ThrottleInterval;
            };
          };
          configDaemon = {
            script = configDaemon.script;
            serviceConfig = { inherit (configDaemon.serviceConfig) RunAtLoad KeepAlive WatchPaths; };
          };
          wakeDaemon = {
            script = wakeDaemon.script;
            serviceConfig = {
              inherit (wakeDaemon.serviceConfig) RunAtLoad KeepAlive ProcessType
                StandardOutPath StandardErrorPath;
            };
          };
          template = { inherit (template) path owner mode content; };
          secrets = builtins.attrNames config.sops.secrets;
          ageKey = config.sops.age.keyFile;
          agePaths = config.sops.age.sshKeyPaths;
          ageSshKey = config.sops.age.sshKeyFile;
          gpgHostKeys = config.sops.gnupg.sshKeyPaths;
          postActivation = config.system.activationScripts.postActivation.text;
          failed = map (a: a.message) (builtins.filter (a: !a.assertion) config.assertions);
        }''')
        user = value['user']
        self.assertEqual(user['uid'], 599)
        self.assertEqual(user['home'], '/Users/weekenduo-ci')
        self.assertTrue(user['createHome'])
        self.assertTrue(user['isHidden'])
        self.assertEqual(user['shell'], '/bin/bash')
        packages = {p['name']: p['version'] for p in user['packages']}
        self.assertIn('gitlab-runner', packages)
        self.assertIn('nodejs', packages)
        self.assertTrue(packages['nodejs'].startswith('22.'), packages['nodejs'])
        self.assertIn('go', packages)
        self.assertIn('git', packages)
        self.assertIn('curl', packages)
        self.assertIn('docker', packages)
        self.assertIn('colima', packages)
        self.assertIn('ci-colima-ensure', packages)
        self.assertIn('nightly-power-guard', packages)
        self.assertIn('weekenduo-ci', value['known'])
        self.assertFalse(value['hasHmUser'])
        self.assertEqual(value['failed'], [])
        daemon = value['daemon']
        self.assertTrue(daemon['script'].strip().endswith('gitlab-runner run --config /Users/weekenduo-ci/.gitlab-runner/config.toml'))
        self.assertEqual(daemon['environment']['HOME'], '/Users/weekenduo-ci')
        self.assertIn('/etc/profiles/per-user/weekenduo-ci/bin', daemon['environment']['PATH'])
        config = daemon['serviceConfig']
        self.assertEqual(config['UserName'], 'weekenduo-ci')
        self.assertEqual(config['GroupName'], 'staff')
        self.assertTrue(config['RunAtLoad'])
        self.assertTrue(config['KeepAlive'])
        self.assertEqual(config['WorkingDirectory'], '/Users/weekenduo-ci')
        self.assertEqual(config['StandardOutPath'], '/Users/weekenduo-ci/Library/Logs/gitlab-runner.log')
        self.assertEqual(config['StandardErrorPath'], '/Users/weekenduo-ci/Library/Logs/gitlab-runner.error.log')
        self.assertEqual(config['ProcessType'], 'Standard')
        self.assertEqual(config['ThrottleInterval'], 10)
        copy = value['configDaemon']
        evaluated = re.sub(r'/nix/store/[0-9a-z]+-ci-runner-config-publisher',
                           '${configPublisher}', copy['script'])
        self.assertEqual(evaluated.strip(), textwrap.dedent(config_daemon_script()).strip())
        self.assertIn('/run/secrets/rendered/gitlab-runner-config', copy['script'])
        self.assertIn('/Users/weekenduo-ci/.gitlab-runner/config.toml', copy['script'])
        self.assertIn('/usr/bin/sudo -u weekenduo-ci -H', copy['script'])
        self.assertIn('kickstart -k system/org.nixos.local.weekenduo-ci-runner', copy['script'])
        self.assertTrue(copy['serviceConfig']['RunAtLoad'])
        self.assertFalse(copy['serviceConfig']['KeepAlive'])
        self.assertEqual(copy['serviceConfig']['WatchPaths'], ['/run/secrets.d'])
        wake = value['wakeDaemon']
        self.assertIn('pmset repeat wakeorpoweron MTWRFSU 02:45:00', wake['script'])
        self.assertTrue(wake['serviceConfig']['RunAtLoad'])
        self.assertFalse(wake['serviceConfig']['KeepAlive'])
        self.assertEqual(wake['serviceConfig']['ProcessType'], 'Background')
        self.assertEqual(wake['serviceConfig']['StandardOutPath'],
                         '/var/log/org.nixos.local.weekenduo-ci-wake.log')
        self.assertEqual(wake['serviceConfig']['StandardErrorPath'],
                         '/var/log/org.nixos.local.weekenduo-ci-wake.error.log')
        template = value['template']
        self.assertEqual(template['path'], '/run/secrets/rendered/gitlab-runner-config')
        self.assertIsNone(template['owner'])
        self.assertEqual(template['mode'], '0400')
        self.assertNotIn('glrt-', template['content'])
        parsed = tomllib.loads(template['content'])
        self.assertEqual(parsed['concurrent'], 2)
        self.assertEqual(parsed['shutdown_timeout'], 420)
        self.assertEqual(len(parsed['runners']), 2)
        for runner in parsed['runners']:
            self.assertTrue(runner['token'].startswith('<SOPS:'))
            self.assertEqual(runner['executor'], 'shell')
            self.assertEqual(runner['builds_dir'], '/Users/weekenduo-ci/ci-builds')
            env = runner['environment']
            self.assertTrue(any(item.startswith('PATH=/etc/profiles/per-user/weekenduo-ci/bin') for item in env))
            self.assertIn('DOCKER_HOST=unix:///Users/weekenduo-ci/.colima/default/docker.sock', env)
            self.assertIn('WD_CI_STATUS_ENABLE=1', env)
            pre = runner['pre_build_script']
            self.assertIn('/etc/profiles/per-user/weekenduo-ci/bin/ci-colima-ensure', pre)
            self.assertNotIn('/Users/gentooway/.colima', pre)
            self.assertIn('nightly-power-guard start', pre)
            self.assertIn('CI_PIPELINE_SOURCE', pre)
            self.assertIn('WD_CI_E2E', pre)
            self.assertLess(pre.index('nightly-power-guard start'), pre.index('ci-colima-ensure'))
            post = runner['post_build_script']
            self.assertIn('nightly-power-guard stop', post)
            self.assertIn('CI_PIPELINE_SOURCE', post)
            self.assertIn('WD_CI_E2E', post)
        self.assertIn('gitlab_runner/backend_token', value['secrets'])
        self.assertIn('gitlab_runner/frontend_token', value['secrets'])
        self.assertEqual(value['ageKey'], '/var/lib/sops-nix/age.key')
        self.assertIsNone(value['ageSshKey'])
        self.assertEqual(value['agePaths'], [])
        self.assertEqual(value['gpgHostKeys'], [])
        self.assertIn('ssh-to-age -private-key', value['postActivation'])
        self.assertLess(value['postActivation'].index('ssh-to-age -private-key'),
                        value['postActivation'].index('sops-install-secrets'))
        self.assertIn('install -d', value['postActivation'])
        self.assertIn('.metadata_never_index', value['postActivation'])
        self.assertNotIn('/Users/weekenduo-ci/.gitlab-runner', value['postActivation'])
        self.assertLess(value['postActivation'].index('install -d'),
                        value['postActivation'].index('sops-install-secrets'))
        self.assertIn(AGE_RECIPIENT, (ROOT / '.sops.yaml').read_text())

    def test_disabled_rebuild_removes_only_the_old_user_agent(self):
        value = disabled('config.system.activationScripts.postActivation.text')
        self.assertIn('org.nixos.local.weekenduo-ci-runner', value)
        self.assertIn('org.nixos.local.weekenduo-ci-config', value)
        self.assertIn('org.nixos.local.weekenduo-ci-wake', value)
        self.assertIn('bootout', value)
        self.assertIn('pmset repeat cancel', value)


class ConfigPublisherHarness:
    def __init__(self):
        self.tmp = tempfile.TemporaryDirectory(prefix='ci-config-test-')
        self.root = Path(self.tmp.name)
        self.secret = self.root / 'run' / 'secrets' / 'rendered' / 'gitlab-runner-config'
        self.secret.parent.mkdir(parents=True)
        self.home = self.root / 'Users' / 'weekenduo-ci'
        self.config = self.home / '.gitlab-runner' / 'config.toml'
        self.config.parent.mkdir(parents=True)
        self.pending = self.root / 'weekenduo-ci-config.pending'
        self.launchctl_log = self.root / 'launchctl.log'
        self.launchctl_fail = self.root / 'launchctl.fail'
        self.sudo_log = self.root / 'sudo.log'
        self.mv_fail = self.root / 'mv.fail'
        self.mv_log = self.root / 'mv.log'
        self.bin_dir = self.root / 'bin'
        self.bin_dir.mkdir()
        self.launchctl = self.bin_dir / 'launchctl'
        self.launchctl.write_text(
            '#!/bin/sh\n'
            f'echo "$*" >> "{self.launchctl_log}"\n'
            f'if [ -f "{self.launchctl_fail}" ]; then exit 1; fi\n'
            'exit 0\n')
        self.launchctl.chmod(0o755)
        self.sudo = self.bin_dir / 'sudo'
        self.sudo.write_text(
            '#!/bin/bash\n'
            f'printf "%s\\n" "$*" >> "{self.sudo_log}"\n'
            'if [ "$1" = "-u" ] && [ "$2" = "weekenduo-ci" ] && [ "$3" = "-H" ]; then\n'
            '  shift 3\n'
            '  exec "$@"\n'
            'fi\n'
            'echo "unexpected sudo invocation: $*" >&2\n'
            'exit 99\n')
        self.sudo.chmod(0o755)
        self.fake_mv = self.bin_dir / 'mv'
        self.fake_mv.write_text(
            '#!/bin/sh\n'
            f'printf "%s\\n" "$*" >> "{self.mv_log}"\n'
            f'if [ -f "{self.mv_fail}" ]; then exit 1; fi\n'
            'exec /bin/mv "$@"\n')
        self.fake_mv.chmod(0o755)
        helper_source = (CONFIG_PUBLISHER_SCRIPT.read_text()
                         if CONFIG_PUBLISHER_SCRIPT.exists()
                         else '#!/bin/bash\nexit 1\n')
        self.helper = self.bin_dir / 'ci-runner-config-publisher'
        self.helper.write_text(helper_source.replace('/bin/mv', str(self.fake_mv)))
        self.helper.chmod(0o755)
        script = config_daemon_script().replace('${configPublisher}', str(self.helper))
        self.script = (script
                       .replace(' -o weekenduo-ci -g staff', '')
                       .replace('/run/secrets/rendered/gitlab-runner-config', str(self.secret))
                       .replace('/Users/weekenduo-ci/.gitlab-runner', str(self.config.parent))
                       .replace('/var/run/weekenduo-ci-config.pending', str(self.pending))
                       .replace('/usr/bin/sudo', str(self.sudo))
                       .replace('/bin/launchctl', str(self.launchctl))
                       .replace('/bin/mv', str(self.fake_mv)))

    def __enter__(self):
        return self

    def __exit__(self, exc_type, exc, tb):
        self.cleanup()

    def cleanup(self):
        self.tmp.cleanup()

    def run(self):
        return subprocess.run(
            ['/bin/bash', '-c', self.script],
            capture_output=True, text=True, timeout=15)

    def kickstarts(self):
        if not self.launchctl_log.exists():
            return []
        return [line for line in self.launchctl_log.read_text().splitlines() if line]

    def sudo_calls(self):
        if not self.sudo_log.exists():
            return []
        return [line for line in self.sudo_log.read_text().splitlines() if line]

class ConfigPublisherBehavior(unittest.TestCase):
    def assert_private_regular(self, path, content):
        st = path.stat()
        self.assertFalse(path.is_symlink())
        self.assertTrue(path.is_file())
        self.assertEqual(path.read_text(), content)
        self.assertEqual(st.st_uid, os.getuid())
        self.assertEqual(stat.S_IMODE(st.st_mode), 0o600)

    def test_unchanged_valid_regular_file_is_not_rewritten_or_restarted(self):
        with ConfigPublisherHarness() as h:
            h.secret.write_text('same config\n')
            h.config.write_text('same config\n')
            h.config.chmod(0o600)
            before = h.config.stat()
            result = h.run()
            self.assertEqual(result.returncode, 0, result.stderr)
            after = h.config.stat()
            self.assertEqual(after.st_ino, before.st_ino)
            self.assertEqual(after.st_mtime_ns, before.st_mtime_ns)
            self.assertEqual(h.kickstarts(), [])

    def test_matching_symlink_is_replaced_by_service_user_regular_file(self):
        with ConfigPublisherHarness() as h:
            h.secret.write_text('same config\n')
            h.secret.chmod(0o400)
            h.config.symlink_to(h.secret)
            result = h.run()
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assert_private_regular(h.config, 'same config\n')
            self.assertEqual(h.secret.read_text(), 'same config\n')
            self.assertEqual(stat.S_IMODE(h.secret.stat().st_mode), 0o400)
            self.assertEqual(h.kickstarts(),
                             ['kickstart -k system/org.nixos.local.weekenduo-ci-runner'])
            self.assertTrue(any('-u weekenduo-ci -H' in line for line in h.sudo_calls()),
                            h.sudo_calls())
            result = h.run()
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(len(h.kickstarts()), 1)

    def test_directory_link_cannot_redirect_config_and_real_data_is_preserved(self):
        with ConfigPublisherHarness() as h:
            h.secret.write_text('fixture\n')
            outside = h.root / 'outside'
            outside.mkdir()
            h.config.symlink_to(outside, target_is_directory=True)
            result = h.run()
            self.assertEqual(list(outside.iterdir()), [])
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assert_private_regular(h.config, 'fixture\n')
        with ConfigPublisherHarness() as h:
            h.secret.write_text('fixture\n')
            h.config.mkdir()
            note = h.config / 'notes'
            note.write_text('keep')
            self.assertNotEqual(h.run().returncode, 0)
            self.assertEqual(note.read_text(), 'keep')
            self.assertEqual(h.kickstarts(), [])

    def test_incorrect_mode_is_repaired_even_when_content_matches(self):
        with ConfigPublisherHarness() as h:
            h.secret.write_text('same config\n')
            h.config.write_text('same config\n')
            h.config.chmod(0o644)
            result = h.run()
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assert_private_regular(h.config, 'same config\n')
            self.assertEqual(len(h.kickstarts()), 1)
            result = h.run()
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(len(h.kickstarts()), 1)

    def test_symlinked_config_directory_is_replaced_without_touching_target(self):
        with ConfigPublisherHarness() as h:
            h.config.parent.rmdir()
            outside = h.root / 'outside'
            outside.mkdir()
            h.config.parent.symlink_to(outside, target_is_directory=True)
            h.secret.write_text('first config\n')
            result = h.run()
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertFalse(h.config.parent.is_symlink())
            self.assertTrue(h.config.parent.is_dir())
            self.assertEqual(stat.S_IMODE(h.config.parent.stat().st_mode), 0o700)
            self.assert_private_regular(h.config, 'first config\n')
            self.assertFalse((outside / 'config.toml').exists())

    def test_failed_copy_preserves_old_config_and_allows_retry(self):
        with ConfigPublisherHarness() as h:
            h.secret.write_text('new config\n')
            h.config.write_text('old config\n')
            h.config.chmod(0o600)
            h.mv_fail.write_text('fail\n')
            result = h.run()
            self.assertNotEqual(result.returncode, 0)
            self.assertEqual(h.kickstarts(), [])
            self.assert_private_regular(h.config, 'old config\n')
            self.assertEqual([p.name for p in h.config.parent.iterdir()], ['config.toml'])
            h.mv_fail.unlink()
            result = h.run()
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assert_private_regular(h.config, 'new config\n')
            self.assertEqual(len(h.kickstarts()), 1)
            self.assertEqual([p.name for p in h.config.parent.iterdir()], ['config.toml'])

    def test_changed_content_replaces_atomically_and_restarts_once(self):
        with ConfigPublisherHarness() as h:
            h.secret.write_text('first config\n')
            result = h.run()
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assert_private_regular(h.config, 'first config\n')
            self.assertEqual(len(h.kickstarts()), 1)
            first_inode = h.config.stat().st_ino
            result = h.run()
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(len(h.kickstarts()), 1)
            self.assertEqual(h.config.stat().st_ino, first_inode)
            h.secret.write_text('second config\n')
            result = h.run()
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assert_private_regular(h.config, 'second config\n')
            self.assertNotEqual(h.config.stat().st_ino, first_inode)
            self.assertEqual(len(h.kickstarts()), 2)

    def test_post_publish_validation_failure_keeps_pending_restart(self):
        with ConfigPublisherHarness() as h:
            h.secret.write_text('first config\n')
            h.fake_mv.write_text('#!/bin/bash\n/bin/mv "$@" || exit 1\n/bin/chmod 644 "$3"\n')
            self.assertNotEqual(h.run().returncode, 0)
            self.assertTrue(h.pending.exists())
            self.assertEqual(h.kickstarts(), [])
            h.config.chmod(0o600)
            self.assertEqual(h.run().returncode, 0)
            self.assertEqual(len(h.kickstarts()), 1)
            self.assertFalse(h.pending.exists())

    def test_interruption_after_rename_restarts_once_even_if_retry_is_unchanged(self):
        for failure in ('kill -TERM "$PPID"', 'kill -KILL "$PPID"', 'exit 1'):
            with self.subTest(failure=failure), ConfigPublisherHarness() as h:
                h.secret.write_text('replacement\n')
                h.fake_mv.write_text('#!/bin/bash\n/bin/mv "$@" || exit 99\n' + failure + '\n')
                result = h.run()
                self.assertNotEqual(result.returncode, 0)
                self.assert_private_regular(h.config, 'replacement\n')
                self.assertEqual(h.kickstarts(), [])
                self.assertTrue(h.pending.exists())
                inode = h.config.stat().st_ino
                for _ in range(2):
                    result = h.run()
                    self.assertEqual(result.returncode, 0, result.stderr)
                    self.assertEqual(h.config.stat().st_ino, inode)
                    self.assertEqual(len(h.kickstarts()), 1)
                    self.assertFalse(h.pending.exists())

    def test_generic_sudo_failure_after_publication_keeps_pending(self):
        with ConfigPublisherHarness() as h:
            h.secret.write_text('replacement\n')
            sudo = h.sudo.read_text()
            h.sudo.write_text(sudo.replace('exec "$@"', '"$@"\n  exit 1'))
            self.assertEqual(h.run().returncode, 1)
            self.assert_private_regular(h.config, 'replacement\n')
            self.assertTrue(h.pending.exists())
            self.assertEqual(h.kickstarts(), [])
            h.sudo.write_text(sudo)
            self.assertEqual(h.run().returncode, 0)
            self.assertEqual(h.run().returncode, 0)
            self.assertEqual(len(h.kickstarts()), 1)

    def test_rejection_before_rename_preserves_only_existing_pending(self):
        for pending in (False, True):
            with self.subTest(pending=pending), ConfigPublisherHarness() as h:
                h.secret.write_text('replacement\n')
                h.config.mkdir()
                if pending:
                    h.pending.touch()
                self.assertNotEqual(h.run().returncode, 0)
                self.assertEqual(h.pending.exists(), pending)
                self.assertEqual(h.kickstarts(), [])

    def test_failed_service_restart_is_retried_on_next_run(self):
        with ConfigPublisherHarness() as h:
            h.secret.write_text('first config\n')
            h.launchctl_fail.write_text('fail\n')
            result = h.run()
            self.assertNotEqual(result.returncode, 0)
            self.assert_private_regular(h.config, 'first config\n')
            self.assertEqual(len(h.kickstarts()), 1)
            h.launchctl_fail.unlink()
            result = h.run()
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(len(h.kickstarts()), 2)
            self.assertFalse(h.pending.exists())
            result = h.run()
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(len(h.kickstarts()), 2)


class BuilderBehavior(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory(prefix='builder-test-')
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.owner = self.root / '.cache/linux-builder/runs/started-by-run'
        self.vm = self.root / 'running'
        self.log = self.root / 'events'
        self.log.touch()
        module = (ROOT / 'darwin/common.nix').read_text()
        script = module.split('writeShellScriptBin "linux-builder" ' + "''", 1)[1]
        script = script.split("'';", 1)[0].replace("''${", "${")
        self.builder = self.executable('linux-builder', script
            .replace('/run/current-system/sw/bin/linux-builder', str(self.root / 'linux-builder'))
            .replace('/usr/bin:/bin:/usr/sbin:/sbin', '$HOME:/usr/bin:/bin')
            .replace('$EUID', '${FAKE_UID:-501}')
            .replace('/usr/bin/lockf', str(self.root / 'lockf')))
        self.executable('sudo', '''
            [[ "$*" = "-n $HOME/linux-builder start" || "$*" = "-n $HOME/linux-builder stop" ]] || exit 98
            shift
            FAKE_UID=0 exec "$@"
        ''')
        # Probe the actual Darwin lock before blocking, so the test can tell
        # that a competitor really reached the barrier even on a slow host.
        self.executable('lockf', '''
            /usr/bin/lockf -s -t 0 "$@" && exit 0
            [ "$?" = 75 ] || exit 99
            touch "$HOME/$JOB_ID.waiting"
            exec /usr/bin/lockf "$@"
        ''')
        self.executable('ssh-keyscan', '[ -f "$HOME/running" ] && echo fixture')
        self.executable('launchctl', r'''
            cd "$HOME" || exit 90
            case "$1" in
              print)
                [ ! -e print-error ] || exit 5
                [ -e loaded ] || exit 113
                if [ -e running ]; then printf '\tstate = running\n'
                else printf '\tstate = not running\n'; fi ;;
              bootstrap) touch loaded ;;
              kickstart|bootout)
                echo "$JOB_ID $1" >> events
                touch "$JOB_ID.$1"
                while [ -e "hold.$1" ]; do sleep 0.02; done
                if [ "$1" = kickstart ]; then
                  [ ! -e fail-start ] || exit 78
                  touch running
                else
                  [ ! -e fail-stop ] || exit 5
                  [ ! -e noop-stop ] || exit 0
                  rm -f running loaded
                fi ;;
              *) exit 91 ;;
            esac
        ''')
        self.executable('build', '''
            cd "$HOME" || exit 90
            [ "$PATH" = "$HOME:/usr/bin:/bin:/caller" ] || exit 92
            [ -e running ] || exit 41
            echo "$JOB_ID build" >> events
            touch "$JOB_ID.build"
            while [ -e "hold.$JOB_ID" ]; do sleep 0.02; done
            [ -e running ] || exit 42
            echo "$JOB_ID"
            exit "$1"
        ''')

    def executable(self, name, body):
        path = self.root / name
        path.write_text('#!/bin/bash\n' + body + '\n')
        path.chmod(0o700)
        return path

    def launch(self, name, *args):
        proc = subprocess.Popen([self.builder, *args], cwd=self.root, start_new_session=True,
                                env={'HOME': str(self.root), 'JOB_ID': name,
                                     'PATH': f'{self.root}:/usr/bin:/bin:/caller'},
                                stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        self.addCleanup(self.cleanup_process, proc)
        return proc

    @staticmethod
    def cleanup_process(proc):
        if proc.poll() is None:
            os.killpg(proc.pid, signal.SIGKILL)
        proc.communicate(timeout=5)

    def finish(self, proc, rc=0):
        stdout, stderr = proc.communicate(timeout=5)
        self.assertEqual(proc.returncode, rc, stderr)
        return stdout

    def wait_for(self, *files):
        deadline = time.monotonic() + 5
        while time.monotonic() < deadline:
            for name in files:
                if (self.root / name).exists():
                    return name
            time.sleep(0.01)
        self.fail(f'timed out waiting for {files}: {self.log.read_text()}')

    def test_simultaneous_cold_start_allows_overlapping_builds_and_one_stop(self):
        for gate in ('hold.kickstart', 'hold.A', 'hold.B'):
            (self.root / gate).touch()
        first = self.launch('A', 'run', 'build', '0')
        self.wait_for('A.kickstart')
        second = self.launch('B', 'run', 'build', '27')
        self.assertEqual(self.wait_for('B.waiting', 'B.kickstart'), 'B.waiting')
        (self.root / 'hold.kickstart').unlink()
        self.wait_for('A.build')
        self.wait_for('B.build')
        (self.root / 'hold.A').unlink()
        self.assertEqual(self.finish(first), 'A\n')
        self.assertTrue(self.vm.exists())
        (self.root / 'hold.B').unlink()
        self.assertEqual(self.finish(second, 27), 'B\n')
        self.assertEqual(self.log.read_text().count('kickstart'), 1)
        self.assertEqual(self.log.read_text().count('bootout'), 1)
        self.assertFalse(self.vm.exists())
        self.assertFalse(self.owner.exists())

    def test_arrival_during_last_stop_waits_then_starts_fresh(self):
        (self.root / 'hold.bootout').touch()
        first = self.launch('A', 'run', 'build', '0')
        self.wait_for('A.bootout')
        second = self.launch('B', 'run', 'build', '0')
        self.assertEqual(self.wait_for('B.waiting', 'B.build'), 'B.waiting')
        (self.root / 'hold.bootout').unlink()
        self.finish(first)
        self.finish(second)
        self.assertEqual(self.log.read_text().splitlines(),
                         ['A kickstart', 'A build', 'A bootout', 'B kickstart', 'B build', 'B bootout'])

    def test_failed_or_unconfirmed_stop_retains_ownership_for_next_run(self):
        for failure, rc in (('fail-stop', 5), ('noop-stop', 1), ('print-error', 5)):
            with self.subTest(failure=failure):
                (self.root / 'hold.A').touch()
                first = self.launch('A', 'run', 'build', '0')
                self.wait_for('A.build')
                (self.root / failure).touch()
                (self.root / 'hold.A').unlink()
                self.finish(first, rc)
                self.assertTrue(self.vm.exists())
                self.assertTrue(self.owner.exists())
                (self.root / failure).unlink()
                self.finish(self.launch('B', 'run', 'build', '0'))
                self.assertFalse(self.vm.exists())
                self.assertFalse(self.owner.exists())
                (self.root / 'A.build').unlink()

    def test_failed_stop_does_not_mask_failed_command(self):
        (self.root / 'fail-stop').touch()
        self.finish(self.launch('A', 'run', 'build', '27'), 27)
        self.assertTrue(self.owner.exists())
        self.assertTrue(self.vm.exists())

    def test_failed_start_cleans_registration_and_releases_lock(self):
        (self.root / 'loaded').touch()
        (self.root / 'fail-start').touch()
        first = self.launch('A', 'run', 'build', '0')
        self.finish(first, 78)
        self.assertFalse((self.root / 'A.build').exists())
        self.assertFalse((self.owner.parent / str(first.pid)).exists())
        self.assertFalse(self.owner.exists())
        (self.root / 'fail-start').unlink()
        self.finish(self.launch('B', 'run', 'build', '0'))
        self.assertFalse(self.vm.exists())

    def test_manual_vm_survives_run_and_unknown_launchctl_state(self):
        self.finish(self.launch('manual', 'start'))
        self.finish(self.launch('A', 'run', 'build', '0'))
        self.assertTrue(self.vm.exists())
        self.assertFalse(self.owner.exists())
        (self.root / 'print-error').touch()
        self.finish(self.launch('B', 'run', 'build', '0'), 5)
        self.assertFalse((self.root / 'B.build').exists())
        self.assertFalse(self.owner.exists())
        self.assertNotIn('bootout', self.log.read_text())

    def test_manual_start_takes_over_and_stop_refuses_an_active_build(self):
        (self.root / 'hold.A').touch()
        first = self.launch('A', 'run', 'build', '0')
        self.wait_for('A.build')
        self.finish(self.launch('manual', 'stop'), 1)
        self.finish(self.launch('manual', 'start'))
        (self.root / 'hold.A').unlink()
        self.finish(first)
        self.assertTrue(self.vm.exists())
        self.assertFalse(self.owner.exists())
        self.finish(self.launch('manual', 'stop'))
        self.assertFalse(self.vm.exists())


FAKE_HOSTAGENT = """#!/bin/bash
trap 'exit 0' TERM INT
while :; do /bin/sleep 0.1; done
"""

FAKE_DOCKER = """#!/bin/bash
echo "$DOCKER_HOST $*" >> "$FAKE_DOCKER_LOG"
exit "${FAKE_DOCKER_RC:-0}"
"""

FAKE_COLIMA = """#!__PYTHON__
import json, os, signal, subprocess, sys, time
from pathlib import Path

name = __NAME__
config = json.loads(Path(os.environ["FAKE_COLIMA_CONFIG"]).read_text())
args = sys.argv[1:]
with open(os.environ["FAKE_COLIMA_LOG"], "a") as log:
    log.write(" ".join([name] + args) + "\\n")
cmd = args[0] if args else ""

def alive(pid):
    try:
        os.kill(pid, 0)
        return True
    except OSError:
        return False

def hostagent_pid():
    pidfile = Path(os.environ["FAKE_HA_PID_FILE"])
    if not pidfile.exists():
        return None
    try:
        return int(pidfile.read_text().strip())
    except ValueError:
        return None

if cmd == "status":
    configured = config.get("status_rc", "auto")
    if configured == "auto":
        pid = hostagent_pid()
        sys.exit(0 if pid is not None and alive(pid) else 1)
    sys.exit(int(configured))

if cmd == "stop":
    rc = int(config.get("stop_rc", 0))
    if rc != 0:
        sys.exit(rc)
    if not config.get("stop_leaves_hostagent", False):
        pidfile = Path(os.environ["FAKE_HA_PID_FILE"])
        pid = hostagent_pid()
        if pid is not None:
            try:
                os.kill(pid, signal.SIGTERM)
            except OSError:
                pass
            for _ in range(100):
                if not alive(pid):
                    break
                time.sleep(0.01)
            if alive(pid):
                try:
                    os.kill(pid, signal.SIGKILL)
                except OSError:
                    pass
                time.sleep(0.02)
        if pidfile.exists():
            pidfile.unlink()
    sys.exit(0)

if cmd == "start":
    rc = int(config.get("start_rc", 0))
    if rc != 0:
        sys.exit(rc)
    delay = float(config.get("start_delay", 0))
    if delay:
        time.sleep(delay)
    swap = config.get("swap_profile_to")
    if swap:
        link = Path(os.environ["CI_COLIMA_BIN"])
        if link.is_symlink() or link.exists():
            link.unlink()
        os.symlink(swap, link)
    if config.get("start_noop", False):
        sys.exit(0)
    pidfile = Path(os.environ["FAKE_HA_PID_FILE"])
    pidfile.parent.mkdir(parents=True, exist_ok=True)
    proc = subprocess.Popen(
        [os.environ["FAKE_HA_SCRIPT"], "--pidfile", str(pidfile)],
        stdin=subprocess.DEVNULL,
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
        start_new_session=True,
    )
    pidfile.write_text(str(proc.pid))
    with open(os.environ["FAKE_HA_PIDS"], "a") as f:
        f.write(f"{proc.pid}\\n")
    sys.exit(0)

sys.exit(2)
"""


class ColimaGuardHarness:
    def __init__(self):
        self.tmp = tempfile.TemporaryDirectory(prefix='ci-colima-test-')
        self.root = Path(self.tmp.name)
        self.home = self.root / 'home'
        self.home.mkdir()
        self.ha_pid_file = self.home / '.colima' / '_lima' / 'colima' / 'ha.pid'
        self.ha_pid_file.parent.mkdir(parents=True)
        self.state_dir = self.home / '.cache' / 'weekenduo-ci'
        self.stamp = self.state_dir / 'colima-runtime'
        self.lock = self.state_dir / 'colima-autostart.lock'
        self.colima_log = self.root / 'colima.log'
        self.docker_log = self.root / 'docker.log'
        self.config = self.root / 'config.json'
        self.pids_file = self.root / 'pids'
        self.pids_file.write_text('')
        self.bin_dir = self.root / 'bin'
        self.bin_dir.mkdir()
        self.profile_link = self.bin_dir / 'colima'
        self.docker = self.bin_dir / 'docker'
        self.docker.write_text(FAKE_DOCKER)
        self.docker.chmod(0o755)
        self.hostagent = self.bin_dir / 'hostagent'
        self.hostagent.write_text(FAKE_HOSTAGENT)
        self.hostagent.chmod(0o755)
        self.runtime_a = self.make_runtime('A')
        self.runtime_b = None
        self.set_config()
        self.set_profile(self.runtime_a)

    def __enter__(self):
        return self

    def __exit__(self, exc_type, exc, tb):
        self.cleanup()

    def make_runtime(self, name):
        directory = self.root / 'runtimes' / name
        directory.mkdir(parents=True, exist_ok=True)
        path = directory / 'colima'
        text = (FAKE_COLIMA
                .replace('__PYTHON__', sys.executable)
                .replace('__NAME__', repr(name)))
        path.write_text(text)
        path.chmod(0o755)
        return path

    def set_profile(self, runtime_path):
        if self.profile_link.is_symlink() or self.profile_link.exists():
            self.profile_link.unlink()
        os.symlink(str(runtime_path), str(self.profile_link))

    def set_config(self, **values):
        config = {
            'status_rc': 'auto',
            'stop_rc': 0,
            'start_rc': 0,
            'stop_leaves_hostagent': False,
            'start_noop': False,
            'start_delay': 0,
        }
        config.update(values)
        self.config.write_text(json.dumps(config))

    def resolved(self, path):
        return subprocess.check_output(
            ['/usr/bin/readlink', '-f', str(path)], text=True).strip()

    def set_stamp(self, value):
        self.state_dir.mkdir(parents=True, exist_ok=True)
        self.stamp.write_text(value + '\n')

    def stamp_value(self):
        return self.stamp.read_text().strip() if self.stamp.exists() else None

    def record_pid(self, pid):
        with open(self.pids_file, 'a') as f:
            f.write(f'{pid}\n')

    def spawn_hostagent_initial(self):
        self.ha_pid_file.parent.mkdir(parents=True, exist_ok=True)
        launcher = (
            'import subprocess, sys\n'
            'p = subprocess.Popen(sys.argv[1:], stdin=subprocess.DEVNULL, '
            'stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True)\n'
            'print(p.pid)\n'
        )
        result = subprocess.run(
            [sys.executable, '-c', launcher, str(self.hostagent),
             '--pidfile', str(self.ha_pid_file)],
            capture_output=True, text=True, check=True)
        pid = int(result.stdout.strip())
        self.ha_pid_file.write_text(str(pid))
        self.record_pid(pid)
        return pid

    def env(self, **overrides):
        env = os.environ.copy()
        env.update({
            'CI_HOME': str(self.home),
            'CI_COLIMA_BIN': str(self.profile_link),
            'CI_DOCKER_BIN': str(self.docker),
            'DOCKER_HOST': f'unix://{self.home}/.colima/default/docker.sock',
            'CI_COLIMA_LOCK_TIMEOUT': '5',
            'CI_COLIMA_POLL_SECONDS': '0.02',
            'CI_COLIMA_STOP_WAIT': '5',
            'CI_COLIMA_START_WAIT': '5',
            'CI_COLIMA_DOCKER_WAIT': '5',
            'FAKE_COLIMA_CONFIG': str(self.config),
            'FAKE_COLIMA_LOG': str(self.colima_log),
            'FAKE_HA_PID_FILE': str(self.ha_pid_file),
            'FAKE_HA_SCRIPT': str(self.hostagent),
            'FAKE_HA_PIDS': str(self.pids_file),
            'FAKE_DOCKER_LOG': str(self.docker_log),
            'FAKE_DOCKER_RC': '0',
        })
        env.update(overrides)
        return env

    def run_guard(self, env_overrides=None, timeout=15):
        env = self.env(**(env_overrides or {}))
        return subprocess.run(
            ['/bin/bash', str(GUARD_SCRIPT)], env=env,
            capture_output=True, text=True, timeout=timeout)

    def colima_calls(self):
        if not self.colima_log.exists():
            return []
        return [line for line in self.colima_log.read_text().splitlines() if line]

    def calls(self, runtime, command):
        return [line for line in self.colima_calls()
                if line == f'{runtime} {command}' or line.startswith(f'{runtime} {command} ')]

    def docker_calls(self):
        if not self.docker_log.exists():
            return []
        return [line for line in self.docker_log.read_text().splitlines() if line]

    def lock_is_free(self):
        result = subprocess.run(
            ['/usr/bin/lockf', '-k', '-t', '0', str(self.lock), '/usr/bin/true'],
            capture_output=True)
        if result.returncode != 75:  # EX_TEMPFAIL = contended
            result.check_returncode()
        return result.returncode == 0

    def cleanup(self):
        pids = set()
        for source in (self.pids_file, self.ha_pid_file):
            if source.exists():
                for token in source.read_text().split():
                    if token.isdigit():
                        pids.add(int(token))
        for pid in pids:
            for killer in (os.killpg, os.kill):
                try:
                    killer(pid, signal.SIGKILL)
                except OSError:
                    pass
        self.tmp.cleanup()


class ColimaEnsureBehavior(unittest.TestCase):
    def test_guard_script_is_wired_and_syntax_valid(self):
        result = subprocess.run(
            ['/bin/bash', '-n', str(GUARD_SCRIPT)], capture_output=True, text=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        module = (ROOT / 'darwin' / 'ci-runner.nix').read_text()
        self.assertIn('builtins.readFile ./ci-colima-ensure.sh', module)

    def test_matching_stamp_with_healthy_running_vm_skips_lifecycle(self):
        with ColimaGuardHarness() as h:
            h.spawn_hostagent_initial()
            h.set_stamp(h.resolved(h.runtime_a))
            result = h.run_guard()
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(h.calls('A', 'stop'), [])
            self.assertEqual(h.calls('A', 'start'), [])
            self.assertGreaterEqual(len(h.calls('A', 'status')), 1)
            self.assertEqual(h.stamp_value(), h.resolved(h.runtime_a))
            self.assertEqual(h.docker_calls(),
                             [f'unix://{h.home}/.colima/default/docker.sock info'])

    def test_stamp_states_drive_cold_start_and_restart(self):
        cases = [
            ('missing stamp stopped', None, False, 0, 1),
            ('matching stamp stopped', 'match', False, 0, 1),
            ('missing stamp running', None, True, 1, 1),
            ('corrupt stamp running', 'corrupt', True, 1, 1),
            ('mismatched stamp running', '/nix/store/old-colima', True, 1, 1),
        ]
        for name, stamp, running, expect_stop, expect_start in cases:
            with self.subTest(name), ColimaGuardHarness() as h:
                if running:
                    h.spawn_hostagent_initial()
                if stamp == 'match':
                    h.set_stamp(h.resolved(h.runtime_a))
                elif stamp is not None:
                    h.set_stamp(stamp)
                result = h.run_guard()
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(len(h.calls('A', 'stop')), expect_stop, h.colima_calls())
                self.assertEqual(len(h.calls('A', 'start')), expect_start, h.colima_calls())
                self.assertEqual(h.stamp_value(), h.resolved(h.runtime_a))

    def test_two_jobs_with_stale_stamp_restart_exactly_once(self):
        with ColimaGuardHarness() as h:
            h.spawn_hostagent_initial()
            h.set_stamp('/nix/store/old-colima')
            h.set_config(start_delay=0.4)
            env = h.env()
            procs = [
                subprocess.Popen(
                    ['/bin/bash', str(GUARD_SCRIPT)], env=env,
                    stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
                for _ in range(2)
            ]
            outputs = [p.communicate(timeout=10) for p in procs]
            for p, (_, err) in zip(procs, outputs):
                self.assertEqual(p.returncode, 0, err)
            self.assertEqual(len(h.calls('A', 'stop')), 1, h.colima_calls())
            self.assertEqual(len(h.calls('A', 'start')), 1, h.colima_calls())
            self.assertEqual(h.stamp_value(), h.resolved(h.runtime_a))

    def test_failed_and_unconfirmed_stop_fail_without_start_or_stamp(self):
        with ColimaGuardHarness() as h:
            h.spawn_hostagent_initial()
            h.set_stamp('/nix/store/old-colima')
            h.set_config(stop_rc=1)
            result = h.run_guard()
            self.assertNotEqual(result.returncode, 0)
            self.assertIn('colima stop failed', result.stderr)
            self.assertEqual(len(h.calls('A', 'stop')), 1)
            self.assertEqual(h.calls('A', 'start'), [])
            self.assertIsNone(h.stamp_value())
        with ColimaGuardHarness() as h:
            h.spawn_hostagent_initial()
            h.set_stamp('/nix/store/old-colima')
            h.set_config(stop_leaves_hostagent=True)
            result = h.run_guard({
                'CI_COLIMA_STOP_WAIT': '1',
                'CI_COLIMA_POLL_SECONDS': '0.02',
            })
            self.assertNotEqual(result.returncode, 0)
            self.assertIn('still running', result.stderr)
            self.assertEqual(len(h.calls('A', 'stop')), 1)
            self.assertEqual(h.calls('A', 'start'), [])
            self.assertIsNone(h.stamp_value())

    def test_unsuccessful_start_paths_record_no_stamp(self):
        cases = [
            ('failed start', {'start_rc': 1}, {}, 'colima start failed'),
            ('no-op start', {'start_noop': True}, {}, 'no Lima hostagent'),
            ('post-start status failure', {'status_rc': 1}, {}, 'colima status failed'),
            ('docker not ready', {}, {'FAKE_DOCKER_RC': '1'}, 'Docker is not ready'),
        ]
        for name, config, env_extra, expected in cases:
            with self.subTest(name), ColimaGuardHarness() as h:
                h.set_config(**config)
                overrides = {'CI_COLIMA_DOCKER_WAIT': '1', **env_extra}
                result = h.run_guard(overrides)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn(expected, result.stderr)
                self.assertEqual(len(h.calls('A', 'start')), 1, h.colima_calls())
                self.assertEqual(h.calls('A', 'stop'), [])
                self.assertIsNone(h.stamp_value())

    def test_status_failure_with_running_vm_never_noop_starts_or_stamps(self):
        with self.subTest('matching stamp status failure'):
            with ColimaGuardHarness() as h:
                h.spawn_hostagent_initial()
                h.set_stamp(h.resolved(h.runtime_a))
                h.set_config(status_rc=1)
                result = h.run_guard()
                self.assertNotEqual(result.returncode, 0)
                self.assertIn('refusing a no-op start or stamp update', result.stderr)
                self.assertEqual(h.calls('A', 'stop'), [])
                self.assertEqual(h.calls('A', 'start'), [])
                self.assertEqual(h.stamp_value(), h.resolved(h.runtime_a))
        with self.subTest('stale stamp status failure still stops'):
            with ColimaGuardHarness() as h:
                h.spawn_hostagent_initial()
                h.set_stamp('/nix/store/old-colima')
                h.set_config(status_rc=1)
                result = h.run_guard()
                self.assertNotEqual(result.returncode, 0)
                self.assertEqual(len(h.calls('A', 'stop')), 1, h.colima_calls())
                self.assertEqual(len(h.calls('A', 'start')), 1, h.colima_calls())
                self.assertIn('colima status failed', result.stderr)
                self.assertIsNone(h.stamp_value())

    def test_lock_is_released_after_failure_and_orphaned_lock_is_harmless(self):
        with ColimaGuardHarness() as h:
            legacy_dir = h.home / '.colima-autostart.lock'
            legacy_dir.mkdir()
            h.set_config(start_rc=1)
            failed = h.run_guard()
            self.assertNotEqual(failed.returncode, 0)
            self.assertIsNone(h.stamp_value())
            # A leftover lock file with stale text and the old directory-style
            # lock must not block the next job.
            h.state_dir.mkdir(parents=True, exist_ok=True)
            h.lock.write_text('999999\n')
            h.set_config()
            started = time.monotonic()
            result = h.run_guard()
            elapsed = time.monotonic() - started
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertLess(elapsed, 4)
            self.assertEqual(len(h.calls('A', 'start')), 2, h.colima_calls())
            self.assertEqual(h.stamp_value(), h.resolved(h.runtime_a))

    def test_live_lock_wait_is_bounded_and_released_after_kill(self):
        with ColimaGuardHarness() as h:
            h.state_dir.mkdir(parents=True, exist_ok=True)
            holder = subprocess.Popen(
                ['/usr/bin/lockf', '-k', '-t', '10', str(h.lock), '/bin/sleep', '30'],
                start_new_session=True)
            try:
                deadline = time.monotonic() + 2
                while h.lock_is_free() and time.monotonic() < deadline:
                    time.sleep(0.02)
                self.assertFalse(h.lock_is_free(), 'holder did not acquire the lock')
                started = time.monotonic()
                result = h.run_guard({'CI_COLIMA_LOCK_TIMEOUT': '1'})
                elapsed = time.monotonic() - started
                self.assertNotEqual(result.returncode, 0)
                self.assertLess(elapsed, 4)
                self.assertIn('timed out', result.stderr)
                self.assertIsNone(h.stamp_value())
                self.assertEqual(h.colima_calls(), [])
            finally:
                try:
                    os.killpg(holder.pid, signal.SIGKILL)
                except OSError:
                    pass
                holder.wait(timeout=5)
            result = h.run_guard()
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(len(h.calls('A', 'start')), 1, h.colima_calls())
            self.assertEqual(h.stamp_value(), h.resolved(h.runtime_a))

    def test_profile_replacement_while_waiting_uses_new_runtime(self):
        with ColimaGuardHarness() as h:
            h.runtime_b = h.make_runtime('B')
            h.state_dir.mkdir(parents=True, exist_ok=True)
            ready = h.root / 'holder-ready'
            release = h.root / 'holder-release'
            holder_code = (
                f'echo ready > {ready}; '
                f'while [ ! -f {release} ]; do /bin/sleep 0.02; done'
            )
            holder = subprocess.Popen(
                ['/usr/bin/lockf', '-k', '-t', '10', str(h.lock),
                 '/bin/bash', '-c', holder_code],
                start_new_session=True)
            guard = None
            try:
                deadline = time.monotonic() + 2
                while not ready.exists() and time.monotonic() < deadline:
                    time.sleep(0.02)
                self.assertTrue(ready.exists(), 'holder did not start')
                guard = subprocess.Popen(
                    ['/bin/bash', str(GUARD_SCRIPT)], env=h.env(),
                    stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
                time.sleep(0.1)
                self.assertIsNone(guard.poll(), 'guard should be waiting for the lock')
                h.set_profile(h.runtime_b)
                release.write_text('go\n')
                _, guard_err = guard.communicate(timeout=10)
                holder.wait(timeout=5)
                self.assertEqual(guard.returncode, 0, guard_err)
                self.assertEqual(h.calls('A', 'status'), [])
                self.assertEqual(h.calls('A', 'start'), [])
                self.assertEqual(len(h.calls('B', 'start')), 1, h.colima_calls())
                self.assertEqual(h.stamp_value(), h.resolved(h.runtime_b))
            finally:
                for p in (guard, holder):
                    if p is not None and p.poll() is None:
                        try:
                            os.killpg(p.pid, signal.SIGKILL)
                        except OSError:
                            pass

    def test_profile_change_during_recovery_records_no_stamp(self):
        with ColimaGuardHarness() as h:
            h.runtime_b = h.make_runtime('B')
            h.set_config(swap_profile_to=str(h.runtime_b))
            result = h.run_guard()
            self.assertNotEqual(result.returncode, 0)
            self.assertIn('changed during recovery', result.stderr)
            self.assertEqual(len(h.calls('A', 'start')), 1, h.colima_calls())
            self.assertIsNone(h.stamp_value())


FAKE_PMSET = """#!/bin/sh
if [ "$1" = "-g" ] && [ "$2" = "batt" ]; then
  if [ "${FAKE_PMSET_SOURCE:-AC}" = "AC" ]; then
    echo "Now drawing from 'AC Power'"
  else
    echo "Now drawing from 'Battery Power'"
  fi
  if [ -n "${FAKE_PMSET_PERCENT-80}" ]; then
    echo " -InternalBattery-0 (id=123)	${FAKE_PMSET_PERCENT-80}%; discharging; 4:00 remaining present: true"
  else
    echo " -InternalBattery-0 (id=123); discharging; no estimate"
  fi
  exit 0
fi
exit 2
"""

FAKE_CAFFEINATE = """#!/bin/bash
echo "$$ $*" >> "$FAKE_CAFFEINATE_LOG"
/bin/sleep 7200 &
child=$!
echo "$child" >> "$FAKE_CAFFEINATE_CHILDREN"
trap 'kill "$child" 2>/dev/null; wait "$child" 2>/dev/null; exit 0' TERM INT
wait "$child"
"""


class PowerGuardHarness:
    def __init__(self):
        self.tmp = tempfile.TemporaryDirectory(prefix='nightly-guard-test-')
        self.root = Path(self.tmp.name)
        self.home = self.root / 'home'
        self.home.mkdir()
        self.state_dir = self.home / '.cache' / 'weekenduo-ci'
        self.log_file = self.home / 'Library' / 'Logs' / 'nightly-power-guard.log'
        self.caffeinate_log = self.root / 'caffeinate.log'
        self.children_log = self.root / 'caffeinate-children.log'
        self.logger_log = self.root / 'logger.log'
        self.bin_dir = self.root / 'bin'
        self.bin_dir.mkdir()
        self.pmset = self.bin_dir / 'pmset'
        self.pmset.write_text(FAKE_PMSET)
        self.pmset.chmod(0o755)
        self.caffeinate = self.bin_dir / 'caffeinate'
        self.caffeinate.write_text(FAKE_CAFFEINATE)
        self.caffeinate.chmod(0o755)
        self.logger = self.bin_dir / 'logger'
        self.logger.write_text(
            '#!/bin/sh\nprintf "%s\\n" "$*" >> "$FAKE_LOGGER_LOG"\n')
        self.logger.chmod(0o755)
        script = nightly_guard_script()
        script = (script
                  .replace('/Users/weekenduo-ci', str(self.home))
                  .replace('/usr/bin/pmset', str(self.pmset))
                  .replace('/usr/bin/caffeinate', str(self.caffeinate))
                  .replace('/usr/bin/logger', str(self.logger)))
        self.script_file = self.root / 'nightly-power-guard'
        self.script_file.write_text(script)
        self.script_file.chmod(0o755)
        self.extra_pids = []
        self.extra_procs = []

    def __enter__(self):
        return self

    def __exit__(self, exc_type, exc, tb):
        self.cleanup()

    @staticmethod
    def _signal(pid, sig):
        try:
            os.kill(pid, sig)
        except OSError:
            pass

    def _pids_from_file(self, path, column=0):
        if not path.exists():
            return []
        pids = []
        for line in path.read_text().splitlines():
            parts = line.split()
            if len(parts) > column and parts[column].isdigit():
                pids.append(int(parts[column]))
        return pids

    def cleanup(self):
        if self.state_dir.exists():
            for path in self.state_dir.glob('nightly-power-guard-*.pid'):
                try:
                    text = path.read_text()
                except OSError:
                    continue
                match = re.search(r'^pid=(\d+)$', text, re.M)
                if match:
                    self._signal(int(match.group(1)), signal.SIGTERM)
        for pid in self._pids_from_file(self.caffeinate_log):
            self._signal(pid, signal.SIGTERM)
        for pid in self.extra_pids:
            self._signal(pid, signal.SIGTERM)
        time.sleep(0.1)
        for pid in self._pids_from_file(self.caffeinate_log):
            self._signal(pid, signal.SIGKILL)
        for pid in self._pids_from_file(self.children_log):
            self._signal(pid, signal.SIGKILL)
        for pid in self.extra_pids:
            self._signal(pid, signal.SIGKILL)
        for proc in self.extra_procs:
            try:
                proc.wait(timeout=2)
            except subprocess.TimeoutExpired:
                pass
        self.tmp.cleanup()

    def run(self, action, job_id='101', source='AC', percent='80', extra_env=None):
        env = os.environ.copy()
        env.pop('CI_JOB_ID', None)
        if job_id is not None:
            env['CI_JOB_ID'] = job_id
        env.update({
            'FAKE_PMSET_SOURCE': source,
            'FAKE_PMSET_PERCENT': percent,
            'FAKE_CAFFEINATE_LOG': str(self.caffeinate_log),
            'FAKE_CAFFEINATE_CHILDREN': str(self.children_log),
            'FAKE_LOGGER_LOG': str(self.logger_log),
        })
        if extra_env:
            env.update(extra_env)
        return subprocess.run(
            ['/bin/bash', str(self.script_file), action],
            env=env, capture_output=True, text=True, timeout=20)

    def pid_path(self, job_id):
        return self.state_dir / f'nightly-power-guard-{job_id}.pid'

    def write_pid(self, job_id, pid, start, token):
        self.state_dir.mkdir(parents=True, exist_ok=True)
        self.pid_path(job_id).write_text(
            f'pid={pid}\nstart={start}\ntoken={token}\n')

    def read_pid_file(self, job_id):
        path = self.pid_path(job_id)
        if not path.exists():
            return None
        values = {}
        for line in path.read_text().splitlines():
            if '=' in line:
                key, value = line.split('=', 1)
                values[key] = value
        return values

    def read_pid(self, job_id):
        values = self.read_pid_file(job_id)
        return int(values['pid']) if values and values.get('pid', '').isdigit() else None

    def alive(self, pid):
        if pid is None:
            return False
        try:
            os.kill(pid, 0)
        except OSError:
            return False
        result = subprocess.run(
            ['/bin/ps', '-p', str(pid), '-o', 'stat='],
            capture_output=True, text=True)
        if result.returncode != 0:
            return False
        return not result.stdout.strip().startswith('Z')

    @staticmethod
    def process_start(pid):
        return subprocess.run(
            ['/bin/ps', '-p', str(pid), '-o', 'lstart='],
            capture_output=True, text=True).stdout.strip()

    def caffeinate_calls(self):
        if not self.caffeinate_log.exists():
            return []
        calls = []
        for line in self.caffeinate_log.read_text().splitlines():
            pid_text, _, args = line.partition(' ')
            if pid_text.isdigit():
                calls.append((int(pid_text), args))
        return calls

    def wait_caffeinate_calls(self, count, timeout=3):
        deadline = time.monotonic() + timeout
        while len(self.caffeinate_calls()) < count and time.monotonic() < deadline:
            time.sleep(0.02)
        return self.caffeinate_calls()

    def spawn_fake_caffeinate(self):
        env = os.environ.copy()
        env.update({
            'FAKE_CAFFEINATE_LOG': str(self.caffeinate_log),
            'FAKE_CAFFEINATE_CHILDREN': str(self.children_log),
        })
        proc = subprocess.Popen(
            ['/bin/bash', str(self.caffeinate), '-imsu', '-t', '7200'],
            env=env)
        self.extra_pids.append(proc.pid)
        self.extra_procs.append(proc)
        return proc


class NightlyPowerGuardBehavior(unittest.TestCase):
    def test_failed_inspection_preserves_assertion_for_retry(self):
        with PowerGuardHarness() as h:
            self.assertEqual(h.run('start', job_id='101').returncode, 0)
            calls = h.wait_caffeinate_calls(1)
            self.assertEqual(len(calls), 1)
            script = h.script_file.read_text()
            h.script_file.write_text(script.replace('/bin/ps ', '/usr/bin/false '))
            self.assertNotEqual(h.run('stop', job_id='101').returncode, 0)
            self.assertTrue(h.pid_path('101').exists())
            self.assertTrue(h.alive(calls[0][0]))
            self.assertNotEqual(h.run('start', job_id='101').returncode, 0)
            h.script_file.write_text(script)
            self.assertEqual(h.run('stop', job_id='101').returncode, 0)
            self.assertFalse(h.alive(calls[0][0]))
            self.assertFalse(h.pid_path('101').exists())

    def test_copied_pid_record_does_not_authorize_another_job_to_stop_it(self):
        with PowerGuardHarness() as h:
            result = h.run('start', job_id='101')
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(len(h.wait_caffeinate_calls(1)), 1)
            h.pid_path('102').write_text(h.pid_path('101').read_text())
            self.assertEqual(h.run('stop', job_id='102').returncode, 0)
            self.assertTrue(h.alive(h.read_pid('101')))
            self.assertEqual(h.run('stop', job_id='101').returncode, 0)

    def test_overlapping_jobs_have_independent_assertions_and_idempotent_stop(self):
        with PowerGuardHarness() as h:
            result = h.run('start', job_id='101')
            self.assertEqual(result.returncode, 0, result.stderr)
            pid1 = h.read_pid('101')
            self.assertIsNotNone(pid1)
            self.assertTrue(h.alive(pid1))
            result = h.run('start', job_id='102')
            self.assertEqual(result.returncode, 0, result.stderr)
            pid2 = h.read_pid('102')
            self.assertIsNotNone(pid2)
            self.assertTrue(h.alive(pid2))
            self.assertNotEqual(pid1, pid2)
            calls = h.wait_caffeinate_calls(2)
            self.assertEqual(len(calls), 2)
            for _, args in calls:
                self.assertIn('-imsu -t 7200', args)
            result = h.run('stop', job_id='101')
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertFalse(h.alive(pid1))
            self.assertTrue(h.alive(pid2))
            self.assertFalse(h.pid_path('101').exists())
            self.assertTrue(h.pid_path('102').exists())
            result = h.run('stop', job_id='101')
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertTrue(h.alive(pid2))
            result = h.run('stop', job_id='102')
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertFalse(h.alive(pid2))
            self.assertFalse(h.pid_path('102').exists())
            result = h.run('stop', job_id='102')
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(len(h.caffeinate_calls()), 2)

    def test_bad_battery_on_second_start_does_not_borrow_first_assertion(self):
        with PowerGuardHarness() as h:
            result = h.run('start', job_id='101', source='AC')
            self.assertEqual(result.returncode, 0, result.stderr)
            pid1 = h.read_pid('101')
            self.assertTrue(h.alive(pid1))
            self.assertEqual(len(h.wait_caffeinate_calls(1)), 1)
            result = h.run('start', job_id='102', source='battery', percent='10')
            self.assertNotEqual(result.returncode, 0)
            self.assertIn('below', result.stderr + h.log_file.read_text())
            self.assertIsNone(h.read_pid('102'))
            self.assertTrue(h.alive(pid1))
            self.assertEqual(len(h.caffeinate_calls()), 1)
            result = h.run('start', job_id='103', source='battery', percent='')
            self.assertNotEqual(result.returncode, 0)
            self.assertIsNone(h.read_pid('103'))
            self.assertTrue(h.alive(pid1))
            self.assertEqual(len(h.caffeinate_calls()), 1)
            result = h.run('start', job_id='101', source='battery', percent='10')
            self.assertNotEqual(result.returncode, 0)
            self.assertTrue(h.alive(pid1))
            result = h.run('start', job_id='101', source='AC')
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(h.read_pid('101'), pid1)
            self.assertEqual(len(h.caffeinate_calls()), 1)
            result = h.run('start', job_id='102', source='AC')
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertTrue(h.alive(h.read_pid('102')))
            self.assertEqual(len(h.wait_caffeinate_calls(2)), 2)
            for job in ('101', '102'):
                result = h.run('stop', job_id=job)
                self.assertEqual(result.returncode, 0, result.stderr)

    def test_unrelated_and_stale_pids_are_not_killed(self):
        with PowerGuardHarness() as h:
            unrelated = subprocess.Popen(['/bin/sleep', '60'])
            h.extra_pids.append(unrelated.pid)
            h.extra_procs.append(unrelated)
            h.write_pid('101', unrelated.pid,
                        h.process_start(unrelated.pid),
                        'nightly-power-guard-101-999-1')
            result = h.run('stop', job_id='101')
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertTrue(h.alive(unrelated.pid))
            self.assertFalse(h.pid_path('101').exists())
            h.write_pid('102', unrelated.pid,
                        h.process_start(unrelated.pid),
                        'nightly-power-guard-102-999-1')
            result = h.run('start', job_id='102')
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertTrue(h.alive(unrelated.pid))
            pid2 = h.read_pid('102')
            self.assertIsNotNone(pid2)
            self.assertNotEqual(pid2, unrelated.pid)
            self.assertTrue(h.alive(pid2))
            self.assertEqual(len(h.wait_caffeinate_calls(1)), 1)
            result = h.run('stop', job_id='102')
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertTrue(h.alive(unrelated.pid))
            self.assertFalse(h.alive(pid2))
            dead = subprocess.Popen(['/usr/bin/true'])
            dead.wait()
            h.write_pid('103', dead.pid, 'old start',
                        'nightly-power-guard-103-1-1')
            result = h.run('stop', job_id='103')
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertFalse(h.pid_path('103').exists())
            self.assertTrue(h.alive(unrelated.pid))
            direct = h.spawn_fake_caffeinate()
            self.assertEqual(len(h.wait_caffeinate_calls(2)), 2)
            h.write_pid('104', direct.pid,
                        h.process_start(direct.pid),
                        'nightly-power-guard-104-999-1')
            result = h.run('stop', job_id='104')
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertTrue(h.alive(direct.pid))
            self.assertFalse(h.pid_path('104').exists())
            result = h.run('stop', job_id='104')
            self.assertEqual(result.returncode, 0, result.stderr)

    def test_invalid_job_id_is_rejected_and_status_needs_no_job(self):
        with PowerGuardHarness() as h:
            for job_id in (None, '', '12a', '../1', '1/2', '1' * 21):
                result = h.run('start', job_id=job_id)
                self.assertNotEqual(result.returncode, 0, (job_id, result.stdout))
                result = h.run('stop', job_id=job_id)
                self.assertNotEqual(result.returncode, 0, (job_id, result.stdout))
            self.assertEqual(list(h.state_dir.glob('nightly-power-guard-*.pid')), [])
            self.assertEqual(h.caffeinate_calls(), [])
            result = h.run('status', job_id=None, source='battery', percent='55')
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertIn('source=battery battery=55% threshold=30%', result.stdout)
            self.assertEqual(h.caffeinate_calls(), [])


class RunnerScriptBehavior(unittest.TestCase):
    def test_power_guard_runs_only_for_scheduled_full_jobs(self):
        parsed = runner_config()
        self.assertEqual(len(parsed['runners']), 2)
        with tempfile.TemporaryDirectory(prefix='ci-runner-script-test-') as tmp:
            root = Path(tmp)
            calls = root / 'calls.log'
            fake_guard = root / 'nightly-power-guard'
            fake_guard.write_text(
                '#!/bin/sh\n'
                'echo "guard $*" >> "$CALL_LOG"\n'
                'exit "${GUARD_RC:-0}"\n')
            fake_guard.chmod(0o755)
            fake_colima = root / 'ci-colima-ensure'
            fake_colima.write_text(
                '#!/bin/sh\n'
                'echo "colima $*" >> "$CALL_LOG"\n'
                'exit 0\n')
            fake_colima.chmod(0o755)

            def transform(script):
                guard_path = re.search(
                    r'/nix/store/[0-9a-z]+-nightly-power-guard/bin/nightly-power-guard',
                    script)
                if guard_path:
                    script = script.replace(guard_path.group(0), str(fake_guard))
                return (script
                        .replace('/etc/profiles/per-user/weekenduo-ci/bin/nightly-power-guard',
                                 str(fake_guard))
                        .replace('/etc/profiles/per-user/weekenduo-ci/bin/ci-colima-ensure',
                                 str(fake_colima)))

            def run_script(script, source, e2e, extra_env=None):
                if calls.exists():
                    calls.unlink()
                env = os.environ.copy()
                env.update({
                    'CALL_LOG': str(calls),
                    'CI_PIPELINE_SOURCE': source,
                    'WD_CI_E2E': e2e,
                })
                if extra_env:
                    env.update(extra_env)
                result = subprocess.run(
                    ['/bin/bash', '-c', script], env=env,
                    capture_output=True, text=True, timeout=15)
                output = calls.read_text().splitlines() if calls.exists() else []
                return result, output

            for runner in parsed['runners']:
                pre = transform(runner['pre_build_script'])
                post = transform(runner['post_build_script'])
                result, output = run_script(pre, 'push', 'full')
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(len(output), 1, output)
                self.assertTrue(output[0].startswith('colima '), output)
                result, output = run_script(pre, 'schedule', 'smoke')
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertFalse(any(line.startswith('guard ') for line in output), output)
                result, output = run_script(pre, 'schedule', 'full')
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(output[0], 'guard start')
                self.assertTrue(output[1].startswith('colima '))
                result, output = run_script(pre, 'schedule', 'full', {'GUARD_RC': '1'})
                self.assertNotEqual(result.returncode, 0)
                self.assertEqual(output, ['guard start'])
                result, output = run_script(post, 'push', 'full')
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(output, [])
                result, output = run_script(post, 'schedule', 'smoke')
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(output, [])
                result, output = run_script(post, 'schedule', 'full')
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(output, ['guard stop'])
                result, output = run_script(post, 'schedule', 'full', {'GUARD_RC': '1', 'CI_JOB_ID': '102'})
                self.assertEqual(output, ['guard stop', 'guard stop'])
                self.assertIn('WARNING', result.stderr)
