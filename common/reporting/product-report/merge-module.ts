import {
  existsSync,
  readdirSync,
  statSync,
  unlinkSync,
} from 'node:fs';
import { rmdir } from 'node:fs/promises';
import {
  basename,
  dirname,
  join,
  resolve,
} from 'node:path';

import type { FullConfig } from '@playwright/test';

import {
  CONTRABASS_IMAGE_UPLOAD_CANONICAL_FILE,
  copyImageUploadEvidenceToRunDir,
  finalizeContrabassImageUploadRows,
} from './contrabass-image-upload-evidence';
import {
  listContrabassSpecFiles,
  postprocessContrabassIndividualCreateRun,
} from './contrabass-individual-postprocess';
import {
  contrabassImageUploadRunFolderName,
  isLegacyContrabassModuleMergeFileName,
  isRunReportFolderEntry,
  isTcStepsXlsxInRunDir,
  mergedScenarioReportFileName,
  runReportFolderName,
  runStampFromReportFolder,
} from '../report-names';
import {
  CONTRABASS_SUITE_VIDEO_DIR,
  isContrabassImageUploadRun,
  isContrabassIndividualRun,
} from '../paths';
import {
  buildContrabassModuleReportRows,
  readStepsXlsx,
  type StepResultRow,
  writeStepsXlsx,
} from '../scenario-steps';

type ContrabassFlow = 'create' | 'delete';

type RunXlsxFile = {
  tcId: string;
  filePath: string;
  mtimeMs: number;
};

const CONTRABASS_PRECONDITIONS_MODULE = '01_preconditions';
const CONTRABASS_IMAGE_UPLOAD_REPORT_FILE =
  CONTRABASS_IMAGE_UPLOAD_CANONICAL_FILE;
const CONTRABASS_IMAGE_UPLOAD_TC_IDS = new Set([
  'INT-CON-004',
  'INT-CON-010',
]);

function isPreconditionsCreateModule(
  moduleReportDir: string,
  flow: ContrabassFlow,
) {
  return flow === 'create'
    && basename(moduleReportDir) === CONTRABASS_PRECONDITIONS_MODULE;
}

function canonicalImageUploadReportPath(
  moduleReportDir: string,
) {
  return join(
    moduleReportDir,
    CONTRABASS_IMAGE_UPLOAD_REPORT_FILE,
  );
}

function isImageUploadTcId(
  tcId: string,
) {
  const normalized = tcId.trim().toUpperCase();

  return [...CONTRABASS_IMAGE_UPLOAD_TC_IDS].some(
    id => normalized.startsWith(id),
  );
}

function runIncludesImageUpload(
  xlsxFiles: RunXlsxFile[],
) {
  return xlsxFiles.some(
    ({ tcId }) => isImageUploadTcId(tcId),
  );
}

function isImageUploadOnlyRun(
  xlsxFiles: RunXlsxFile[],
) {
  return xlsxFiles.length > 0
    && xlsxFiles.every(
      ({ tcId }) => isImageUploadTcId(tcId),
    );
}

function cleanupRunDirStepXlsx(
  runDir: string,
  xlsxFiles: RunXlsxFile[],
) {
  for (const { filePath } of xlsxFiles) {
    try {
      unlinkSync(filePath);
    } catch {
      // ignore
    }
  }

  for (const file of readdirSync(runDir)) {
    if (
      isLegacyContrabassModuleMergeFileName(file)
      || isTcStepsXlsxInRunDir(file)
    ) {
      try {
        unlinkSync(join(runDir, file));
      } catch {
        // ignore
      }
    }
  }
}

function normalizeUploadTcId(tcId: string) {
  return tcId.trim().toUpperCase().replace(/_/g, '-');
}

