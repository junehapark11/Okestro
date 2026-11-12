// wizard 증적은 .mjs, Playwright teardown은 이 파일(.ts)을 사용합니다.
import {
  copyFileSync,
  readdirSync,
  statSync,
} from 'node:fs';
import {
  basename,
  join,
} from 'node:path';

import {
  isContrabassImageUploadRunFolder,
  isRunReportFolderEntry,
  runStampFromReportFolder,
} from '../report-names';
import {
  parseStepTitle,
  type StepResultRow,
} from '../scenario-steps';

export const CONTRABASS_IMAGE_UPLOAD_CANONICAL_FILE =
  'INT-CON-004-010.xlsx';

export const CONTRABASS_IMAGE_UPLOAD_TC_TITLES = [
  'INT-CON-004 | 이미지 업로드 및 ACTIVE 상태 검증',
  'INT-CON-010 | 다중 포맷 이미지 등록 및 대용량 파일 업로드 안정성 확인',
] as const;

const CONTRABASS_IMAGE_UPLOAD_ROW_IDS = new Set([
  'INT-CON-004',
  'INT-CON-010',
]);

function imageUploadPlaceholderRow(
  title: string,
): StepResultRow {
  const { tcId, tcName } = parseStepTitle(title);

  return {
    testTitle: title,
    tcId,
    tcName,
    result: 'BLOCK',
  };
}

/** canonical INT-CON-004-010.xlsx는 004·010 두 행을 항상 유지합니다. */
export function finalizeContrabassImageUploadRows(
  rows: StepResultRow[],
): StepResultRow[] {
  const byId = new Map<string, StepResultRow>();

  for (const row of rows) {
    const id = row.tcId.trim().toUpperCase().replace(/_/g, '-');

    if (CONTRABASS_IMAGE_UPLOAD_ROW_IDS.has(id)) {
      byId.set(id, row);
    }
  }

  return CONTRABASS_IMAGE_UPLOAD_TC_TITLES.map(title => {
    const { tcId } = parseStepTitle(title);
    const id = tcId.trim().toUpperCase();

    return byId.get(id)
      ?? imageUploadPlaceholderRow(title);
  });
}

const IMAGE_UPLOAD_TC = /^(INT-CON-004|INT-CON-010)(?=[-_.]|$)/i;
const IMAGE_EXT = /\.(png|jpe?g)$/i;
const TC_IN_NAME = /^(INT[-_][A-Z0-9]+[-_]\d+)(?=[-_.]|$)/i;

function normalizeTcId(tcId: string) {
  return tcId.trim().toUpperCase().replace(/_/g, '-');
}

function isImageUploadEvidenceFileName(fileName: string) {
  const base = basename(fileName);

  if (!IMAGE_EXT.test(base) || base.startsWith('.')) {
    return false;
  }

  const match = base.replace(IMAGE_EXT, '').match(TC_IN_NAME);

  return match
    ? IMAGE_UPLOAD_TC.test(normalizeTcId(match[1]))
    : false;
}

function dirHasImageUploadEvidence(dir: string) {
  try {
    return readdirSync(dir).some(isImageUploadEvidenceFileName);
  } catch {
    return false;
  }
}

export function latestImageUploadRunDir(
  scenarioDir: string,
): string | null {
  let entries: string[] = [];

  try {
    entries = readdirSync(scenarioDir);
  } catch {
    return null;
  }

  let bestDir: string | null = null;
  let bestStamp = '';

  for (const name of entries) {
    if (
      !isContrabassImageUploadRunFolder(name)
      && !isRunReportFolderEntry(name)
    ) {
      continue;
    }

    const dir = join(scenarioDir, name);

    try {
      if (
        !statSync(dir).isDirectory()
        || !dirHasImageUploadEvidence(dir)
      ) {
        continue;
      }
    } catch {
      continue;
    }

    const stamp = runStampFromReportFolder(name);

    if (stamp > bestStamp) {
      bestStamp = stamp;
      bestDir = dir;
    }
  }

  return bestDir;
}

export function imageUploadRunDirForStamp(
  scenarioDir: string,
  runStamp: string,
): string | null {
  const stamp = String(runStamp ?? '').trim();

  if (!/^\d{12}$/.test(stamp)) {
    return null;
  }

  const candidates = [
    `${stamp}-IMAGE`,
    stamp,
  ];

  for (const name of candidates) {
    const dir = join(scenarioDir, name);

    try {
      if (
        statSync(dir).isDirectory()
        && dirHasImageUploadEvidence(dir)
      ) {
        return dir;
      }
    } catch {
      // ignore
    }
  }

  let entries: string[] = [];

  try {
    entries = readdirSync(scenarioDir);
  } catch {
    return null;
  }

  for (const name of entries) {
    if (runStampFromReportFolder(name) !== stamp) {
      continue;
    }

    const dir = join(scenarioDir, name);

    try {
      if (
        statSync(dir).isDirectory()
        && dirHasImageUploadEvidence(dir)
      ) {
        return dir;
      }
    } catch {
      // ignore
    }
  }

  return null;
}

export function copyImageUploadEvidenceToRunDir(
  scenarioDir: string,
  runDir: string,
): number {
  if (!runDir) {
    return 0;
  }

  const sourceDir = latestImageUploadRunDir(scenarioDir);

  if (!sourceDir || sourceDir === runDir) {
    return 0;
  }

  let copied = 0;

  for (const file of readdirSync(sourceDir)) {
    if (!isImageUploadEvidenceFileName(file)) {
      continue;
    }

    copyFileSync(
      join(sourceDir, file),
      join(runDir, file),
    );
    copied += 1;
  }

  return copied;
}
