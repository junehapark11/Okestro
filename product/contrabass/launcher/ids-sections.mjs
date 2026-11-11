import {
  existsSync,
  readdirSync,
  readFileSync,
  statSync,
} from 'node:fs';
import {
  join,
  resolve,
} from 'node:path';
import {
  stdout,
} from 'node:process';

import {
  BACK,
} from '../../../common/utils/menu.mjs';
import {
  color,
} from '../../../common/utils/ui.mjs';

/*
 * 삭제 회차 선택.
 * ids.env는 실행할 때마다 "# Playwright resources {시각} #{번호}" 회차가 아래에 쌓인다(support/env.ts).
 * 모듈 삭제 전에 그 모듈이 지우는 키가 들어 있는 회차를 최신순으로 보여 주고, 고른 회차만 최신부터 지운다.
 * 고른 회차는 PW_IDS_SECTION·PW_IDS_SECTION_KEYS로 넘기고, env.ts가 그 키들만 해당 회차에서 읽고 지운다.
 */

const SECTION_SEPARATOR = /^#\s*-{20,}\s*$/;
const SECTION_TITLE_PREFIX = '# Playwright resources ';
const PRECONDITIONS_MODULE = '01_preconditions';

function idsFilePath(rootDir) {
  return process.env.PW_CONTRABASS_IDS_FILE?.trim()
    || resolve(rootDir, '.playwright/contrabass/ids.env');
}

function unquote(raw) {
  const value = raw.trim();
  if ((value.startsWith('"') && value.endsWith('"')) || (value.startsWith("'") && value.endsWith("'"))) {
    return value.slice(1, -1);
  }
  return value;
}

/** 회차 제목이 있는 구역만 [{ title, values }]로 읽는다(파일 순서 = 오래된 순). */
export function readIdsSections(rootDir) {
  const file = idsFilePath(rootDir);
  if (!existsSync(file)) return [];
  const sections = [];
  let current;
  for (const line of readFileSync(file, 'utf8').split(/\r?\n/)) {
    if (SECTION_SEPARATOR.test(line)) {
      current = undefined;
      continue;
    }
    if (line.startsWith(SECTION_TITLE_PREFIX)) {
      current = { title: line.slice(SECTION_TITLE_PREFIX.length).trim(), values: {} };
      sections.push(current);
      continue;
    }
    const match = line.match(/^\s*export\s+([A-Za-z_][A-Za-z0-9_]*)=(.*)$/);
    if (match && current) current.values[match[1]] = unquote(match[2]);
  }
  return sections;
}

/** support/env.ts의 IDS_KEYS 상수(이름 → PW_ 변수명)를 읽는다. */
function idsKeyMap(rootDir) {
  const source = readFileSync(resolve(rootDir, 'product/contrabass/support/env.ts'), 'utf8');
  const block = source.match(/export const IDS_KEYS = \{([\s\S]*?)\} as const;/)?.[1] ?? '';
  return new Map([...block.matchAll(/([A-Z0-9_]+):\s*'(PW_[A-Z0-9_]+)'/g)].map(match => [match[1], match[2]]));
}

function listTsFiles(directory) {
  if (!existsSync(directory)) return [];
  return readdirSync(directory).flatMap(name => {
    const path = join(directory, name);
    if (statSync(path).isDirectory()) return listTsFiles(path);
    return name.endsWith('.ts') ? [path] : [];
  });
}

/** 삭제 폴더 코드에서 쓰는 ids 키(IDS_KEYS.X, 'PW_X' 문자열)를 모은다. */
function referencedKeys(rootDir, module, keyMap) {
  const keys = new Set();
  for (const file of listTsFiles(resolve(rootDir, 'product/contrabass/delete', module))) {
    const source = readFileSync(file, 'utf8');
    for (const match of source.matchAll(/IDS_KEYS\.([A-Z0-9_]+)/g)) {
      const envKey = keyMap.get(match[1]);
      if (envKey) keys.add(envKey);
    }
    for (const match of source.matchAll(/'(PW_[A-Z0-9_]+)'/g)) keys.add(match[1]);
  }
  return keys;
}

/**
 * 모듈 삭제가 지우는 키. 사전조건 키(볼륨 타입 등)는 다른 모듈 삭제가 참고만 하므로 빼고,
 * 사전조건 삭제일 때만 포함한다.
 */
