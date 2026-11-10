import {
  stdout,
} from 'node:process';
import {
  formatHeaderOs,
} from '../logging/format-log-os.mjs';

/** CLI·로그 구분선 너비 — common/logging/log-shared.mts LINE_WIDTH 와 동일 값 유지. */
export const LINE_WIDTH = 110;

export const color = {
  reset: '\x1b[0m',
  blue: '\x1b[34m',
  cyan: '\x1b[36m',
  magenta: '\x1b[35m',
  white: '\x1b[37m',
  yellow: '\x1b[33m',
  green: '\x1b[32m',
  red: '\x1b[31m',
  dim: '\x1b[2m',
};

export const line = {
  single: `${color.blue}${'─'.repeat(LINE_WIDTH)}${color.reset}`,
  double: `${color.blue}${'═'.repeat(LINE_WIDTH)}${color.reset}`,
  thin: `${color.blue}${'─'.repeat(LINE_WIDTH)}${color.reset}`,
};

/** 런처 목록·입력 안내에만 쓰는 표시 이름 (.env 키는 그대로) */
const ENV_KEY_LABELS = {
  BASE_URL: '포털 URL',
  TEST_EXECUTION: '테스트 수행망',
  USERNAME: '아이디',
  PASSWORD: '비밀번호',
  BF_EMAIL_CODE: '이메일 인증 코드',
  CLUSTER_NAME: '클러스터',
  NAMESPACE: '수행할 네임스페이스',
  HARBOR_URL: 'Harbor URL',
  WORKER_NODE_NAME: '리소스가 동작할 워커 노드',
  BACKUP_REPO_URL: '백업 저장소 URL(SeaweedFS or Minio URL)',
  BACKUP_REPO_ID: '백업 저장소 아이디',
  BACKUP_REPO_PW: '백업 저장소 비밀번호',
  PROVIDER_NAME: '공급자',
  PROJECT_NAME: '프로젝트',
  IMAGE_NAME: '검증 이미지',
  VOLUME_TYPE_NAME: 'VM 볼륨 타입',
  STORAGE_BACKEND_NAME: '스토리지',
  RESOURCE_PREFIX: '리소스 생성 접두사',
};

export function envKeyLabel(key) {
  return ENV_KEY_LABELS[key] ?? key;
}

const WIDE_CHAR =
  /[\u1100-\u115F\u2329\u232A\u2E80-\uA4CF\uAC00-\uD7A3\uF900-\uFAFF\uFE10-\uFE19\uFE30-\uFE6F\uFF00-\uFF60\uFFE0-\uFFE6]/;

/** 환경변수 목록 한 줄 들여쓰기(공통·Viola·Contrabass 동일) */
export const ENV_VAR_LINE_PREFIX = '  • ';

function charDisplayWidth(ch) {
  return WIDE_CHAR.test(ch) ? 2 : 1;
}

export function displayTextWidth(text) {
  let width = 0;

  for (const ch of String(text ?? '')) {
    width += charDisplayWidth(ch);
  }

  return width;
}

/** 터미널 표시 너비(한글 2칸) */
export function envKeyDisplayWidth(key) {
  return displayTextWidth(envKeyLabel(key));
}

export function maxEnvKeyLabelWidth(keys, minWidth = 8) {
  if (keys.length === 0) {
    return minWidth;
  }

  return Math.max(
    minWidth,
    ...keys.map(key => envKeyDisplayWidth(key)),
  );
}

export function padDisplayEnd(text, targetWidth) {
  let padded = String(text ?? '');

  while (displayTextWidth(padded) < targetWidth) {
    padded += ' ';
  }

  return padded;
}

export function padEnvKeyLabel(key, targetWidth) {
  return padDisplayEnd(envKeyLabel(key), targetWidth);
}

/** `:` 열이 터미널 표시 너비 기준으로 맞춰진 환경변수 한 줄 */
export function formatEnvVarLine(
  key,
  value,
  labelColumnWidth,
  valueColor = '',
) {
  const label = padEnvKeyLabel(key, labelColumnWidth);
  const coloredValue = valueColor
    ? `${valueColor}${value}${color.reset}`
    : value;

  return `${ENV_VAR_LINE_PREFIX}${label} : ${coloredValue}\n`;
}

