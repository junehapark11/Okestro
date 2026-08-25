import type { TestInfo } from '@playwright/test';

import { stepsXlsxPath } from './paths';
import {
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

export function recordScenarioStep(
  testInfo: TestInfo,
  row: Omit<StepResultRow, 'testTitle'>,
) {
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