async function persistCanonicalImageUploadReport(
  moduleReportDir: string,
  sourcePath: string,
) {
  const incoming = await readStepsXlsx(sourcePath);

  if (incoming.length === 0) {
    return;
  }

  const outPath = canonicalImageUploadReportPath(moduleReportDir);
  const sourceTcId = normalizeUploadTcId(
    basename(sourcePath, '.xlsx'),
  );
  let existing: StepResultRow[] = [];

  try {
    if (existsSync(outPath)) {
      existing = await readStepsXlsx(outPath);
    }
  } catch {
    existing = [];
  }

  const byId = new Map(
    existing.map(row => [
      normalizeUploadTcId(row.tcId),
      row,
    ]),
  );

  for (const row of incoming) {
    if (!isImageUploadTcId(row.tcId)) {
      continue;
    }

    if (normalizeUploadTcId(row.tcId) !== sourceTcId) {
      continue;
    }

    byId.set(
      normalizeUploadTcId(row.tcId),
      row,
    );
  }

  await writeStepsXlsx(
    outPath,
    finalizeContrabassImageUploadRows([...byId.values()]),
  );
}

async function loadCanonicalImageUploadRows(
  moduleReportDir: string,
): Promise<StepResultRow[]> {
  const path = canonicalImageUploadReportPath(moduleReportDir);

  if (!existsSync(path)) {
    return [];
  }

  try {
    const rows = await readStepsXlsx(path);

    return finalizeContrabassImageUploadRows(rows);
  } catch {
    return [];
  }
}

function orderPreconditionsWithImageUploadFirst(
  rows: StepResultRow[],
): StepResultRow[] {
  const uploadRows: StepResultRow[] = [];
  const rest: StepResultRow[] = [];

  for (const row of rows) {
    if (isImageUploadTcId(row.tcId)) {
      uploadRows.push(row);
    } else {
      rest.push(row);
    }
  }

  return [...uploadRows, ...rest];
}

function executionNetworkFromEnv(): string {
  return process.env.TEST_EXECUTION?.trim() ?? '';
}

function tcIdFromSpecPath(
  specPath: string,
) {
  return basename(specPath, '.spec.ts')
    .replace(/^\d+_/, '');
}

function currentRunDirs(
  moduleReportDir: string,
) {
  const stamp = process.env.RUN_STAMP?.trim() ?? '';

  if (
    /^\d{12}$/.test(stamp)
    && isContrabassImageUploadRun()
  ) {
    const stamped = join(
      moduleReportDir,
      contrabassImageUploadRunFolderName(stamp),
    );

    try {
      return statSync(stamped).isDirectory()
        ? [stamped]
        : [];
    } catch {
      return [];
    }
  }

  if (!/^\d{12}$/.test(stamp)) {
    return readdirSync(moduleReportDir)
      .filter(entry => isRunReportFolderEntry(entry))
      .map(entry => join(moduleReportDir, entry))
      .filter(path => {
        try {
          return statSync(path).isDirectory();
        } catch {
          return false;
        }
      });
  }

  const folderName = runReportFolderName(
    stamp,
    executionNetworkFromEnv(),
  );
  const stamped = join(moduleReportDir, folderName);

  try {
    return statSync(stamped).isDirectory()
      ? [stamped]
      : [];
  } catch {
    return [];
  }
}

function collectRunXlsxFiles(
  moduleReportDir: string,
  runStartedAt: number,
  flow: ContrabassFlow,
): RunXlsxFile[] {
  if (flow === 'delete') {
    const files: RunXlsxFile[] = [];

    for (const subPath of currentRunDirs(moduleReportDir)) {
      for (const file of readdirSync(subPath)) {
        if (!isTcStepsXlsxInRunDir(file)) {
          continue;
        }

        const filePath = join(subPath, file);
        const { mtimeMs } = statSync(filePath);

        if (mtimeMs < runStartedAt - 1_000) {
          continue;
        }

        files.push({
          tcId: basename(file, '.xlsx'),
          filePath,
          mtimeMs,
        });
      }
    }

    return files.sort(
      (a, b) => a.filePath.localeCompare(b.filePath),
    );
  }

  const latestByTcId = new Map<string, RunXlsxFile>();

  for (const subPath of currentRunDirs(moduleReportDir)) {
    for (const file of readdirSync(subPath)) {
      if (!isTcStepsXlsxInRunDir(file)) {
        continue;
      }

      const filePath = join(subPath, file);
      const { mtimeMs } = statSync(filePath);

      if (mtimeMs < runStartedAt - 1_000) {
        continue;
      }

      const tcId = basename(file, '.xlsx');
      const existing = latestByTcId.get(tcId);

      if (
        !existing
        || mtimeMs > existing.mtimeMs
      ) {
        latestByTcId.set(tcId, {
          tcId,
          filePath,
          mtimeMs,
        });
      }
    }
  }

  return [...latestByTcId.values()];
}

