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

/** 테스트 이미지는 .env IMAGE_NAME 하나로 관리한다(support/env.ts selectedImageName). */
export function currentContrabassTestImage(envValues) {
  return envValues.IMAGE_NAME?.trim() ?? '';
}

/** .env IMAGE_NAME을 바꾸고, 같은 런처 세션의 env.values에도 반영한다. */
function setTestImage(rootDir, env, imageName) {
  createEnvironmentManager(rootDir).updateEnv({ IMAGE_NAME: imageName }, ['contrabass']);
  if (env) env.values.IMAGE_NAME = imageName;
}

/**
 * 런처 세션의 env.values.IMAGE_NAME을 .env 파일 값으로 다시 맞춘다.
 * 업로드 후 이미지 선택(completeRequest)은 run.mjs의 env를 받지 못해, 다음 시나리오 선택 때 여기서 반영한다.
 */
export function refreshTestImage(rootDir, env) {
  const saved = createEnvironmentManager(rootDir).loadEnv().values.IMAGE_NAME;
  if (saved !== undefined) env.values.IMAGE_NAME = saved;
}

/**
 * 예전 방식(ids.env PW_ACTIVE_IMAGE_NAME으로 업로드 이미지를 고르던 값)이 남아 있으면
 * .env IMAGE_NAME으로 옮기고 ids.env에서 지운다. 반환: 옮긴 이미지 이름 또는 undefined.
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

/** INT-CON-004가 ACTIVE·목록 검증까지 통과한 마지막 업로드 이미지 이름(ids.env). 없으면 빈 문자열. */
export function readUploadedActiveImage(rootDir) {
  const path = idsPath(rootDir);
  if (!existsSync(path)) return '';
  return dotenv.parse(readFileSync(path, 'utf8')).PW_UPLOADED_IMAGE_ACTIVE_NAME?.trim() ?? '';
}

/**
 * 이번 실행에서 INT-CON-004가 ACTIVE까지 확인한 이미지가 새로 생겼을 때만 검증 이미지(IMAGE_NAME) 등록을 묻는다.
 * previous: 실행 전 readUploadedActiveImage 값. passed: 실행 전체 통과 여부(010 실패 안내에만 쓴다).
 */
export async function chooseContrabassUploadedImage(
  input,
  showTitle,
  rootDir,
  env,
  { previous, passed },
) {
  const uploaded = readUploadedActiveImage(rootDir);
  if (!uploaded || uploaded === previous) return undefined;

  const current = createEnvironmentManager(rootDir).loadEnv().values.IMAGE_NAME?.trim() ?? '';
  const useUploadedLabel = '업로드한 이미지를 검증 이미지로 사용';
  const choice = await select(
    input,
    [useUploadedLabel, '현재 검증 이미지 유지'],
    {
      // [0] 뒤로 가기는 [2] 유지와 결과가 같아 두지 않는다.
      showDivider: false,
      redraw: () => {
        showTitle();
        stdout.write('\n▶ 검증 이미지 선택\n');
        stdout.write('\n 📌 검증 이미지(IMAGE_NAME) 설정\n');
        // 한글은 화면에서 두 칸을 차지해 공백으로 폭을 맞춘다.
        stdout.write(`   • 업로드한 이미지  : ${color.magenta}${uploaded}${color.reset}\n`);
        stdout.write(`   • 현재 검증 이미지 : ${color.magenta}${current || '(미설정)'}${color.reset}\n`);
        if (!passed) {
          stdout.write(
            `\n${color.yellow}※ INT-CON-010은 실패했지만 INT-CON-004 이미지는 ACTIVE까지 확인했습니다.${color.reset}\n`,
          );
        }
      },
    },
  );
  // 뒤이어 run.mjs가 띄우는 [Enter] 계속 진행과 한 줄 띄운다(다른 설정 화면과 같은 모양).
  if (choice === useUploadedLabel) {
    setTestImage(rootDir, env, uploaded);
    stdout.write(`\n${color.green}✅ 검증 이미지를 .env에 저장했습니다: ${uploaded}${color.reset}\n\n`);
  } else {
    stdout.write(`\n${color.green}✅ 검증 이미지를 그대로 사용합니다: ${current || '(미설정)'}${color.reset}\n\n`);
  }
  return undefined;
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
