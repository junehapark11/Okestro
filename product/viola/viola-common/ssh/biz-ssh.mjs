import {
  spawn,
} from 'node:child_process';
import {
  chmodSync,
  createReadStream,
  existsSync,
  mkdirSync,
  readdirSync,
  rmSync,
  writeFileSync,
} from 'node:fs';
import {
  tmpdir,
} from 'node:os';
import {
  join,
} from 'node:path';
import {
  platform,
  stderr,
  stdin,
  stdout,
} from 'node:process';

import {
  color,
  LINE_WIDTH,
} from '../../../../common/utils/ui.mjs';

const DIVIDER = '─'.repeat(LINE_WIDTH);
const SSH_HOST_ALIAS = 'viola-biz';

export const BIZ_SSH_KEYS = [
  'BIZ_SSH_HOST',
  'BIZ_SSH_USER',
  'BIZ_SSH_PORT',
  'BIZ_TOOL_ROOT',
  'PIPELINE_LOCAL_TOOL_SRC',
];

const OPTIONAL_KEYS = [
  'BIZ_SSH_CONTROL_DIR',
  'BIZ_SSH_EXTRA_OPTS',
  'PIPELINE_BIZ_SSH_CONTROL_PERSIST',
];

const DISPLAY_DEFAULTS = {
  BIZ_SSH_USER: 'root',
  BIZ_SSH_PORT: '22',
};

const state = {
  controlDir: '',
  controlPath: '',
  configFile: '',
  rsyncWrapper: '',
  stamp: '',
  masterActive: false,
};

let activeInput = null;

export function setInteractiveInput(input) {
  activeInput = input;
}

/*
 * readline이 raw 모드로 stdin을 잡고 있으면 ssh 비밀번호·원격 read 입력이 메뉴 쪽으로 새므로
 * 자식 프로세스가 끝날 때까지 터미널을 넘겨준다.
 */
function withTerminal(fn) {
  const input = activeInput;
  const raw = Boolean(stdin.isTTY && stdin.isRaw);

  input?.pause();

  if (raw) {
    stdin.setRawMode(false);
  }

  return Promise.resolve()
    .then(fn)
    .finally(() => {
      if (raw) {
        stdin.setRawMode(true);
      }

      input?.resume();
    });
}

export function readBizSshSettings(environment) {
  const values = environment.loadEnv().values;
  const settings = {};

  for (const key of [
    ...BIZ_SSH_KEYS,
    ...OPTIONAL_KEYS,
  ]) {
    settings[key] = String(values[key] ?? '').trim();
  }

  for (const [key, fallback] of Object.entries(DISPLAY_DEFAULTS)) {
    if (!settings[key]) {
      settings[key] = fallback;
    }
  }

  return settings;
}

function sshPath(value) {
  return value.replaceAll('\\', '/');
}

function configStamp(settings) {
  return `${settings.BIZ_SSH_USER}@${settings.BIZ_SSH_HOST}:${settings.BIZ_SSH_PORT}`;
}

function resolveControlDir(settings, override = '') {
  return override
    || settings.BIZ_SSH_CONTROL_DIR
    || join(tmpdir(), 'viola-ssh-control');
}

function tryChmod(path, mode) {
  try {
    chmodSync(path, mode);
  } catch {
    // Windows에서는 Unix 권한 변경이 거절될 수 있다.
  }
}

function splitExtraOpts(value) {
  return String(value ?? '')
    .trim()
    .split(/\s+/)
    .filter(Boolean);
}

function resetSshState() {
  state.controlPath = '';
  state.configFile = '';
  state.rsyncWrapper = '';
  state.stamp = '';
  state.masterActive = false;
}

