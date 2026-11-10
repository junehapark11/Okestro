import {
  createWriteStream,
  existsSync,
  mkdtempSync,
  readdirSync,
  rmSync,
  statSync,
  writeFileSync,
} from 'node:fs';
import {
  mkdir,
} from 'node:fs/promises';
import {
  tmpdir,
} from 'node:os';
import {
  basename,
  dirname,
  join,
  relative,
  resolve,
} from 'node:path';
import {
  stderr,
  stdout,
} from 'node:process';
import {
  fileURLToPath,
} from 'node:url';

import {
  formatLogTimestamp,
  stripAnsi,
} from '../../../../common/logging/scenario-log.mjs';
import {
  color,
  LINE_WIDTH,
} from '../../../../common/utils/ui.mjs';
import {
  BIZ_SSH_KEYS,
  captureBizBash,
  closeBizSshSession,
  copyToBiz,
  openBizSshSession,
  readBizSshSettings,
  runBizBash,
  runBizBashTty,
  setInteractiveInput,
  shq,
  syncToBiz,
} from './biz-ssh.mjs';

const DIVIDER = '─'.repeat(LINE_WIDTH);
const HARBOR_DIR = fileURLToPath(new URL('../harbor-image-push/', import.meta.url));
const PUSH_SCRIPTS = [
  'docker-image-push.sh',
  'helm-push.sh',
];
const HARBOR_CANCEL_RC = 75;
const LOCAL_SCAN_DEPTH = 3;

function sleep(ms) {
  return new Promise(done => {
    setTimeout(done, ms);
  });
}

function section(title) {
  stdout.write(`${DIVIDER}\n\n`);
  stdout.write(`🔹 ${title}\n\n`);
}

function warn(message) {
  stdout.write(`${color.yellow}${message}${color.reset}\n`);
}

function fail(message) {
  stdout.write(`${color.red}${message}${color.reset}\n`);
}

function remoteRoot(settings) {
  return (settings.BIZ_TOOL_ROOT || '/tmp/bqa').replace(/\/+$/, '');
}

