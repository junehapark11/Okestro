import { readFileSync } from 'node:fs';
import { mkdir } from 'node:fs/promises';
import {
  basename,
  dirname,
  join,
} from 'node:path';

import type { TestInfo } from '@playwright/test';
import ExcelJS, {
  type FillPattern,
} from 'exceljs';

import { mergeFailureReportLines } from '../utils/delete-failure-report';
import { isRunLogActive, warn } from '../logging/contrabass-run-log';
import { writeSavedArtifact } from '../logging/test-log';
import {
  isContrabassImageUploadRun,
  isContrabassIndividualRun,
  isViolaResourceDeleteTest,
  scenarioReportDir,
  stepsXlsxPath,
} from './paths';

export type StepResultRow = {
  testTitle: string;
  tcId: string;
  tcName: string;
  result: 'pass' | 'fail' | 'BLOCK' | '';
  error?: string;
};

export type PlannedStep = {
  tcId: string;
  tcName: string;
  displayId: string;
};

export function parseStepTitle(
  title: string,
) {
  const indent = title.match(/^\s*/)?.[0] ?? '';
  const trimmed = title.trim();
  const separator = trimmed.indexOf('|');

  if (separator === -1) {
    return {
      tcId: '',
      tcName: `${indent}${trimmed}`,
    };
  }

  return {
    tcId: `${indent}${trimmed.slice(0, separator).trim()}`,
    tcName: trimmed.slice(separator + 1).trim(),
  };
}

/*
 * 리포트/실행 결과 COUNT에 넣을 TC인지 확인합니다.
 * "- | 정리"처럼 tc_id 형식만 흉내 낸 runStep은 제외합니다.
 */
export function isReportableTcStep(
  tcId: string,
  tcName: string,
) {
  if (!tcId.trim() || !tcName.trim()) {
    return false;
  }

  return /^(?:INT[-_](?:VLA|CON)[-_]\d+|DEL-\d+)$/i.test(
    tcId.trim(),
  );
}

/*
 * spec의 runStep 제목에서 리포트에 넣을 TC 목록을 뽑습니다.
 * 실행되지 않은 항목을 BLOCK으로 채울 때 사용합니다.
 */