function ensureSshConfig(settings, overrideDir = '') {
  if (!settings.BIZ_SSH_HOST) {
    return false;
  }

  const stamp = configStamp(settings);

  if (state.stamp && state.stamp !== stamp) {
    state.masterActive = false;
    state.stamp = '';
  }

  if (
    state.masterActive
    && state.configFile
    && existsSync(state.configFile)
    && state.rsyncWrapper
    && existsSync(state.rsyncWrapper)
    && state.stamp === stamp
  ) {
    return true;
  }

  const controlDir = resolveControlDir(settings, overrideDir);
  const user = settings.BIZ_SSH_USER || 'root';
  const port = settings.BIZ_SSH_PORT || '22';
  const persist = settings.PIPELINE_BIZ_SSH_CONTROL_PERSIST || '1800';
  const extra = settings.BIZ_SSH_EXTRA_OPTS || '';
  const safeHost = settings.BIZ_SSH_HOST.replaceAll('.', '_');
  const controlPath = join(
    controlDir,
    `cm-${user}-${safeHost}-${port}.sock`,
  );
  const configFile = join(controlDir, 'viola-biz.sshconfig');
  const wrapperName = platform === 'win32'
    ? 'rsync-ssh.cmd'
    : 'rsync-ssh.sh';
  const wrapper = join(controlDir, wrapperName);
  const configPath = sshPath(configFile);
  const socketPath = sshPath(controlPath);

  mkdirSync(controlDir, { recursive: true });
  tryChmod(controlDir, 0o700);

  writeFileSync(
    configFile,
    [
      `Host ${SSH_HOST_ALIAS}`,
      `  HostName ${settings.BIZ_SSH_HOST}`,
      `  User ${user}`,
      `  Port ${port}`,
      '  ControlMaster auto',
      `  ControlPath ${socketPath}`,
      `  ControlPersist ${persist}`,
      '  ServerAliveInterval 30',
      '  ServerAliveCountMax 3',
      '',
    ].join('\n'),
    'utf8',
  );
  tryChmod(configFile, 0o600);

  const wrapperBody = platform === 'win32'
    ? `@echo off\r\nssh -F "${configPath}" ${extra} %*\r\n`
    : `#!/bin/sh\nexec ssh -F '${configFile.replaceAll("'", `'\\''`)}' ${extra} "$@"\n`;

  writeFileSync(wrapper, wrapperBody, 'utf8');
  tryChmod(wrapper, 0o700);

  state.controlDir = controlDir;
  state.controlPath = controlPath;
  state.configFile = configFile;
  state.rsyncWrapper = wrapper;
  state.stamp = stamp;
  return true;
}

function spawnQuiet(command, args, inherit) {
  return new Promise(resolve => {
    const child = spawn(command, args, {
      stdio: inherit ? 'inherit' : 'ignore',
      windowsHide: !inherit,
    });

    child.on('error', error => {
      resolve({
        code: 1,
        missing: error.code === 'ENOENT',
      });
    });
    child.on('exit', code => {
      resolve({
        code: code ?? 1,
        missing: false,
      });
    });
  });
}

function runSession(command, args, inherit) {
  return inherit
    ? withTerminal(() => spawnQuiet(command, args, true))
    : spawnQuiet(command, args, false);
}

function sshArgs(settings, extraArgs) {
  const extra = splitExtraOpts(settings.BIZ_SSH_EXTRA_OPTS);

  if (state.configFile && existsSync(state.configFile)) {
    return [
      '-F',
      state.configFile,
      ...extra,
      ...extraArgs,
    ];
  }

  return [
    ...extra,
    ...extraArgs,
  ];
}

function hasStaleSocket() {
  if (state.controlPath && existsSync(state.controlPath)) {
    return true;
  }

  if (!state.controlDir || !existsSync(state.controlDir)) {
    return false;
  }

  return readdirSync(state.controlDir).some(name => (
    name.startsWith('cm-') && name.includes('.sock')
  ));
}

function removeSockets() {
  if (state.controlPath && existsSync(state.controlPath)) {
    rmSync(state.controlPath, { force: true });
  }

  if (!state.controlDir || !existsSync(state.controlDir)) {
    return;
  }

  for (const name of readdirSync(state.controlDir)) {
    if (name.startsWith('cm-') && name.includes('.sock')) {
      rmSync(`${state.controlDir}/${name}`, { force: true });
    }
  }
}

export async function closeBizSshSession(settings = {}) {
  if (state.configFile && existsSync(state.configFile)) {
    await runSession('ssh', sshArgs(settings, [
      '-O',
      'exit',
      SSH_HOST_ALIAS,
    ]), false);
  }

  removeSockets();
  resetSshState();
}

export async function openBizSshSession(settings, controlDir = '') {
  if (!settings.BIZ_SSH_HOST) {
    stdout.write(
      `\n${color.red}❌ BIZ_SSH_HOST 가 비어 있습니다. .env 를 확인하세요.${color.reset}\n`,
    );
    return false;
  }

  if (controlDir) {
    settings.BIZ_SSH_CONTROL_DIR = controlDir;
  } else if (!settings.BIZ_SSH_CONTROL_DIR) {
    settings.BIZ_SSH_CONTROL_DIR = resolveControlDir(settings);
  }

  if (!ensureSshConfig(settings, controlDir)) {
    stdout.write(
      `\n${color.red}❌ SSH config 생성 실패${color.reset}\n`,
    );
    return false;
  }

  const persist = settings.PIPELINE_BIZ_SSH_CONTROL_PERSIST || '1800';
  const check = await runSession(
    'ssh',
    sshArgs(settings, ['-O', 'check', SSH_HOST_ALIAS]),
    false,
  );

  if (check.missing) {
    stdout.write(
      `\n${color.red}❌ ssh 명령을 찾을 수 없습니다.${color.reset}\n`,
    );
    return false;
  }

  if (check.code === 0) {
    const probe = await runSession(
      'ssh',
      sshArgs(settings, [SSH_HOST_ALIAS, 'true']),
      false,
    );

    if (probe.code === 0) {
      state.masterActive = true;
      return true;
    }
  }

  state.masterActive = false;

  if (hasStaleSocket()) {
    stdout.write(
      `\n${color.yellow}⚠️ 이전 SSH ControlMaster 소켓을 정리합니다.${color.reset}\n`,
    );
    await runSession(
      'ssh',
      sshArgs(settings, ['-O', 'exit', SSH_HOST_ALIAS]),
      false,
    );
    removeSockets();
  }

  stdout.write(`${DIVIDER}\n\n`);
  stdout.write('🔹 Biz-cluster SSH (ControlMaster)\n');
  stdout.write(
    `   ${color.yellow}비밀번호 인증 시 최초 연결에서 1회만 입력합니다. 이후 연결에서는 재사용합니다.${color.reset}\n\n`,
  );

  const opened = await runSession(
    'ssh',
    sshArgs(settings, [
      '-o',
      'ControlMaster=yes',
      '-o',
      `ControlPersist=${persist}`,
      '-Nf',
      SSH_HOST_ALIAS,
    ]),
    true,
  );

  if (opened.missing) {
    stdout.write(
      `\n${color.red}❌ ssh 명령을 찾을 수 없습니다.${color.reset}\n`,
    );
    return false;
  }

  if (opened.code !== 0) {
    resetSshState();
    stdout.write(
      `\n${color.red}❌ SSH ControlMaster 연결 실패${color.reset}\n`,
    );
    return false;
  }

  state.masterActive = true;
  const confirmed = await runSession(
    'ssh',
    sshArgs(settings, ['-O', 'check', SSH_HOST_ALIAS]),
    false,
  );

  if (confirmed.code !== 0) {
    state.masterActive = false;
    stdout.write(
      `\n${color.yellow}⚠️ ControlMaster 확인 실패 — 이후 명령이 비밀번호를 다시 물어볼 수 있습니다.${color.reset}\n`,
    );
  }

  stdout.write('\n');
  return true;
}

export function shq(value) {
  return `'${String(value).replaceAll("'", `'\\''`)}'`;
}