const HEADER_LABEL_WIDTH = 16;

function versionLabel(version) {
  const value = String(version ?? '').trim();

  if (value.startsWith('v') || value.startsWith('V')) {
    return `v${value.slice(1)}`;
  }

  return `v${value}`;
}

export function printHeader(
  products,
  version,
) {
  const productLabel = products
    .map(name => name.toUpperCase())
    .join(' · ');
  const heavy = `${color.blue}${'━'.repeat(LINE_WIDTH)}${color.reset}`;
  const rows = [
    ['📦', 'Products', productLabel],
    ['💻', 'OS', `${color.cyan}${formatHeaderOs()}${color.reset}`],
    null,
    ['🏢', 'Provider', 'OKESTRO'],
    ['🔧', 'Maintainer', '클라우드SRE팀 | 사업QA파트'],
  ];

  stdout.write(`${heavy}\n`);
  stdout.write(
    `${color.blue}  🖥️ PLAYWRIGHT AUTOMATION TOOL  /  ${versionLabel(version)}${color.reset}\n`,
  );
  stdout.write(`${heavy}\n`);
  stdout.write('\n');

  for (const row of rows) {
    if (!row) {
      stdout.write('\n');
      continue;
    }

    const [icon, label, value] = row;
    stdout.write(`  ${icon} ${label.padEnd(HEADER_LABEL_WIDTH)}${value}\n`);
  }

  stdout.write(`\n${heavy}\n`);
}

export function printSelectMenu(
  choices,
  {
    showDivider = true,
    backLabel,
    backPosition = 'bottom',
    letterChoices = [],
    formatChoice,
    menuGuide,
    spacerAfterIndexes = [],
    spacerBeforeBackLabel = false,
    indent = '',
    sections,
    heading,
    subheading,
  } = {},
) {
  if (sections) {
    printSectionMenu(choices, {
      sections,
      formatChoice,
      backLabel,
      heading,
      subheading,
    });
    return;
  }

  if (showDivider) {
    stdout.write(`\n${line.thin}\n`);
  } else {
    stdout.write('\n');
  }

  menuGuide?.();

  const topLetterChoices = letterChoices.filter(
    item => item.position === 'top',
  );
  const bottomLetterChoices = letterChoices.filter(
    item => item.position !== 'top',
  );

  if (backLabel && backPosition === 'top') {
    stdout.write(`[0] ${backLabel}\n`);
  }

  if (topLetterChoices.length > 0) {
    stdout.write('\n');
    for (const item of topLetterChoices) {
      stdout.write(`[${item.key}] ${item.label}\n`);
    }
  }

  if (
    (backLabel && backPosition === 'top')
    || topLetterChoices.length > 0
  ) {
    stdout.write('\n');
  }

  if (heading) {
    stdout.write(`${heading}\n\n`);
  }

  choices.forEach((choice, index) => {
    const label = formatChoice ? formatChoice(choice) : choice;
    stdout.write(`${indent}[${index + 1}] ${label}\n`);

    if (spacerAfterIndexes.includes(index)) {
      stdout.write('\n');
    }
  });

  if (bottomLetterChoices.length > 0) {
    stdout.write('\n');
    for (const item of bottomLetterChoices) {
      if (item.spacerBefore) {
        stdout.write('\n');
      }
      stdout.write(`[${item.key}] ${item.label}\n`);
    }
  }

  if (backLabel && backPosition !== 'top') {
    stdout.write(spacerBeforeBackLabel ? '\n\n' : '\n');
    stdout.write(`[0] ${backLabel}\n`);
  }

  stdout.write('\n');
}

/*
 * sections: { [시작 인덱스]: 구역 제목 }
 * 구역마다 "── 제목" 아래에 번호 항목을 들여 씁니다.
 */
