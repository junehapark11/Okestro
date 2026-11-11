import {
  readdirSync,
  statSync,
  unlinkSync,
} from 'node:fs';
import {
  join,
} from 'node:path';

import {
  isTcStepsXlsxInRunDir,
  mergedScenarioReportFileName,
  runReportFolderName,
} from '../report-names.mjs';
import {
  readStepsXlsx,
  writeStepsXlsxPlain,
} from '../steps-xlsx.mjs';

export async function finalizeViolaScenarioReport({
  rootDir,
  scenarioName,
  runStamp,
  runStartedAt,
  executionNetwork = process.env.TEST_EXECUTION?.trim() ?? '',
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
    const rows = await readStepsXlsx(filePath, {
      resultFormat: 'playwright',
    });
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

  await writeStepsXlsxPlain(outputPath, allRows);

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
