// merge-module(teardown)과 wizard 증적 파이프라인이 이 파일을 사용합니다.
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
} from '../report-names.mjs';
import {
  IMAGE_EXT,
  normalizeTcId,
  TC_IN_NAME,
} from '../integration/evidence-naming.mjs';

const IMAGE_UPLOAD_TC = /^(INT-CON-004|INT-CON-010)(?=[-_.]|$)/i;

function isImageUploadEvidenceFileName(fileName) {
  const base = basename(fileName);

  if (!IMAGE_EXT.test(base) || base.startsWith('.')) {
    return false;
  }

  const match = base.replace(IMAGE_EXT, '').match(TC_IN_NAME);

  return match
    ? IMAGE_UPLOAD_TC.test(normalizeTcId(match[1]))
    : false;
}

function dirHasImageUploadEvidence(dir) {
  try {
    return readdirSync(dir).some(isImageUploadEvidenceFileName);
  } catch {
    return false;
  }
}

/** 01_preconditions 아래 이미지 업로드(INT-CON-004·010) 캡처가 있는 run 폴더 중 stamp 최신 */
export function latestImageUploadRunDir(scenarioDir) {
  let entries = [];

  try {
    entries = readdirSync(scenarioDir);
  } catch {
    return null;
  }

  let bestDir = null;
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

/** 선택한 merge xlsx stamp에 맞는 IMAGE 업로드 run 폴더 (통합 증적 첨부용) */
export function imageUploadRunDirForStamp(scenarioDir, runStamp) {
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

  let entries = [];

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

/** preconditions 병합 run 폴더에 업로드 TC 증적 png를 복사 (통합 결과서·run 폴더 일치) */
export function copyImageUploadEvidenceToRunDir(scenarioDir, runDir) {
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
