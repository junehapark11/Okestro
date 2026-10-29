import {
  readdirSync,
  statSync,
  unlinkSync,
} from 'node:fs';
import {
  join,
} from 'node:path';

import ExcelJS from 'exceljs';

import {
  isTcStepsXlsxInRunDir,
  mergedScenarioReportFileName,
  runReportFolderName,
} from './report-names.mjs';

async function readStepsXlsx(filePath) {
  const workbook = new ExcelJS.Workbook();
  await workbook.xlsx.readFile(filePath);
  const sheet = workbook.getWorksheet('Test Steps')
    ?? workbook.worksheets[0];

  if (!sheet) {
    return [];
  }

  const rows = [];

  sheet.eachRow((row, rowNumber) => {
    if (rowNumber === 1) {
      return;
    }

    rows.push({
      testTitle: String(row.getCell(1).value ?? ''),
      tcId: String(row.getCell(2).value ?? ''),
      tcName: String(row.getCell(3).value ?? ''),
      result: String(row.getCell(4).value ?? '').trim().toLowerCase(),
      error: String(row.getCell(5).value ?? ''),
    });
  });

  return rows;
}

async function writeStepsXlsx(filePath, rows) {
  const workbook = new ExcelJS.Workbook();
  const sheet = workbook.addWorksheet('Test Steps');

  sheet.columns = [
    { header: 'Test Title', key: 'testTitle', width: 40 },
    { header: 'TC ID', key: 'tcId', width: 18 },
    { header: 'TC Name', key: 'tcName', width: 48 },
    { header: 'Result', key: 'result', width: 12 },
    { header: 'Error', key: 'error', width: 64 },
  ];

  for (const row of rows) {
    sheet.addRow(row);
  }

  await workbook.xlsx.writeFile(filePath);
}

export async function finalizeViolaScenarioReport({
  rootDir,
  scenarioName,
  runStamp,
  runStartedAt,
  executionNetwork = process.env.PW_EXECUTION_NETWORK?.trim() ?? '',
}) {
  if (!/^\d{12}$/.test(runStamp)) {
    return;
  }

  const moduleReportDir = join(
    rootDir,
    'report',
    'run',
    'viola',
    scenarioName,
  );
  const runDir = join(
    moduleReportDir,
    runReportFolderName(runStamp, executionNetwork),
  );

  try {
    if (!statSync(runDir).isDirectory()) {
      return;
    }
  } catch {
    return;
  }

  const sourceFiles = [];

  for (const file of readdirSync(runDir)) {
    if (!isTcStepsXlsxInRunDir(file)) {
      continue;
    }

    const filePath = join(runDir, file);
    const { mtimeMs } = statSync(filePath);

    if (
      Number.isFinite(runStartedAt)
      && runStartedAt > 0
      && mtimeMs < runStartedAt - 1_000
    ) {
      continue;
    }

    sourceFiles.push(filePath);
  }

  if (sourceFiles.length === 0) {
    return;
  }

  const allRows = [];

  for (const filePath of sourceFiles) {
    const rows = await readStepsXlsx(filePath);
    allRows.push(...rows);
  }

  if (allRows.length === 0) {
    return;
  }

  const outputPath = join(
    moduleReportDir,
    mergedScenarioReportFileName(
      scenarioName,
      executionNetwork,
      runStamp,
    ),
  );

  await writeStepsXlsx(outputPath, allRows);

  for (const filePath of sourceFiles) {
    try {
      unlinkSync(filePath);
    } catch {
      // ignore
    }
  }

  console.log(
    `\n시나리오 리포트 저장: ${outputPath}\n`,
  );
}
