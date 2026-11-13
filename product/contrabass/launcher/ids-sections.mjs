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
/*
 * 삭제 회차 자동 선택.
 * ids.env는 실행할 때마다 "# Playwright resources {시각} #{번호}" 회차가 아래에 쌓인다(support/env.ts).
 * 모듈 삭제 전에 그 모듈이 지우는 키가 들어 있는 회차 중 가장 최근 회차를 골라, 그 회차 자원만 지운다.
 * 고른 회차는 PW_IDS_SECTION·PW_IDS_SECTION_KEYS로 넘기고, env.ts가 그 키들만 해당 회차에서 읽고 지운다.
 */

const SECTION_SEPARATOR = /^#\s*-{20,}\s*$/;
const SECTION_TITLE_PREFIX = '# Playwright resources ';
const PRECONDITIONS_MODULE = '01_preconditions';
const IMAGE_UPLOAD_KEYS = ['PW_UPLOADED_IMAGE_NAME', 'PW_UPLOADED_IMAGE_ACTIVE_NAME', 'PW_UPLOADED_ISO_IMAGE_NAME'];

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
  // 업로드 이미지는 재활용하므로 런처 이미지 메뉴에서만 지운다(delete/01_preconditions/02_DELETE_IMAGE.ts).
  // 회차 선택 키에 넣으면 사전조건 삭제가 이미지만 든 회차를 골라 사전조건 자원을 못 지운다.
  for (const key of IMAGE_UPLOAD_KEYS) keys.delete(key);
  return [...keys].sort();
}

/**
 * 모듈 삭제 대상 회차: 그 모듈 자원이 기록된 회차 중 가장 최근(제목 날짜 기준) 하나를 자동으로 고른다.
 * 반환: { title, keys } / undefined (지울 기록 없음 → 기존 방식(최신 값)으로 실행)
 * 여러 회차가 쌓여 있으면 삭제를 다시 실행할 때마다 그다음 최신 회차가 지워진다.
 */
export function latestDeleteSection(rootDir, module) {
  const keys = moduleDeleteKeys(rootDir, module);
  const sections = readIdsSections(rootDir)
    .filter(section => Object.keys(section.values).some(key => keys.includes(key)))
    // 제목이 "YYYY-MM-DD HH:MM:SS #n"이라 문자열 정렬이 곧 시간순이다.
    .sort((left, right) => right.title.localeCompare(left.title));
  return sections.length > 0 ? { title: sections[0].title, keys } : undefined;
}

/** 고른 회차를 삭제 실행 값으로 넘긴다(support/env.ts가 읽음). */
export function sectionRunValues(section) {
  return {
    PW_IDS_SECTION: section.title,
    PW_IDS_SECTION_KEYS: section.keys.join(','),
  };
}