function harborHost(value) {
  return String(value ?? '')
    .trim()
    .replace(/^https?:\/\//i, '')
    .split('/')[0];
}

function printPushSettings(settings) {
  for (const key of BIZ_SSH_KEYS) {
    stdout.write(`   ${key}=${settings[key]}\n`);
  }
}

async function promptInline(
  input,
  label,
  {
    current = '',
    required = false,
    emptyMessage = '값을 입력하세요.',
  } = {},
) {
  const hint = current
    ? ` (Enter=현재: ${current})`
    : '';

  while (true) {
    const answer = (await input.question(
      `   ${label}${hint} > `,
    )).trim();

    if (answer) {
      return answer;
    }

    if (current || !required) {
      return current;
    }

    stdout.write(
      `\n${color.yellow}⚠️ ${emptyMessage}${color.reset}\n`,
    );
    await sleep(1000);
  }
}

async function promptDirectSettings(input, environment) {
  const current = readBizSshSettings(environment);

  stdout.write('\n');
  stdout.write(`${DIVIDER}\n`);
  stdout.write('\n');
  stdout.write('🔹 Biz-cluster SSH 정보 (.env)\n');
  stdout.write('\n');
  printPushSettings(current);
  stdout.write('\n');

  const host = await promptInline(
    input,
    '[1/5] Biz-cluster Master 1 서버 IP',
    {
      current: current.BIZ_SSH_HOST,
      required: true,
      emptyMessage: 'IP를 입력하세요.',
    },
  );
  const user = await promptInline(
    input,
    '[2/5] SSH 사용자',
    {
      current: current.BIZ_SSH_USER || 'root',
    },
  );
  const port = await promptInline(
    input,
    '[3/5] SSH 포트',
    {
      current: current.BIZ_SSH_PORT || '22',
    },
  );
  const localSrc = await promptInline(
    input,
    '[4/5] Viola Image tar.gz 파일이 위치한 경로',
    {
      current: current.PIPELINE_LOCAL_TOOL_SRC,
      required: true,
    },
  );
  const toolRoot = await promptInline(
    input,
    '[5/5] Biz-cluster 서버 반입 경로',
    {
      current: current.BIZ_TOOL_ROOT || '/tmp/bqa',
    },
  );

  environment.updateEnv({
    BIZ_SSH_HOST: host,
    BIZ_SSH_USER: user,
    BIZ_SSH_PORT: port,
    PIPELINE_LOCAL_TOOL_SRC: localSrc,
    BIZ_TOOL_ROOT: toolRoot,
  }, ['viola']);

  stdout.write(
    `\n${color.green}✅ 설정이 .env 파일에 저장되었습니다.${color.reset}\n`,
  );
}

function fileStamp(date) {
  return formatLogTimestamp(date)
    .replace(' ', '_')
    .replaceAll(':', '-');
}

function stripControls(text) {
  return stripAnsi(text)
    .replace(/\x1b\[[0-9;?]*[A-Za-z]/g, '')
    .replace(/\x1b\][^\x07]*(?:\x07|\x1b\\)/g, '')
    .replace(/\x1b[()][A-Za-z0-9]/g, '')
    .replace(/\r/g, '');
}

function chunkText(chunk, encoding) {
  if (typeof chunk === 'string') {
    return chunk;
  }

  const encodingName = typeof encoding === 'string'
    ? encoding
    : 'utf8';

  return Buffer.from(chunk).toString(encodingName);
}

async function openPipelineLog(rootDir) {
  const date = new Date();
  const directory = resolve(rootDir, 'log/viola/pipeline');
  const filePath = resolve(
    directory,
    `docker-helm_${fileStamp(date)}.log`,
  );

  await mkdir(directory, {
    recursive: true,
  });

  const stream = createWriteStream(filePath, {
    flags: 'w',
  });

  return {
    filePath,
    write(text) {
      stream.write(stripControls(text));
    },
    close() {
      return new Promise((resolveClose, reject) => {
        stream.end(() => {
          resolveClose(filePath);
        });
        stream.on('error', reject);
      });
    },
  };
}

/*
 * 화면 출력을 그대로 두고 같은 내용을 로그 파일에도 남긴다.
 * 입력값은 readline이 화면에 다시 그려 주므로 따로 기록하지 않는다.
 */
function capturePipelineOutput(session) {
  const originalStdout = stdout.write;
  const originalStderr = stderr.write;
  let muted = false;

  function tee(original, stream) {
    return function write(chunk, encoding, callback) {
      if (!muted) {
        session.write(chunkText(chunk, encoding));
      }

      return original.call(stream, chunk, encoding, callback);
    };
  }

  stdout.write = tee(originalStdout, stdout);
  stderr.write = tee(originalStderr, stderr);

  return {
    mute(fn) {
      muted = true;

      try {
        return fn();
      } finally {
        muted = false;
      }
    },
    restore() {
      stdout.write = originalStdout;
      stderr.write = originalStderr;
    },
  };
}

function printStepHeader(showTitle, current) {
  showTitle();
  stdout.write('\n ▶ Docker·Helm 이미지 Push\n\n');
  stdout.write('🔹 진행 단계\n\n');

  const steps = [
    'Deploy → Biz 복사',
    'Biz 압축 해제 및 배치',
    'Harbor Push',
  ];

  steps.forEach((label, index) => {
    const step = index + 1;
    const marker = step === current ? '   ▶ ' : '     ';
    const done = step < current ? '  [완료]' : '';
    stdout.write(`${marker}[${step}] ${label}${done}\n`);
  });
}

function printImagePushPrecheck(showTitle) {
  showTitle();
  stdout.write('\n▶ Docker·Helm 이미지 Push > 진행 전 확인\n');
  stdout.write('\n');
  stdout.write('   ℹ️ 아래의 기준을 충족한 뒤 진행하세요.\n');
  stdout.write('\n');
  stdout.write('   1. Deploy 서버에서 Biz-cluster 서버로 SSH 접속 가능\n');
  stdout.write('   2. Deploy 서버에 자동화 툴 반입 완료\n');
  stdout.write('   3. Deploy 서버에 Docker/Helm 이미지 반입 완료\n');
  stdout.write('\n');
  stdout.write('   [y] 확인 완료 — 계속 진행\n');
  stdout.write('   [q] 취소\n');
  stdout.write('\n');
}

function printCopyStep(showTitle, settings) {
  printStepHeader(showTitle, 1);
  section('Deploy → Biz 파일 및 이미지 복사');
  stdout.write(
    '   ℹ️ Deploy 서버의 Docker/Helm 이미지와 Harbor 이미지 등록 스크립트를 Biz-cluster 서버로 복사합니다.\n',
  );
  stdout.write('\n');
  section('현재 설정 (.env)');

  printPushSettings(settings);

  stdout.write('\n');
  stdout.write('   [1] 현재 설정 사용\n');
  stdout.write('   [2] 직접 입력\n');
  stdout.write('\n');
  stdout.write('   [b] 뒤로가기\n');
  stdout.write('\n');
}

async function pause(input) {
  await input.question('[Enter] 계속 진행');
}

async function confirmPrecheck(input, showTitle) {
  while (true) {
    printImagePushPrecheck(showTitle);

    const answer = (await input.question(
      '선택 (y / q / Enter=y) > ',
    )).trim().toLowerCase();

    if (answer === '' || answer === 'y') {
      return true;
    }

    if (answer === 'q') {
      stdout.write(
        `\n${color.red}❌ 취소되었습니다.${color.reset}\n`,
      );
      await sleep(1000);
      return false;
    }

    stdout.write(
      `\n${color.yellow}⚠️ y 또는 q 중에서 선택하세요.${color.reset}\n`,
    );
    await sleep(1000);
  }
}

/* --- [1] Deploy → Biz 복사 --- */

function collectArchives(base, depth = 0, found = []) {
  if (depth > LOCAL_SCAN_DEPTH) {
    return found;
  }

  let entries;

  try {
    entries = readdirSync(base, { withFileTypes: true });
  } catch {
    return found;
  }

  for (const entry of entries) {
    if (entry.name.startsWith('.') || entry.name === 'node_modules') {
      continue;
    }

    const path = join(base, entry.name);

    if (entry.isDirectory()) {
      collectArchives(path, depth + 1, found);
    } else if (entry.name.endsWith('.tar.gz')) {
      found.push(path);
    }
  }

  return found.sort();
}

function parseSelection(raw, total) {
  const text = raw.trim().toLowerCase().replace(/[\s,]+/g, ',').replace(/^,|,$/g, '');

  if (!text || text === '0') {
    return [];
  }

  if (text === 'a' || text === 'all') {
    return Array.from({ length: total }, (_, index) => index);
  }

  const picked = new Set();

  for (const part of text.split(',')) {
    const range = part.match(/^(\d+)-(\d+)$/);

    if (range) {
      let from = Number(range[1]);
      let to = Number(range[2]);

      if (from > to) {
        [from, to] = [to, from];
      }

      for (let value = from; value <= to; value += 1) {
        if (value >= 1 && value <= total) {
          picked.add(value - 1);
        }
      }
    } else if (/^\d+$/.test(part)) {
      const value = Number(part);

      if (value >= 1 && value <= total) {
        picked.add(value - 1);
      }
    }
  }

  return [...picked];
}

async function selectLocalArchives(input, sourceDir) {
  stdout.write('\n');
  section('복사할 Docker/Helm 이미지 파일 선택 (.tar.gz)');

  if (!existsSync(sourceDir) || !statSync(sourceDir).isDirectory()) {
    fail(`❌ 디렉터리가 없습니다: ${sourceDir}`);
    return null;
  }

  const archives = collectArchives(sourceDir);

  if (archives.length === 0) {
    fail(`❌ .tar.gz 파일이 없습니다: ${sourceDir}`);
    return null;
  }

  stdout.write(`   경로 : ${sourceDir}\n\n`);
  archives.forEach((path, index) => {
    const label = relative(sourceDir, path).replaceAll('\\', '/');
    stdout.write(`   [${index + 1}] ${label}\n`);
  });
  stdout.write('\n');

  while (true) {
    const answer = await input.question(
      `선택 (1~${archives.length} / a=전체 / 예: 1,3 또는 1-2) > `,
    );
    const picked = parseSelection(answer, archives.length);

    if (picked.length > 0) {
      return picked.map(index => archives[index]);
    }

    warn(`⚠️ 1~${archives.length} 번호 또는 a 중에서 선택하세요.`);
  }
}

async function copyArchivesToBiz(settings, files) {
  const target = remoteRoot(settings);

  stdout.write('\n');
  section('Deploy → Biz 복사');
  stdout.write('   📂 복사 대상\n');

  for (const file of files) {
    stdout.write(`   ${basename(file)}\n`);
  }

  for (const name of PUSH_SCRIPTS) {
    stdout.write(`   ${name}\n`);
  }

  stdout.write('\n');
  stdout.write(`⏳ Biz-cluster (${target})로 복사 중...\n\n`);

  if (await runBizBash(settings, `mkdir -p ${shq(target)}`) !== 0) {
    fail(`❌ Biz-cluster에 ${target} 경로를 만들지 못했습니다.`);
    return false;
  }

  for (const file of files) {
    if (await syncToBiz(settings, file, target) !== 0) {
      fail(`❌ 복사 실패: ${file}`);
      return false;
    }
  }

  if (!await copyPushScripts(settings)) {
    return false;
  }

  stdout.write(`${color.green}✅ Deploy → Biz 복사 완료${color.reset}\n\n`);
  return true;
}

async function stepCopy(input, showTitle, environment) {
  while (true) {
    let settings = readBizSshSettings(environment);
    printCopyStep(showTitle, settings);

    const answer = (await input.question(
      '선택 (1 / 2 / Enter=1 / b) > ',
    )).trim().toLowerCase();
    const choice = answer === '' ? '1' : answer;

    if (choice === 'b') {
      return 'back';
    }

    if (choice === '2') {
      await closeBizSshSession(settings);
      await promptDirectSettings(input, environment);
      settings = readBizSshSettings(environment);
    } else if (choice === '1') {
      if (
        !settings.BIZ_SSH_HOST
        && !settings.BIZ_TOOL_ROOT
        && !settings.PIPELINE_LOCAL_TOOL_SRC
      ) {
        stdout.write(
          `\n${color.yellow}⚠️ 설정된 값이 없습니다. [2] 직접 입력으로 설정해 주세요.${color.reset}\n`,
        );
        await sleep(2000);
        continue;
      }

      if (!settings.BIZ_SSH_HOST) {
        stdout.write(
          `\n${color.red}❌ BIZ_SSH_HOST 가 비어 있어 저장값을 쓸 수 없습니다. [2] 직접 입력으로 설정해 주세요.${color.reset}\n`,
        );
        await sleep(2000);
        continue;
      }

      stdout.write(
        `\n✅ 현재 설정 사용 : ${settings.BIZ_SSH_USER}@${settings.BIZ_SSH_HOST}:${settings.BIZ_SSH_PORT}\n\n`,
      );
    } else {
      stdout.write(
        `\n${color.yellow}⚠️ 1, 2 또는 b 중에서 선택하세요.${color.reset}\n`,
      );
      await sleep(1000);
      continue;
    }

    if (!await openBizSshSession(settings)) {
      stdout.write('ℹ️ SSH 미연결 — 이미 Biz에 반입된 경우 아래 복사 확인에서 Enter로 건너뛸 수 있습니다.\n');
      warn('⚠️ 이후 압축 해제·Harbor 단계에는 SSH 연결이 필요합니다.');
      stdout.write('\n');
    }

    section('복사 확인');
    stdout.write(`   대상 서버 : ${settings.BIZ_SSH_HOST}\n`);
    stdout.write(`   대상 경로 : ${remoteRoot(settings)}\n`);
    stdout.write(`   원본 경로 : ${settings.PIPELINE_LOCAL_TOOL_SRC}\n`);
    stdout.write('\n');
    stdout.write('   ℹ️ 이미 반입되었거나 수동 복사를 완료한 경우 건너뛰세요.\n\n');

    const copy = (await input.question(
      '   Biz-cluster로 복사하시겠습니까? (y=복사 / Enter=건너뛰기) > ',
    )).trim().toLowerCase();

    if (copy !== 'y') {
      stdout.write('ℹ️ 반입 단계를 건너뜁니다.\n');
      await sleep(2000);
      return 'next';
    }

    const files = await selectLocalArchives(input, settings.PIPELINE_LOCAL_TOOL_SRC);

    if (files && await copyArchivesToBiz(settings, files)) {
      await sleep(2000);
      return 'next';
    }

    await pause(input);
  }
}

/* --- [2] Biz 압축 해제 및 배치 --- */

async function readArchivePick(input, total) {
  while (true) {
    const answer = (await input.question(
      `Docker/Helm 이미지 선택 (0 / 1~${total} / b / Enter=0) > `,
    )).trim().toLowerCase();
    const value = answer === '' ? '0' : answer;

    if (value === 'b') {
      return 'back';
    }

    if (/^\d+$/.test(value) && Number(value) <= total) {
      return Number(value);
    }

    warn(`⚠️ 번호 하나만 입력하세요. (0, 1~${total} 또는 b)`);
  }
}

async function stepExtract(input, showTitle, environment) {
  const settings = readBizSshSettings(environment);
  const root = remoteRoot(settings);

  printStepHeader(showTitle, 2);
  section('Biz 압축 해제 및 배치');
  stdout.write(`   ℹ️ Biz-cluster 서버의 ${root} 아래 파일 목록을 조회합니다.\n`);
  stdout.write(`      압축 해제 후 ${root}/images/docker·helm 으로 이미지를 배치합니다.\n\n`);
  stdout.write('⏳ Biz-cluster 서버에서 파일 목록 조회 중...\n');

  const listed = await captureBizBash(
    settings,
    `find ${shq(root)} -maxdepth 1 -type f -name '*.tar.gz' 2>/dev/null | sort`,
  );

  if (listed.code !== 0) {
    fail('❌ 압축파일 목록 조회 실패');
    await pause(input);
    return 'back';
  }

  const archives = listed.stdout
    .split(/\r?\n/)
    .map(line => line.trim())
    .filter(Boolean);

  if (archives.length === 0) {
    warn(`⚠️ ${root} 아래에 .tar.gz 가 없습니다. [1] 파일 반입 단계를 확인하세요.`);
    await pause(input);
    return 'back';
  }

  section('압축 해제할 파일 선택 (.tar.gz)');
  stdout.write(`   경로 : ${root}\n\n`);
  archives.forEach((path, index) => {
    const label = path.startsWith(`${root}/`)
      ? path.slice(root.length + 1)
      : path;
    stdout.write(`   [${index + 1}] ${label}\n`);
  });
  stdout.write('\n');
  stdout.write('   ℹ️ Docker/Helm 이미지 파일에 해당하는 번호를 선택하세요. (복수 번호·구간 입력 불가)\n\n');
  stdout.write('   [0] 건너뛰기\n');
  stdout.write('   [b] 뒤로가기\n\n');

  const pick = await readArchivePick(input, archives.length);

  if (pick === 'back') {
    return 'back';
  }

  if (pick === 0) {
    const ready = await runBizBash(
      settings,
      `test -d ${shq(`${root}/images/docker`)}`,
    );

    if (ready === 0) {
      stdout.write(`ℹ️ 압축 해제를 건너뜀 — ${root}/images 에 이미지가 이미 배치되어 있습니다.\n`);
    } else {
      warn('ℹ️ 압축 해제 단계를 건너뜁니다.');
      warn(`   ([3] 단계에서 ${root}/images 가 비어 있으면 Push 스크립트가 ${root}/*.tar.gz 를 해제합니다.)`);
    }

    await sleep(5000);
    return 'next';
  }

  const bundle = archives[pick - 1];

  section('Biz 압축 해제');
  stdout.write('   📂 해제 대상\n');
  stdout.write(`   ${bundle.split('/').pop()}\n\n`);
  stdout.write(`⏳ Biz-cluster (${root})에서 압축 해제 중...\n\n`);

  const extracted = await copyPushScripts(settings)
    ? await runBizBash(
      settings,
      `cd ${shq(root)} && bash docker-image-push.sh --unpack ${shq(bundle)}`,
    )
    : 1;

  if (extracted !== 0) {
    fail('❌ Biz 압축 해제 실패');
    await pause(input);
    return 'retry';
  }

  stdout.write(`\n${color.green}✅ Biz 압축 해제 완료${color.reset}\n\n`);
  await sleep(2000);
  return 'next';
}

/* --- [3] Harbor Push --- */

async function copyPushScripts(settings) {
  const root = remoteRoot(settings);

  for (const name of PUSH_SCRIPTS) {
    if (await copyToBiz(settings, join(HARBOR_DIR, name), `${root}/${name}`) !== 0) {
      fail(`❌ ${name} 전송 실패`);
      return false;
    }
  }

  return true;
}

function buildRemoteEnv(values) {
  const lines = [
    '#!/bin/bash',
    `export HARBOR_URL=${shq(harborHost(values.HARBOR_URL))}`,
  ];

  for (const key of ['HARBOR_USERNAME', 'HARBOR_PASSWORD']) {
    if (String(values[key] ?? '').trim()) {
      lines.push(`export ${key}=${shq(values[key])}`);
    }
  }

  return `${lines.join('\n')}\n`;
}

async function copyRemoteEnv(settings, environment) {
  const tempDir = mkdtempSync(join(tmpdir(), 'viola-harbor-env-'));
  const envFile = join(tempDir, 'env.sh');

  try {
    writeFileSync(envFile, buildRemoteEnv(environment.loadEnv().values), 'utf8');

    return await copyToBiz(settings, envFile, `${remoteRoot(settings)}/env.sh`) === 0;
  } finally {
    rmSync(tempDir, { recursive: true, force: true });
  }
}

function printHarborScopeMenu() {
  stdout.write('\n');
  section('Harbor Push 실행 범위');
  stdout.write('   [1] Docker 이미지만 Push\n');
  stdout.write('   [2] Helm 차트만 Push\n');
  stdout.write('   [3] Docker → Helm 순서로 모두 Push\n\n');
  stdout.write('   [0] 현재 단계 건너뛰기\n');
  stdout.write('   [b] 뒤로가기\n\n');
}

async function runHarborScript(settings, script, envPrefix = '') {
  const command = `cd ${shq(remoteRoot(settings))} && ${envPrefix}bash ${script}`;
  const code = await runBizBashTty(settings, command);

  if (code === HARBOR_CANCEL_RC) {
    stdout.write(`\n${color.yellow}ℹ️ 범위를 다시 선택하세요.${color.reset}\n`);
    return 'cancel';
  }

  if (code !== 0) {
    await sleep(2000);
    return 'fail';
  }

  return 'ok';
}

async function stepHarbor(input, showTitle, environment) {
  const settings = readBizSshSettings(environment);
  const root = remoteRoot(settings);

  printStepHeader(showTitle, 3);
  section('Harbor Push');
  stdout.write('   ℹ️ Biz-cluster 서버에서 Docker/Helm 이미지를 Harbor에 Push합니다.\n');

  section('Deploy 환경 설정 복사');
  stdout.write('⏳ Biz-cluster로 env.sh·Harbor 이미지 등록 스크립트 복사 중...\n');
  stdout.write(`   >> ${root}/env.sh\n`);

  for (const name of PUSH_SCRIPTS) {
    stdout.write(`   >> ${root}/${name}\n`);
  }

  if (
    !await copyRemoteEnv(settings, environment)
    || !await copyPushScripts(settings)
  ) {
    fail('❌ env.sh 또는 Harbor 이미지 등록 스크립트 전송 실패');
    await pause(input);
    return 'back';
  }

  await sleep(3000);

  while (true) {
    printHarborScopeMenu();

    let choice;

    while (true) {
      choice = (await input.question('선택 (0~3 / b) > ')).replace(/\s/g, '').toLowerCase();

      if (['0', '1', '2', '3', 'b'].includes(choice)) {
        break;
      }

      warn('⚠️ 0, 1, 2, 3 또는 b 중에서 선택하세요.');
    }

    if (choice === '0') {
      stdout.write('ℹ️ [3] Harbor Push를 건너뜁니다.\n\n');
      await sleep(2000);
      return 'done';
    }

    if (choice === 'b') {
      return 'back';
    }

    stdout.write('\n');

    if (choice === '1' || choice === '2') {
      const script = choice === '1'
        ? 'docker-image-push.sh'
        : 'helm-push.sh';
      const result = await runHarborScript(settings, script);

      if (result !== 'cancel') {
        stdout.write('\n');
        await pause(input);
      }

      continue;
    }

    const docker = await runHarborScript(settings, 'docker-image-push.sh');

    if (docker === 'cancel') {
      continue;
    }

    if (docker === 'fail') {
      await pause(input);
      continue;
    }

    await sleep(5000);
    stdout.write('\nℹ️ Docker에서 확인한 Harbor 설정으로 Helm Push를 이어서 진행합니다.\n\n');

    const helm = await runHarborScript(
      settings,
      'helm-push.sh',
      'HARBOR_PUSH_SKIP_CONFIRM=1 ',
    );

    if (helm === 'cancel') {
      continue;
    }

    if (helm === 'fail') {
      await pause(input);
      continue;
    }

    stdout.write(`\n${color.green}✅ [3] Harbor Push 단계 완료${color.reset}\n\n`);
    await sleep(2000);
    return 'done';
  }
}

async function runPushSteps(input, showTitle, environment) {
  let step = 1;

  while (true) {
    if (step === 1) {
      const result = await stepCopy(input, showTitle, environment);

      if (result === 'back') {
        return false;
      }

      step = 2;
    } else if (step === 2) {
      const result = await stepExtract(input, showTitle, environment);

      if (result === 'back') {
        step = 1;
      } else if (result === 'next') {
        step = 3;
      }
    } else {
      const result = await stepHarbor(input, showTitle, environment);

      if (result === 'back') {
        step = 2;
      } else {
        return true;
      }
    }
  }
}

export async function runImagePush(input, showTitle, environment) {
  const session = await openPipelineLog(
    dirname(environment.envPath),
  );
  const capture = capturePipelineOutput(session);
  const title = () => capture.mute(showTitle);

  setInteractiveInput(input);

  try {
    while (true) {
      const confirmed = await confirmPrecheck(input, title);

      if (!confirmed) {
        return;
      }

      if (await runPushSteps(input, title, environment)) {
        await closeBizSshSession(readBizSshSettings(environment));
        await pause(input);
        return;
      }
    }
  } finally {
    await closeBizSshSession(readBizSshSettings(environment));
    setInteractiveInput(null);
    capture.restore();
    await session.close();
  }
}