function bizSshTarget(settings) {
  if (!settings.BIZ_SSH_HOST) {
    const error = new Error(
      'BIZ_SSH_HOST 가 .env 에 설정되어 있지 않습니다.',
    );
    error.code = 'BIZ_SSH_HOST';
    throw error;
  }

  return `${settings.BIZ_SSH_USER}@${settings.BIZ_SSH_HOST}`;
}

function runLocal(command, args, {
  capture = false,
  inputPath = '',
} = {}) {
  return withTerminal(() => new Promise(resolve => {
    let output = '';
    const child = spawn(command, args, {
      stdio: [
        inputPath ? 'pipe' : 'inherit',
        'pipe',
        'pipe',
      ],
    });

    child.stdout.on('data', chunk => {
      if (capture) {
        output += chunk.toString();
        return;
      }

      stdout.write(chunk);
    });
    child.stderr.on('data', chunk => {
      stderr.write(chunk);
    });

    if (inputPath) {
      createReadStream(inputPath).pipe(child.stdin);
    }

    child.on('error', error => {
      resolve({
        code: 1,
        missing: error.code === 'ENOENT',
        stdout: output,
      });
    });
    child.on('close', code => {
      resolve({
        code: code ?? 1,
        missing: false,
        stdout: output,
      });
    });
  }));
}