export function plannedStepsFromSpec(
  file: string,
): PlannedStep[] {
  let source = '';

  try {
    source = readFileSync(file, 'utf8');
  } catch {
    return [];
  }

  const constants = new Map<string, string>();

  for (const match of source.matchAll(
    /const\s+([A-Z_][A-Z0-9_]*)\s*=\s*(['"`])([^'"`]+)\2/g,
  )) {
    constants.set(match[1], match[3]);
  }

  const planned: PlannedStep[] = [];
  const seen = new Set<string>();

  for (const match of source.matchAll(
    /runStep\(\s*(?:\/\/[^\n]*\n\s*)*(?:([A-Z_][A-Z0-9_]*)|(['"`])([^'"`]+)\2)/g,
  )) {
    const title = match[1]
      ? constants.get(match[1])
      : match[3];

    if (!title) {
      continue;
    }

    const {
      tcId,
      tcName,
    } = parseStepTitle(title);

    if (!isReportableTcStep(tcId, tcName)) {
      continue;
    }

    const normalizedId = tcId.trim().toUpperCase().replace(/_/g, '-');

    if (seen.has(normalizedId)) {
      continue;
    }

    seen.add(normalizedId);
    planned.push({
      tcId: normalizedId,
      displayId: tcId.trim(),
      tcName,
    });
  }

  return planned;
}

function tcIdFromContrabassSpecPath(
  specPath: string,
): string {
  return basename(specPath, '.spec.ts')
    .replace(/^\d+_/, '');
}

export function contrabassTestTitleFromSpec(
  specPath: string,
): string {
  try {
    const source = readFileSync(specPath, 'utf8');
    const fromConst = source.match(
      /const\s+TC_TITLE\s*=\s*(['"`])([^'"`]+)\1/,
    );

    if (fromConst?.[2]) {
      return fromConst[2];
    }

    const fromTest = source.match(
      /test\(\s*(['"`])([^'"`]+)\1/,
    );

    if (fromTest?.[2]) {
      return fromTest[2];
    }
  } catch {
    // ignore
  }

  return tcIdFromContrabassSpecPath(specPath);
}

const passFill: FillPattern = {
  type: 'pattern',
  pattern: 'solid',
  fgColor: { argb: 'FFC6EFCE' },
};

const failFill: FillPattern = {
  type: 'pattern',
  pattern: 'solid',
  fgColor: { argb: 'FFFFC7CE' },
};

const blockFill: FillPattern = {
  type: 'pattern',
  pattern: 'solid',
  fgColor: { argb: 'FFD9D9D9' },
};

const headerFill: FillPattern = {
  type: 'pattern',
  pattern: 'solid',
  fgColor: { argb: 'FF1F4E79' },
};

export async function writeStepsXlsx(
  filePath: string,
  rows: StepResultRow[],
) {
  const workbook = new ExcelJS.Workbook();
  const sheet = workbook.addWorksheet(
    'Test Steps',
    {
      views: [
        {
          state: 'frozen',
          ySplit: 1,
        },
      ],
    },
  );

  sheet.columns = [
    { header: '테스트', key: 'testTitle', width: 28,},
    { header: 'tc_id', key: 'tcId', width: 18,},
    { header: 'tc_name', key: 'tcName', width: 48,},
    { header: '결과', key: 'result', width: 10,},
    { header: '에러', key: 'error', width: 80,},
  ];

  const header = sheet.getRow(1);
  header.font = {
    bold: true,
    color: { argb: 'FFFFFFFF' },
  };
  header.fill = headerFill;
  header.alignment = {
    vertical: 'middle',
  };

  for (const row of rows) {
    const added = sheet.addRow({
      testTitle: row.testTitle,
      tcId: row.tcId,
      tcName: row.tcName,
      result: row.result,
      error: row.error ?? '',
    });
    const resultCell = added.getCell(
      'result',
    );

    if (row.result === 'pass') {
      resultCell.fill = passFill;
      resultCell.font = {
        bold: true,
        color: { argb: 'FF006100' },
      };
    } else if (row.result === 'fail') {
      resultCell.fill = failFill;
      resultCell.font = {
        bold: true,
        color: { argb: 'FF9C0006' },
      };
    } else if (row.result === 'BLOCK') {
      resultCell.fill = blockFill;
      resultCell.font = {
        bold: true,
        color: { argb: 'FF595959' },
      };
    }
    added.alignment = {
      vertical: 'middle',
      wrapText: true,
    };
  }

  sheet.autoFilter = {
    from: 'A1',
    to: 'E1',
  };

  await mkdir(dirname(filePath), {
    recursive: true,
  });
  await workbook.xlsx.writeFile(filePath);
}

function cellText(
  value: ExcelJS.CellValue,
) {
  if (value == null) {
    return '';
  }

  if (
    typeof value === 'object'
    && 'error' in value
    && value.error != null
  ) {
    return String(value.error);
  }

  if (
    typeof value === 'object'
    && 'richText' in value
    && Array.isArray(value.richText)
  ) {
    return value.richText
      .map(part => part.text)
      .join('');
  }

  return String(value);
}

function parseResult(
  value: string,
): StepResultRow['result'] {
  const result = value.trim().toLowerCase();

  if (result === 'pass' || result === 'fail') {
    return result;
  }

  if (
    result === 'n/a'
    || result === '#n/a'
    || result === 'block'
  ) {
    return 'BLOCK';
  }

  if (result === '') {
    return '';
  }

  return 'fail';
}

export async function readStepsXlsx(
  filePath: string,
) {
  const workbook = new ExcelJS.Workbook();
  await workbook.xlsx.readFile(filePath);
  const sheet = workbook.getWorksheet('Test Steps')
    ?? workbook.worksheets[0];

  if (!sheet) {
    return [];
  }

  const rows: StepResultRow[] = [];

  sheet.eachRow((row, rowNumber) => {
    if (rowNumber === 1) {
      return;
    }

    rows.push({
      testTitle: cellText(row.getCell(1).value),
      tcId: cellText(row.getCell(2).value),
      tcName: cellText(row.getCell(3).value),
      result: parseResult(cellText(row.getCell(4).value)),
      error: cellText(row.getCell(5).value) || undefined,
    });
  });

  return rows;
}

const rowsByTest = new Map<
  string,
  StepResultRow[]
>();
const committedRows = new Map<
  string,
  StepResultRow[]
>();
const loggedXlsx = new Set<string>();
const saveTail = new Map<string, Promise<void>>();

function testKey(
  file: string,
  title: string,
) {
  return `${file}\0${title}`;
}

export function resetScenarioSteps(
  testInfo: TestInfo,
) {
  const key = testKey(
    testInfo.file,
    testInfo.title,
  );

  rowsByTest.delete(key);
  committedRows.delete(key);
  loggedXlsx.delete(key);
  saveTail.delete(key);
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
  const rows = rowsByTest.get(key)
    ?? committedRows.get(key)?.map(item => ({ ...item }))
    ?? [];

  rows.push({
    testTitle: testInfo.title,
    ...row,
  });
  rowsByTest.set(key, rows);
}

function normalizeTcId(tcId: string) {
  return tcId.trim().toUpperCase().replace(/_/g, '-');
}

/*
 * 같은 tc_id로 runStep을 여러 번 호출하면 기록도 여러 줄입니다.
 * xlsx에는 TC당 한 줄만 쓰므로, 한 번이라도 fail이면 fail로 남깁니다.
 */
function mergeStepResults(
  earlier: StepResultRow,
  later: StepResultRow,
): StepResultRow {
  const resultRank = (result: StepResultRow['result']) => (
    result === 'fail'
      ? 3
      : result === 'pass'
        ? 2
        : result === 'BLOCK'
          ? 1
          : 0
  );
  const result = resultRank(earlier.result) >= resultRank(later.result)
    ? earlier.result
    : later.result;
  const error = mergeFailureReportLines(
    earlier.error ?? '',
    later.error ?? '',
  );

  return {
    testTitle: later.testTitle,
    tcId: earlier.tcId,
    tcName: earlier.tcName,
    result,
    error: error || undefined,
  };
}

function recordedRowsByTcId(
  recorded: StepResultRow[],
) {
  const recordedById = new Map<string, StepResultRow>();

  for (const row of recorded) {
    const id = normalizeTcId(row.tcId);
    const existing = recordedById.get(id);
    recordedById.set(
      id,
      existing ? mergeStepResults(existing, row) : row,
    );
  }

  return recordedById;
}

/*
 * 모듈 병합 시 spec·runStep 계획에 있으나 xlsx가 없던 TC는 BLOCK(또는 빈칸)으로 채웁니다.
 */
export function buildContrabassModuleReportRows(
  specPaths: string[],
  recorded: StepResultRow[],
  options?: {
    unrecordedResult?: 'BLOCK' | '';
  },
): StepResultRow[] {
  const unrecordedResult = options?.unrecordedResult ?? 'BLOCK';
  const byId = recordedRowsByTcId(recorded);
  const used = new Set<string>();
  const rows: StepResultRow[] = [];

  for (const specPath of specPaths) {
    const testTitle = contrabassTestTitleFromSpec(specPath);
    const planned = plannedStepsFromSpec(specPath);
    const steps = planned.length > 0
      ? planned.map(plan => ({
        tcId: plan.displayId,
        tcName: plan.tcName,
        normalized: normalizeTcId(plan.tcId),
      }))
      : [{
        tcId: tcIdFromContrabassSpecPath(specPath),
        tcName: parseStepTitle(testTitle).tcName || testTitle,
        normalized: normalizeTcId(
          tcIdFromContrabassSpecPath(specPath),
        ),
      }];

    for (const step of steps) {
      used.add(step.normalized);
      const existing = byId.get(step.normalized);

      rows.push(
        existing ?? {
          testTitle,
          tcId: step.tcId,
          tcName: step.tcName,
          result: unrecordedResult,
        },
      );
    }
  }

  for (const [id, row] of byId) {
    if (!used.has(id)) {
      rows.push(row);
    }
  }

  return rows;
}

function withUnrunSteps(
  testTitle: string,
  file: string,
  recorded: StepResultRow[],
) {
  const planned = plannedStepsFromSpec(file);

  if (planned.length === 0) {
    return recorded;
  }

  const recordedById = recordedRowsByTcId(recorded);
  const used = new Set<string>();
  const rows: StepResultRow[] = [];

  for (const plan of planned) {
    const existing = recordedById.get(plan.tcId);

    if (existing) {
      rows.push(existing);
      used.add(plan.tcId);
      continue;
    }

    rows.push({
      testTitle,
      tcId: plan.tcId,
      tcName: plan.tcName,
      result: 'BLOCK',
    });
  }

  for (const [id, row] of recordedById) {
    if (!used.has(id)) {
      rows.push(row);
    }
  }

  return rows;
}

/*
 * 단계 기록과 fixture 저장이 겹쳐도 마지막 결과가 파일에 남도록
 * 같은 TC의 저장은 한 줄로 이어 실행합니다.
 */
export function saveScenarioStepsXlsx(
  testInfo: TestInfo,
) {
  if (isViolaResourceDeleteTest(testInfo.file)) {
    return Promise.resolve();
  }

  const key = testKey(
    testInfo.file,
    testInfo.title,
  );
  const previous = saveTail.get(key) ?? Promise.resolve();
  const current = previous
    .catch(() => undefined)
    .then(() => persistScenarioSteps(testInfo, key));
  const tracked = current.finally(() => {
    if (saveTail.get(key) === tracked) {
      saveTail.delete(key);
    }
  });

  saveTail.set(key, tracked);
  return tracked;
}

function contrabassImageUploadStepsXlsxPath(
  testInfo: TestInfo,
): string | undefined {
  const { tcId } = parseStepTitle(testInfo.title);
  const normalized = tcId
    .trim()
    .toUpperCase()
    .replace(/_/g, '-');

  if (!/^INT-CON-\d{3}$/.test(normalized)) {
    return undefined;
  }

  return join(
    scenarioReportDir(testInfo.file),
    `${normalized}.xlsx`,
  );
}

function resolveStepsXlsxPath(
  testInfo: TestInfo,
): string {
  if (isContrabassImageUploadRun(testInfo.file)) {
    const imageUploadPath = contrabassImageUploadStepsXlsxPath(
      testInfo,
    );

    if (imageUploadPath) {
      return imageUploadPath;
    }
  }

  return stepsXlsxPath(testInfo.file);
}

async function persistScenarioSteps(
  testInfo: TestInfo,
  key: string,
) {
  const recorded = rowsByTest.get(key) ?? [];

  if (
    recorded.length === 0
    && committedRows.has(key)
  ) {
    return;
  }

  if (recorded.length > 0) {
    rowsByTest.delete(key);
  }

  const rows = (
    isContrabassIndividualRun()
    || isContrabassImageUploadRun(testInfo.file)
  )
    ? recorded
    : withUnrunSteps(
      testInfo.title,
      testInfo.file,
      recorded,
    );

  if (rows.length === 0) {
    return;
  }

  const filePath = resolveStepsXlsxPath(testInfo);

  try {
    await writeStepsXlsx(filePath, rows);

    if (recorded.length > 0) {
      committedRows.set(
        key,
        recorded.map(row => ({ ...row })),
      );
    }

    if (isRunLogActive() && !loggedXlsx.has(key)) {
      const hasRecordedResult = rows.some(
        row => row.result === 'pass' || row.result === 'fail',
      );

      if (hasRecordedResult) {
        writeSavedArtifact('증적', 'xlsx', filePath);
      }

      loggedXlsx.add(key);
    }
  } catch (error) {
    if (recorded.length > 0) {
      const pending = rowsByTest.get(key) ?? [];
      rowsByTest.set(key, [
        ...recorded,
        ...pending,
      ]);
    }

    const reason =
      error instanceof Error
        ? error.message
        : String(error);

    if (isRunLogActive()) {
      warn(`단계 결과 저장 실패: ${reason}`);
    } else {
      console.error(
        `\n단계 결과 저장 실패: ${filePath}\n${reason}\n`,
      );
    }
  }
}
