import type { TestInfo } from '@playwright/test';

import { stepsXlsxPath } from './paths';
import {
  isReportableTcStep,
  writeStepsXlsx,
  type StepResultRow,
} from './write-steps-xlsx';

const rowsByTest = new Map<
  string,
  StepResultRow[]
>();

function testKey(
  file: string,
  title: string,
) {
  return `${file}\0${title}`;
}

function isViolaSpec(
  file: string,
) {
  return file
    .replaceAll('\\', '/')
    .includes('/product/viola/');
}

export function recordScenarioStep(
  testInfo: TestInfo,
  row: Omit<StepResultRow, 'testTitle'>,
) {
  /*
   * Viola는 INT-VLA-xxx | 이름 / DEL-xx | 이름 형식만 xlsx에 넣습니다.
   * tc_id·tc_name이 없거나 "- | ..." 같은 자리표시는 저장하지 않습니다.
   */
  if (isViolaSpec(testInfo.file)) {
    if (!isReportableTcStep(row.tcId, row.tcName)) {
      return;
    }
  } else if (!row.tcId.trim() || !row.tcName.trim()) {
    return;
  }

  const key = testKey(
    testInfo.file,
    testInfo.title,
  );
  const rows = rowsByTest.get(key) ?? [];

  rows.push({
    testTitle: testInfo.title,
    ...row,
  });
  rowsByTest.set(key, rows);
}

export async function saveScenarioStepsXlsx(
  testInfo: TestInfo,
) {
  const key = testKey(
    testInfo.file,
    testInfo.title,
  );
  const rows = rowsByTest.get(key) ?? [];

  rowsByTest.delete(key);

  if (rows.length === 0) {
    return;
  }

  const filePath = stepsXlsxPath(
    testInfo.file,
  );

  try {
    await writeStepsXlsx(filePath, rows);
    console.log(
      `\n단계 결과 저장: ${filePath}\n`,
    );
  } catch (error) {
    const reason =
      error instanceof Error
        ? error.message
        : String(error);

    console.error(
      `\n단계 결과 저장 실패: ${filePath}\n${reason}\n`,
    );
  }
}
