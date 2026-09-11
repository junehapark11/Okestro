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

function updateIdsValue(path, key, value) {
  mkdirSync(dirname(path), { recursive: true });
  const existing = existsSync(path)
    ? readFileSync(path, 'utf8')
    : '# Playwright E2E resource names\n';
  const lineText = `export ${key}=${value}`;
  const pattern = new RegExp(`^export ${key}=.*$`, 'm');
  const content = pattern.test(existing)
    ? existing.replace(pattern, lineText)
    : `${existing.replace(/\s*$/, '')}\n${lineText}\n`;
  writeFileSync(path, content, { encoding: 'utf8', mode: 0o600 });
}

function removeIdsValue(path, key) {
  if (!existsSync(path)) return;
  const content = readFileSync(path, 'utf8')
    .split(/\r?\n/)
    .filter(lineText => !new RegExp(`^export ${key}=`).test(lineText))
    .join('\n');
  writeFileSync(path, content, { encoding: 'utf8', mode: 0o600 });
}

export async function chooseContrabassUploadedImage(
  input,
  showTitle,
  rootDir,
) {
  const path = idsPath(rootDir);
  if (!existsSync(path)) return;
  const values = dotenv.parse(readFileSync(path, 'utf8'));
  const uploaded = values.PW_UPLOADED_IMAGE_NAME?.trim();
  if (!uploaded) return;

  showTitle();
  stdout.write('\n▶ 후속 테스트 이미지 선택\n\n');
  stdout.write(`업로드된 이미지: ${uploaded}\n`);
  const choice = await select(
    input,
    ['업로드한 이미지 사용', '기존 TEST_IMAGE_NAME 사용'],
    {
      showDivider: true,
      backLabel: '선택하지 않고 이전 메뉴로 돌아가기',
    },
  );
  if (choice === '업로드한 이미지 사용') {
    updateIdsValue(path, 'PW_ACTIVE_IMAGE_NAME', uploaded);
    stdout.write(`\n업로드한 이미지를 후속 테스트 이미지로 지정했습니다: ${uploaded}\n`);
  } else if (choice === '기존 TEST_IMAGE_NAME 사용') {
    removeIdsValue(path, 'PW_ACTIVE_IMAGE_NAME');
    stdout.write('\n기존 TEST_IMAGE_NAME을 후속 테스트 이미지로 유지합니다.\n');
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