function printSectionMenu(
  choices,
  {
    sections,
    formatChoice,
    backLabel,
    heading,
    subheading,
  },
) {
  stdout.write('\n');

  if (heading) {
    stdout.write(`${heading}\n`);
  }

  if (subheading) {
    stdout.write('\n');
    subheading();
    stdout.write('\n');
  }

  if (heading || subheading) {
    stdout.write('\n');
  }

  choices.forEach((choice, index) => {
    const title = sections[index];

    if (title) {
      if (index > 0) {
        stdout.write('\n');
      }
      stdout.write(`  ${color.blue}──${color.reset} ${title}\n`);
    }

    const label = formatChoice ? formatChoice(choice) : choice;
    stdout.write(`    ${color.cyan}[${index + 1}]${color.reset} ${label}\n`);
  });

  if (backLabel) {
    stdout.write(`\n    ${color.cyan}[0]${color.reset} ${backLabel}\n`);
  }

  stdout.write('\n');
}

export const CONTRABASS_ENV_TOTAL = 12;

// 검증 환경 API 설정: 공급자·프로젝트·이미지·볼륨 타입·스토리지(API 선택 5) + 자원 이름 접두사(직접 입력 1)
export const CONTRABASS_API_ENV_TOTAL = 6;

export function printEnvPromptGuide(
  promptLabel,
  {
    quitAction = '스크립트 종료',
    hideBack = false,
  } = {},
) {
  const hints = [
    ['Enter', '현재값 유지'],
    ['입력', '새 값 변경'],
    ...hideBack ? [] : [['b', '이전 항목으로']],
    ['q', quitAction],
  ];
  const hintLine = hints.map(([key, label]) => (
    `${color.yellow}[${key}]${color.reset}: ${label}`
  )).join('  ·  ');

  stdout.write(`\n${line.thin}\n\n`);
  stdout.write(`   💡 ${hintLine}\n\n`);
  stdout.write(
    `${color.green}>>>>${color.reset} ${promptLabel} 환경변수를 설정합니다\n`,
  );
}

export function printEnvPromptItem({
  index,
  total,
  key,
  value,
  showHint = true,
}) {
  const label = envKeyLabel(key);

  stdout.write(
    `\n📄 ${color.cyan}[${index}/${total}] ${label}${color.reset}\n`,
  );

  stdout.write('\n');
  stdout.write(
    `현재 ${label}: ${color.magenta}${value}${color.reset}\n`,
  );

  if (key === 'BASE_URL') {
    stdout.write(
      `\n   ℹ️ ${color.dim}테스트할 BootFactory 콘솔 주소를 입력하세요.
      \n     예: https://306tst.console.bf.okestro.cloud or https://306tst.console.bf.okestro.cloud/${color.reset}\n`,
    );
  }

  if (key === 'USERNAME') {
    stdout.write(
      `\n   ℹ️ ${color.dim}콘솔 로그인에 사용할 아이디를 입력하세요.${color.reset}\n`,
    );
  }

  if (key === 'PASSWORD') {
    stdout.write(
      `\n   ℹ️ ${color.dim}콘솔 로그인에 사용할 비밀번호를 입력하세요.${color.reset}\n`,
    );
  }

  if (key === 'BF_EMAIL_CODE') {
    stdout.write(
      `\n   ⏳${color.dim}이메일 확인 코드가 있으면 입력하고, 없으면 Enter로 건너뛰세요.${color.reset}\n`,
    );
  }

  if (key === 'TEST_EXECUTION') {
    stdout.write(
      `\n   ℹ️ ${color.dim}아래 목록 번호(1~5)를 입력하세요.${color.reset}\n`,
    );
  }

  if (key === 'HARBOR_URL') {
    stdout.write(
      `\n   ℹ️ ${color.dim}Harbor 주소만 입력하세요. 
      \n     예: 306tst.harbor.bf.okestro.cloud${color.reset}\n`,
    );
  }

  if (key === 'BACKUP_REPO_URL') {
    stdout.write(
      `\n   ℹ️ ${color.dim}http:// 또는 https://를 포함해 SeaweedFS 저장소의 주소를 입력하세요.
      \n     예: http://10.255.57.72:9001 or http://10.255.12.231:8888/${color.reset}\n`,
    );
  }
}

export function envPromptQuestion(key, example) {
  const label = envKeyLabel(key);
  const hint = example
    ? `${color.dim}(ex: ${example} )${color.reset}`
    : '';
  const verb = key === 'TEST_EXECUTION'
    ? '선택'
    : '입력';

  return `\n   ✏️ ${color.cyan}${label}${color.reset} ${verb}${hint} > `;
}