export function moduleDeleteKeys(rootDir, module) {
  const keyMap = idsKeyMap(rootDir);
  const keys = referencedKeys(rootDir, module, keyMap);
  if (module !== PRECONDITIONS_MODULE) {
    for (const key of referencedKeys(rootDir, PRECONDITIONS_MODULE, keyMap)) keys.delete(key);
  }
  return [...keys].sort();
}

function shortValue(value) {
  return value.length > 60 ? `${value.slice(0, 57)}...` : value;
}

/**
 * 모듈 삭제 전에 지울 회차 하나를 고른다(한 번 실행에 한 회차. 여러 회차는 삭제를 반복 실행).
 * 반환: { title, keys } / BACK / undefined (지울 기록 없음 → 기존 방식대로 실행)
 */
export async function askDeleteSections(input, showTitle, rootDir, module, moduleLabel) {
  const keys = moduleDeleteKeys(rootDir, module);
  const sections = readIdsSections(rootDir)
    .map(section => ({
      ...section,
      owned: Object.entries(section.values).filter(([key]) => keys.includes(key)),
    }))
    .filter(section => section.owned.length > 0)
    .reverse();

  if (sections.length === 0) {
    showTitle();
    stdout.write(`\n▶ ${moduleLabel} 삭제 회차 선택\n\n`);
    stdout.write(`${color.yellow}ℹ️ ids.env에 ${moduleLabel}이(가) 지울 회차 기록이 없습니다. 기존 방식(최신 값)으로 삭제를 실행합니다.${color.reset}\n\n`);
    const answer = (await input.question('[Enter] 계속 / b: 뒤로 ')).trim().toLowerCase();
    return answer === 'b' ? BACK : undefined;
  }

  let message = '';
  while (true) {
    showTitle();
    stdout.write(`\n▶ ${moduleLabel} 삭제 회차 선택 (최신순)\n\n`);
    // 목록에는 회차와 개수만 보여 주고, 번호를 고르면 그 회차의 ids 값을 펼쳐 확인한 뒤 삭제한다.
    sections.forEach((section, index) => {
      stdout.write(`  ${String(index + 1).padStart(2)}) ${color.cyan}${section.title}${color.reset}`
        + `${color.dim}  (ids ${section.owned.length}개)${color.reset}\n`);
    });
    stdout.write(`${color.dim}\n   한 번에 한 회차씩 지웁니다. 여러 회차는 삭제를 다시 실행하세요(최신 회차부터 권장).${color.reset}\n`);
    if (module === PRECONDITIONS_MODULE) {
      stdout.write(`\n${color.yellow}⚠ 사전조건 자원은 다른 모듈 VM 등이 쓰고 있을 수 있습니다. 다른 모듈 삭제를 먼저 진행하세요.${color.reset}\n`);
    }
    if (message) stdout.write(`\n${color.red}${message}${color.reset}\n`);
    message = '';

    const answer = (await input.question('\n지울 회차 번호 (b: 뒤로): ')).trim().toLowerCase();
    if (answer === 'b') return BACK;
    const number = Number(answer);
    if (!Number.isInteger(number) || number < 1 || number > sections.length) {
      message = `1~${sections.length} 사이의 번호 하나를 입력해 주세요.`;
      continue;
    }
    const section = sections[number - 1];
    const confirmed = await confirmSection(input, showTitle, moduleLabel, section);
    if (confirmed) return { title: section.title, keys };
  }
}

/** 고른 회차의 ids 값을 펼쳐 보여 주고 삭제 여부를 묻는다. */
async function confirmSection(input, showTitle, moduleLabel, section) {
  showTitle();
  stdout.write(`\n▶ ${moduleLabel} 삭제 회차 확인: ${color.cyan}${section.title}${color.reset}\n\n`);
  const width = Math.max(...section.owned.map(([key]) => key.replace(/^PW_/, '').length));
  for (const [key, value] of section.owned) {
    stdout.write(`    ${key.replace(/^PW_/, '').padEnd(width)} = ${shortValue(value)}\n`);
  }
  stdout.write(`\n${color.dim}    이 회차에 기록된 위 자원만 지웁니다.${color.reset}\n`);
  const answer = (await input.question('\ny: 이 회차 삭제 / Enter·b: 목록으로 ')).trim().toLowerCase();
  return answer === 'y';
}

/** 고른 회차를 삭제 실행 값으로 넘긴다(support/env.ts가 읽음). */
export function sectionRunValues(section) {
  return {
    PW_IDS_SECTION: section.title,
    PW_IDS_SECTION_KEYS: section.keys.join(','),
  };
}