function resolveModuleReportDirs(
  rootDir: string,
  target: string,
  flow: ContrabassFlow,
) {
  const normalized = target.replaceAll(
    '\\',
    '/',
  );
  const reportRoot = resolve(
    rootDir,
    `report/run/contrabass/${flow}`,
  );

  try {
    if (!statSync(reportRoot).isDirectory()) {
      return [];
    }
  } catch {
    return [];
  }

  const moduleMatch = normalized.match(
    new RegExp(
      `product/contrabass/${flow}/(\\d+_[^/]+)`,
    ),
  );

  if (moduleMatch) {
    return [
      join(
        reportRoot,
        moduleMatch[1],
      ),
    ];
  }

  if (
    normalized === `product/contrabass/${flow}`
    || normalized.endsWith(`/contrabass/${flow}`)
  ) {
    return readdirSync(reportRoot)
      .filter(name => (
        statSync(join(reportRoot, name))
          .isDirectory()
      ))
      .map(name => join(reportRoot, name));
  }

  return [];
}

function sortXlsxFilesBySpecOrder(
  rootDir: string,
  moduleReportDir: string,
  xlsxFiles: RunXlsxFile[],
) {
  const moduleName = basename(moduleReportDir);
  const productModulePath = resolve(
    rootDir,
    'product/contrabass/create',
    moduleName,
  );

  let tcOrder: string[] = [];

  try {
    tcOrder = listContrabassSpecFiles(productModulePath)
      .map(tcIdFromSpecPath);
  } catch {
    tcOrder = [];
  }

  const orderIndex = new Map(
    tcOrder.map((tcId, index) => [tcId, index]),
  );

  return [...xlsxFiles].sort((a, b) => {
    const indexA = orderIndex.get(a.tcId) ?? Number.MAX_SAFE_INTEGER;
    const indexB = orderIndex.get(b.tcId) ?? Number.MAX_SAFE_INTEGER;

    if (indexA !== indexB) {
      return indexA - indexB;
    }

    return a.tcId.localeCompare(b.tcId);
  });
}

function rowsWithFailIfAnyFailed(
  rows: StepResultRow[],
): StepResultRow[] {
  const hasFail = rows.some(
    row => row.result === 'fail',
  );

  if (!hasFail) {
    return rows;
  }

  return rows.map(row => (
    row.result === 'BLOCK'
      ? {
        ...row,
        result: 'fail' as const,
        error: row.error || '동일 실행에서 다른 삭제 항목이 실패했습니다.',
      }
      : row
  ));
}

