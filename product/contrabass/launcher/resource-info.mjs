import {
  existsSync,
  mkdirSync,
  readFileSync,
  writeFileSync,
} from 'node:fs';
import {
  dirname,
  resolve,
} from 'node:path';
import {
  stdout,
} from 'node:process';

import dotenv from 'dotenv';

import {
  createEnvironmentManager,
} from '../../../common/env/env-config.mjs';

import {
  BACK,
  select,
} from '../../../common/utils/menu.mjs';
import {
  color,
} from '../../../common/utils/ui.mjs';

function idsPath(rootDir) {
  return resolve(rootDir, '.playwright', 'contrabass', 'ids.env');
}

function displayResourceValues(values) {
  const entries = Object.entries(values);
  if (entries.length === 0) {
    stdout.write(`  ${color.dim}(설정된 값 없음)${color.reset}\n`);
    return;
  }
  const keyWidth = Math.max(...entries.map(([key]) => key.length), 8);
  for (const [key, value] of entries) {
    stdout.write(
      `  • ${key.padEnd(keyWidth)} : ${color.magenta}${value}${color.reset}\n`,
    );
  }
}

function removeIdsValue(path, key) {
  if (!existsSync(path)) return;
  const content = readFileSync(path, 'utf8')
    .split(/\r?\n/)
    .filter(lineText => !new RegExp(`^export ${key}=`).test(lineText))
    .join('\n');
  writeFileSync(path, content, { encoding: 'utf8', mode: 0o600 });
}

/** 테스트 이미지는 .env TEST_IMAGE_NAME 하나로 관리한다(support/env.ts selectedImageName). */
export function currentContrabassTestImage(envValues) {
  return envValues.TEST_IMAGE_NAME?.trim() ?? '';
}

/** .env TEST_IMAGE_NAME을 바꾸고, 같은 런처 세션의 env.values에도 반영한다. */
function setTestImage(rootDir, env, imageName) {
  createEnvironmentManager(rootDir).updateEnv({ TEST_IMAGE_NAME: imageName }, ['contrabass']);
  if (env) env.values.TEST_IMAGE_NAME = imageName;
}

/**
 * 런처 세션의 env.values.TEST_IMAGE_NAME을 .env 파일 값으로 다시 맞춘다.
 * 업로드 후 이미지 선택(completeRequest)은 run.mjs의 env를 받지 못해, 다음 시나리오 선택 때 여기서 반영한다.
 */
export function refreshTestImage(rootDir, env) {
  const saved = createEnvironmentManager(rootDir).loadEnv().values.TEST_IMAGE_NAME;
  if (saved !== undefined) env.values.TEST_IMAGE_NAME = saved;
}

/**
 * 예전 방식(ids.env PW_ACTIVE_IMAGE_NAME으로 업로드 이미지를 고르던 값)이 남아 있으면
 * .env TEST_IMAGE_NAME으로 옮기고 ids.env에서 지운다. 반환: 옮긴 이미지 이름 또는 undefined.
 */
export function migrateLegacyActiveImage(rootDir, env) {
  const path = idsPath(rootDir);
  if (!existsSync(path)) return undefined;
  const active = dotenv.parse(readFileSync(path, 'utf8')).PW_ACTIVE_IMAGE_NAME?.trim();
  if (!active) return undefined;
  setTestImage(rootDir, env, active);
  removeIdsValue(path, 'PW_ACTIVE_IMAGE_NAME');
  return active;
}

export async function chooseContrabassUploadedImage(
  input,
  showTitle,
  rootDir,
  env,
) {
  const path = idsPath(rootDir);
  if (!existsSync(path)) return;
  const values = dotenv.parse(readFileSync(path, 'utf8'));
  const uploaded = values.PW_UPLOADED_IMAGE_NAME?.trim();
  if (!uploaded) return;

  const current = createEnvironmentManager(rootDir).loadEnv().values.TEST_IMAGE_NAME?.trim() ?? '';
  showTitle();
  stdout.write('\n▶ 후속 테스트 이미지 선택\n\n');
  stdout.write(`업로드된 이미지: ${uploaded}\n`);
  stdout.write(`현재 테스트 이미지(TEST_IMAGE_NAME): ${current || '(미설정)'}\n`);
  const choice = await select(
    input,
    ['업로드한 이미지 사용 (TEST_IMAGE_NAME을 업로드 이미지로 변경)', '현재 TEST_IMAGE_NAME 유지'],
    {
      showDivider: true,
      backLabel: '선택하지 않고 이전 메뉴로 돌아가기',
    },
  );
  if (choice === BACK) return;
  if (choice.startsWith('업로드한 이미지 사용')) {
    setTestImage(rootDir, env, uploaded);
    stdout.write(`\n.env TEST_IMAGE_NAME을 업로드한 이미지로 바꿨습니다: ${uploaded}\n`);
  } else if (choice === '현재 TEST_IMAGE_NAME 유지') {
    stdout.write(`\nTEST_IMAGE_NAME을 그대로 사용합니다: ${current || '(미설정)'}\n`);
  }
}

export async function showContrabassResourceInfo(
  input,
  showTitle,
  rootDir,
) {
  const path = idsPath(rootDir);
  while (true) {
    showTitle();
    stdout.write('\n▶ 저장된 CONTRABASS 리소스 정보\n\n');
    stdout.write(`📁 저장 파일\n${path}\n\n`);

    const values = existsSync(path)
      ? dotenv.parse(readFileSync(path, 'utf8'))
      : {};
    const entries = Object.entries(values)
      .filter(([key]) => key.startsWith('PW_'));

    if (entries.length === 0) {
      stdout.write(`${color.dim}(저장된 리소스 정보 없음)${color.reset}\n`);
    } else {
      displayResourceValues(Object.fromEntries(entries));
    }

    stdout.write(`\n총 ${entries.length}개 항목이 저장되어 있습니다.\n`);
    stdout.write(`${color.dim}※ 저장값은 자원명과 설정값이며 실제 UUID가 아닙니다.${color.reset}\n`);

    const action = await select(input, ['ids.env 값 초기화'], {
      showDivider: true,
      backLabel: '이전 메뉴로 돌아가기',
    });
    if (action === BACK) return;
    if (action !== 'ids.env 값 초기화') continue;

    if (entries.length === 0) {
      stdout.write(`\n${color.dim}초기화할 값이 없습니다.${color.reset}\n`);
      continue;
    }

    const confirm = await select(input, ['초기화 실행'], {
      showDivider: true,
      backLabel: '취소',
    });
    if (confirm !== '초기화 실행') continue;

    mkdirSync(dirname(path), { recursive: true });
    writeFileSync(
      path,
      [
        '# Playwright E2E resource names',
        `# Cleared at ${new Date().toISOString()}`,
        '',
      ].join('\n'),
      { encoding: 'utf8', mode: 0o600 },
    );
    stdout.write(`\nids.env 값을 초기화했습니다.\n${path}\n`);
  }
}