function reportMissing(result, command) {
  if (result.missing) {
    stdout.write(
      `\n${color.red}❌ ${command} 명령을 찾을 수 없습니다.${color.reset}\n`,
    );
  }
}

function connectionArgs(settings) {
  const extra = splitExtraOpts(settings.BIZ_SSH_EXTRA_OPTS);

  if (state.configFile && existsSync(state.configFile)) {
    return {
      ssh: [
        '-F',
        state.configFile,
        ...extra,
        SSH_HOST_ALIAS,
      ],
      scp: [
        '-F',
        state.configFile,
        ...extra,
      ],
      target: SSH_HOST_ALIAS,
    };
  }

  return {
    ssh: [
      ...extra,
      '-p',
      settings.BIZ_SSH_PORT || '22',
      bizSshTarget(settings),
    ],
    scp: [
      ...extra,
      '-P',
      settings.BIZ_SSH_PORT || '22',
    ],
    target: bizSshTarget(settings),
  };
}

async function invokeSsh(settings, remoteCommand, {
  tty = false,
  capture = false,
  inputPath = '',
} = {}) {
  ensureSshConfig(settings);
  const connection = connectionArgs(settings);
  const result = await runLocal(
    'ssh',
    [
      ...(tty ? ['-tt'] : []),
      ...connection.ssh,
      remoteCommand,
    ],
    {
      capture,
      inputPath,
    },
  );

  reportMissing(result, 'ssh');
  return result;
}

export async function runBizBash(settings, command) {
  const result = await invokeSsh(settings, `bash -lc ${shq(command)}`);
  return result.code;
}

export async function runBizBashTty(settings, command) {
  const result = await invokeSsh(settings, `bash -lc ${shq(command)}`, {
    tty: true,
  });
  return result.code;
}

export function captureBizBash(settings, command) {
  return invokeSsh(settings, `bash -lc ${shq(command)}`, {
    capture: true,
  });
}

export async function copyToBiz(settings, localFile, remotePath) {
  if (!existsSync(localFile)) {
    stdout.write(
      `\n${color.red}❌ 파일이 없습니다: ${localFile}${color.reset}\n`,
    );
    return 1;
  }

  ensureSshConfig(settings);
  const connection = connectionArgs(settings);
  const result = await runLocal('scp', [
    '-q',
    ...connection.scp,
    localFile,
    `${connection.target}:${remotePath}`,
  ]);

  reportMissing(result, 'scp');
  return result.code;
}

export async function syncToBiz(settings, localFile, remoteDir) {
  ensureSshConfig(settings);

  if (state.rsyncWrapper && existsSync(state.rsyncWrapper)) {
    const connection = connectionArgs(settings);
    const result = await runLocal('rsync', [
      '-az',
      '-e',
      state.rsyncWrapper,
      localFile,
      `${connection.target}:${remoteDir}/`,
    ]);

    if (!result.missing) {
      return result.code;
    }
  }

  return copyToBiz(settings, localFile, `${remoteDir}/`);
}
