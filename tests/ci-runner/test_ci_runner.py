"""Evaluate the Nix-managed headless CI user and daemon; never activate."""
import json
import os
from pathlib import Path
import signal
import subprocess
import sys
import tempfile
import time
import tomllib
import unittest

ROOT = Path(__file__).resolve().parents[2]
GUARD_SCRIPT = ROOT / 'darwin' / 'ci-colima-ensure.sh'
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
        self.assertIn('/run/secrets/rendered/gitlab-runner-config', copy['script'])
        self.assertIn('/Users/weekenduo-ci/.gitlab-runner/config.toml', copy['script'])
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
        self.assertEqual(template['path'], '/Users/weekenduo-ci/.gitlab-runner/config.toml')
        self.assertEqual(template['owner'], 'weekenduo-ci')
        self.assertEqual(template['mode'], '0600')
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
        self.assertIn('/Users/weekenduo-ci/.gitlab-runner', value['postActivation'])
        self.assertLess(value['postActivation'].index('install -d'),
                        value['postActivation'].index('sops-install-secrets'))
        self.assertIn(AGE_RECIPIENT, (ROOT / '.sops.yaml').read_text())

    def test_config_daemon_restarts_runner_only_when_config_changes(self):
        script = enabled('config.launchd.daemons."local.weekenduo-ci-config".script')
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            secret = root / 'run' / 'secrets' / 'rendered' / 'gitlab-runner-config'
            secret.parent.mkdir(parents=True)
            secret.write_text('first config\n')
            config = root / 'Users' / 'weekenduo-ci' / '.gitlab-runner' / 'config.toml'
            config.parent.mkdir(parents=True)
            calls = root / 'launchctl.log'
            launchctl = root / 'bin' / 'launchctl'
            launchctl.parent.mkdir()
            launchctl.write_text(f'#!/bin/sh\necho "$*" >> "{calls}"\n')
            launchctl.chmod(0o755)
            transformed = (script
                           .replace(' -o weekenduo-ci -g staff', '')
                           .replace('/run/secrets/rendered/gitlab-runner-config', str(secret))
                           .replace('/Users/weekenduo-ci/.gitlab-runner', str(config.parent))
                           .replace('/bin/launchctl', str(launchctl)))
            for _ in range(2):
                subprocess.run(['/bin/bash', '-c', transformed], check=True)
            self.assertEqual(config.read_text(), 'first config\n')
            self.assertEqual(calls.read_text().splitlines(),
                             ['kickstart -k system/org.nixos.local.weekenduo-ci-runner'])
            secret.write_text('second config\n')
            subprocess.run(['/bin/bash', '-c', transformed], check=True)
            self.assertEqual(config.read_text(), 'second config\n')
            self.assertEqual(len(calls.read_text().splitlines()), 2)

    def test_disabled_rebuild_removes_only_the_old_user_agent(self):
        value = disabled('config.system.activationScripts.postActivation.text')
        self.assertIn('org.nixos.local.weekenduo-ci-runner', value)
        self.assertIn('org.nixos.local.weekenduo-ci-config', value)
        self.assertIn('org.nixos.local.weekenduo-ci-wake', value)
        self.assertIn('bootout', value)
        self.assertIn('pmset repeat cancel', value)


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
            ['/usr/bin/lockf', '-k', '-t', '0', str(self.lock), '/bin/true'],
            capture_output=True)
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