async function mergeContrabassModuleReportsForFlow({
  rootDir,
  target,
  runStartedAt,
  flow,
}: {
  rootDir: string;
  target: string;
  runStartedAt: number;
  flow: ContrabassFlow;
}) {
  const moduleReportDirs = resolveModuleReportDirs(
    rootDir,
    target,
    flow,
  );
  const mergedPaths: string[] = [];

  for (const moduleReportDir of moduleReportDirs) {
    let xlsxFiles = collectRunXlsxFiles(
      moduleReportDir,
      runStartedAt,
      flow,
    );

    if (flow === 'create') {
      xlsxFiles = sortXlsxFilesBySpecOrder(
        rootDir,
        moduleReportDir,
        xlsxFiles,
      );
    }

    const preconditionsCreate = isPreconditionsCreateModule(
      moduleReportDir,
      flow,
    );
    const includesImageUpload = runIncludesImageUpload(xlsxFiles);

    if (xlsxFiles.length === 0) {
      continue;
    }

    if (preconditionsCreate && includesImageUpload) {
      for (const file of xlsxFiles) {
        if (!isImageUploadTcId(file.tcId)) {
          continue;
        }

        await persistCanonicalImageUploadReport(
          moduleReportDir,
          file.filePath,
        );
      }
    }

    const runDir = dirname(xlsxFiles[0].filePath);

    if (
      preconditionsCreate
      && isImageUploadOnlyRun(xlsxFiles)
    ) {
      cleanupRunDirStepXlsx(runDir, xlsxFiles);
      console.log(
        `\n이미지 업로드 리포트 저장: ${canonicalImageUploadReportPath(moduleReportDir)}\n`,
      );
      continue;
    }

    const allRows: StepResultRow[] = [];

    for (const { filePath } of xlsxFiles) {
      const rows = await readStepsXlsx(filePath);
      allRows.push(...rows);
    }

    if (
      preconditionsCreate
      && !includesImageUpload
    ) {
      allRows.push(
        ...await loadCanonicalImageUploadRows(moduleReportDir),
      );
      copyImageUploadEvidenceToRunDir(
        moduleReportDir,
        runDir,
      );
    }

    const scenarioName = basename(moduleReportDir);
    const moduleName = basename(moduleReportDir);
    const productModulePath = resolve(
      rootDir,
      `product/contrabass/${flow}`,
      moduleName,
    );
    let specFiles: string[] = [];

    try {
      specFiles = listContrabassSpecFiles(productModulePath);
    } catch {
      specFiles = [];
    }

    let mergedRows = specFiles.length > 0
      ? buildContrabassModuleReportRows(specFiles, allRows)
      : allRows;

    if (mergedRows.length === 0) {
      continue;
    }

    const stamp = runStampFromReportFolder(
      basename(runDir),
    );
    let rowsToWrite = flow === 'delete'
      ? rowsWithFailIfAnyFailed(mergedRows)
      : mergedRows;

    if (preconditionsCreate) {
      rowsToWrite = orderPreconditionsWithImageUploadFirst(rowsToWrite);
    }
    const outputPath = join(
      moduleReportDir,
      mergedScenarioReportFileName(
        scenarioName,
        executionNetworkFromEnv(),
        stamp,
      ),
    );

    await writeStepsXlsx(outputPath, rowsToWrite);
    mergedPaths.push(outputPath);

    cleanupRunDirStepXlsx(runDir, xlsxFiles);

    console.log(
      `\n병합 리포트 저장: ${outputPath}\n`,
    );
  }

  return mergedPaths;
}

async function runContrabassModuleMergeTeardown(
  flow: ContrabassFlow,
) {
  if (process.env.PW_AUTH_PRODUCT !== 'contrabass') {
    return;
  }

  const target = process.env.PW_CONTRABASS_MERGE_TARGET;
  const runStartedAt = Number(
    process.env.PW_RUN_STARTED_AT ?? '',
  );

  if (
    !target?.includes(`product/contrabass/${flow}`)
    || !Number.isFinite(runStartedAt)
    || runStartedAt <= 0
  ) {
    return;
  }

  if (isContrabassIndividualRun()) {
    if (flow === 'create') {
      await postprocessContrabassIndividualCreateRun({
        rootDir: process.cwd(),
        target,
      });
    }

    return;
  }

  await mergeContrabassModuleReportsForFlow({
    rootDir: process.cwd(),
    target,
    runStartedAt,
    flow,
  });
}

async function removeEmptyDirectory(directory: string): Promise<boolean> {
  try {
    await rmdir(directory);
    return true;
  } catch (error) {
    const code = (error as NodeJS.ErrnoException).code;
    if (code !== 'ENOENT' && code !== 'ENOTEMPTY' && code !== 'EEXIST') {
      console.warn('[Contrabass] 임시 증적 폴더 정리 실패:', directory, error);
    }
    return false;
  }
}

export default async function mergeContrabassTeardown(config: FullConfig) {
  try {
    await runContrabassModuleMergeTeardown('create');
    await runContrabassModuleMergeTeardown('delete');
  } finally {
    // 모든 워커가 영상 저장을 마친 뒤 실행 단위의 빈 폴더만 지웁니다.
    const outputDir = config.projects.find(
      project => project.name === 'contrabass-chromium',
    )?.outputDir;
    if (outputDir && await removeEmptyDirectory(join(outputDir, CONTRABASS_SUITE_VIDEO_DIR))) {
      await removeEmptyDirectory(outputDir);
    }
  }
}
