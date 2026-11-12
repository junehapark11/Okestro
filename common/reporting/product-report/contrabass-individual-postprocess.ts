import {
  existsSync,
  mkdirSync,
  readdirSync,
  renameSync,
  statSync,
  unlinkSync,
  copyFileSync,
} from 'node:fs';
import {
  basename,
  join,
  resolve,
} from 'node:path';

import {
  isContrabassIndividualRun,
  ensureRunStamp,
} from '../paths';
import {
  compareContrabassRunStamp,
  contrabassIndividualRunFolderName,
  contrabassIndividualXlsxFileName,
  isMergedScenarioReportFileName,
  mergedScenarioReportFileName,
  parseContrabassIndividualXlsxFileName,
  parseContrabassIntegratedXlsxFileName,
  runReportFolderName,
  sanitizeReportNameSegment,
} from '../report-names';
import {
  buildContrabassModuleReportRows,
  readStepsXlsx,
  type StepResultRow,
  writeStepsXlsx,
} from '../scenario-steps';
import {
  CONTRABASS_IMAGE_UPLOAD_CANONICAL_FILE,
  copyImageUploadEvidenceToRunDir,
  finalizeContrabassImageUploadRows,
} from './contrabass-image-upload-evidence';

const IMAGE_EXT = /\.(png|jpe?g)$/i;
const CONTRABASS_IMAGE_UPLOAD_SPEC = '10_INT-CON-004.spec.ts';
const CONTRABASS_PRECONDITIONS_MODULE = '01_preconditions';
const IMAGE_UPLOAD_TC = new Set([
  'INT-CON-004',
  'INT-CON-010',
]);

function normalizeTcId(tcId: string): string {
  return tcId.trim().toUpperCase().replace(/_/g, '-');
}

function executionNetworkFromEnv(): string {
  return process.env.TEST_EXECUTION?.trim() ?? '';
}

function networksMatch(
  a: string,
  b: string,
): boolean {
  return sanitizeReportNameSegment(a)
    === sanitizeReportNameSegment(b);
}

function tcIdFromMergeTarget(
  target: string,
): string | undefined {
  const normalized = target.replaceAll('\\', '/');
  const match = normalized.match(
    /\/(\d+_)?(INT-CON-\d{3})\.spec\.ts$/,
  );

  return match?.[2]?.toUpperCase();
}

type ContrabassIntegratedReportMeta = NonNullable<
  ReturnType<typeof parseContrabassIntegratedXlsxFileName>
>;

function listIntegratedReports(
  moduleReportDir: string,
  scenarioName: string,
): ContrabassIntegratedReportMeta[] {
  const items: ContrabassIntegratedReportMeta[] = [];

  try {
    for (const name of readdirSync(moduleReportDir)) {
      if (
        !isMergedScenarioReportFileName(name)
        || name === CONTRABASS_IMAGE_UPLOAD_CANONICAL_FILE
      ) {
        continue;
      }

      const parsed = parseContrabassIntegratedXlsxFileName(
        name,
        scenarioName,
      );

      if (parsed) {
        items.push(parsed);
      }
    }
  } catch {
    return [];
  }

  return items;
}

function latestIntegratedForNetwork(
  moduleReportDir: string,
  scenarioName: string,
  network: string,
): ContrabassIntegratedReportMeta | null {
  const candidates = listIntegratedReports(
    moduleReportDir,
    scenarioName,
  ).filter(item => networksMatch(item.network, network));

  if (candidates.length === 0) {
    return null;
  }

  return [...candidates].sort((a, b) => (
    compareContrabassRunStamp(b.stamp, a.stamp)
  ))[0];
}

function listIndividualReportsForNetwork(
  moduleReportDir: string,
  network: string,
) {
  const byTcId = new Map<string, {
    tcId: string;
    stamp: string;
    filePath: string;
  }>();

  try {
    for (const name of readdirSync(moduleReportDir)) {
      const parsed = parseContrabassIndividualXlsxFileName(name);

      if (
        !parsed
        || !networksMatch(parsed.network, network)
      ) {
        continue;
      }

      const filePath = join(moduleReportDir, name);
      const existing = byTcId.get(parsed.tcId);

      if (
        !existing
        || compareContrabassRunStamp(
          parsed.stamp,
          existing.stamp,
        ) > 0
      ) {
        byTcId.set(parsed.tcId, {
          tcId: parsed.tcId,
          stamp: parsed.stamp,
          filePath,
        });
      }
    }
  } catch {
    return [];
  }

  return [...byTcId.values()];
}

function replaceRowsForTcId(
  baseRows: StepResultRow[],
  tcId: string,
  patchRows: StepResultRow[],
): StepResultRow[] {
  const key = normalizeTcId(tcId);
  const rest = baseRows.filter(
    row => normalizeTcId(row.tcId) !== key,
  );
  const patched = patchRows.filter(
    row => normalizeTcId(row.tcId) === key,
  );

  return [...rest, ...patched];
}

function patchTcImages(
  integratedDir: string,
  individualDir: string,
  tcId: string,
) {
  const prefix = normalizeTcId(tcId);

  let integratedFiles: string[] = [];
  let individualFiles: string[] = [];

  try {
    integratedFiles = readdirSync(integratedDir);
  } catch {
    return;
  }

  try {
    individualFiles = readdirSync(individualDir);
  } catch {
    return;
  }

  for (const file of integratedFiles) {
    if (
      !IMAGE_EXT.test(file)
      || !file.toUpperCase().startsWith(prefix)
    ) {
      continue;
    }

    if (/-old\.(png|jpe?g)$/i.test(file)) {
      try {
        unlinkSync(join(integratedDir, file));
      } catch {
        // ignore
      }
    }
  }

  for (const file of integratedFiles) {
    if (
      !IMAGE_EXT.test(file)
      || !file.toUpperCase().startsWith(prefix)
      || /-old\.(png|jpe?g)$/i.test(file)
    ) {
      continue;
    }

    const ext = file.match(IMAGE_EXT)?.[0] ?? '.png';
    const base = file.replace(IMAGE_EXT, '');

    try {
      renameSync(
        join(integratedDir, file),
        join(integratedDir, `${base}-old${ext}`),
      );
    } catch {
      // ignore
    }
  }

  for (const file of individualFiles) {
    if (
      !IMAGE_EXT.test(file)
      || !file.toUpperCase().startsWith(prefix)
    ) {
      continue;
    }

    try {
      copyFileSync(
        join(individualDir, file),
        join(integratedDir, file),
      );
    } catch {
      // ignore
    }
  }
}

function renameIntegratedStampArtifacts({
  moduleReportDir,
  scenarioName,
  network,
  oldStamp,
  newStamp,
}: {
  moduleReportDir: string;
  scenarioName: string;
  network: string;
  oldStamp: string;
  newStamp: string;
}) {
  const oldXlsx = join(
    moduleReportDir,
    mergedScenarioReportFileName(
      scenarioName,
      network,
      oldStamp,
    ),
  );
  const newXlsx = join(
    moduleReportDir,
    mergedScenarioReportFileName(
      scenarioName,
      network,
      newStamp,
    ),
  );

  if (existsSync(oldXlsx) && oldXlsx !== newXlsx) {
    renameSync(oldXlsx, newXlsx);
  }

  const oldDir = join(
    moduleReportDir,
    runReportFolderName(oldStamp, network),
  );
  const newDir = join(
    moduleReportDir,
    runReportFolderName(newStamp, network),
  );

  if (
    existsSync(oldDir)
    && oldDir !== newDir
    && !existsSync(newDir)
  ) {
    renameSync(oldDir, newDir);
  } else if (!existsSync(newDir)) {
    mkdirSync(newDir, { recursive: true });
  }

  return {
    integratedDir: existsSync(newDir) ? newDir : oldDir,
    integratedXlsx: existsSync(newXlsx) ? newXlsx : oldXlsx,
  };
}

async function loadImageUploadCanonicalRows(
  moduleReportDir: string,
): Promise<StepResultRow[]> {
  const path = join(
    moduleReportDir,
    CONTRABASS_IMAGE_UPLOAD_CANONICAL_FILE,
  );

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
  const upload: StepResultRow[] = [];
  const rest: StepResultRow[] = [];

  for (const row of rows) {
    if (IMAGE_UPLOAD_TC.has(normalizeTcId(row.tcId))) {
      upload.push(row);
    } else {
      rest.push(row);
    }
  }

  return [...upload, ...rest];
}

async function synthesizeIntegratedReport({
  rootDir,
  moduleReportDir,
  scenarioName,
  network,
  stamp,
  flow,
}: {
  rootDir: string;
  moduleReportDir: string;
  scenarioName: string;
  network: string;
  stamp: string;
  flow: 'create';
}) {
  const individuals = listIndividualReportsForNetwork(
    moduleReportDir,
    network,
  );

  if (individuals.length < 2) {
    return;
  }

  let allRows: StepResultRow[] = [];

  for (const { filePath } of individuals) {
    const rows = await readStepsXlsx(filePath);
    allRows.push(...rows);
  }

  const preconditions = scenarioName === CONTRABASS_PRECONDITIONS_MODULE;

  if (preconditions) {
    allRows.push(
      ...await loadImageUploadCanonicalRows(moduleReportDir),
    );
  }

  const productModulePath = resolve(
    rootDir,
    `product/contrabass/${flow}`,
    scenarioName,
  );
  let specFiles: string[] = [];

  try {
    specFiles = listContrabassSpecFiles(productModulePath);
  } catch {
    specFiles = [];
  }

  let mergedRows = specFiles.length > 0
    ? buildContrabassModuleReportRows(specFiles, allRows, {
      unrecordedResult: '',
    })
    : allRows;

  if (preconditions) {
    mergedRows = orderPreconditionsWithImageUploadFirst(mergedRows);
  }

  const runDir = join(
    moduleReportDir,
    runReportFolderName(stamp, network),
  );
  mkdirSync(runDir, { recursive: true });

  if (preconditions) {
    copyImageUploadEvidenceToRunDir(
      moduleReportDir,
      runDir,
    );
  }

  for (const ind of individuals) {
    const parsed = parseContrabassIndividualXlsxFileName(
      basename(ind.filePath),
    );

    if (!parsed) {
      continue;
    }

    const indDir = join(
      moduleReportDir,
      contrabassIndividualRunFolderName(
        parsed.stamp,
        parsed.network,
        parsed.tcId,
      ),
    );

    if (!existsSync(indDir)) {
      continue;
    }

    patchTcImages(
      runDir,
      indDir,
      parsed.tcId,
    );
  }

  const outputPath = join(
    moduleReportDir,
    mergedScenarioReportFileName(
      scenarioName,
      network,
      stamp,
    ),
  );

  await writeStepsXlsx(outputPath, mergedRows);

  console.log(
    `\n개별 TC 합성 통합 리포트 저장: ${outputPath}\n`,
  );
}

async function patchLatestIntegratedFromIndividual({
  moduleReportDir,
  scenarioName,
  network,
  tcId,
  individualXlsxPath,
  newStamp,
}: {
  moduleReportDir: string;
  scenarioName: string;
  network: string;
  tcId: string;
  individualXlsxPath: string;
  newStamp: string;
}) {
  const latest = latestIntegratedForNetwork(
    moduleReportDir,
    scenarioName,
    network,
  );

  if (!latest) {
    return false;
  }

  const oldStamp = latest.stamp;
  const integratedPath = join(
    moduleReportDir,
    latest.fileName,
  );
  const patchRows = await readStepsXlsx(individualXlsxPath);
  const integratedRows = await readStepsXlsx(integratedPath);
  const mergedRows = replaceRowsForTcId(
    integratedRows,
    tcId,
    patchRows,
  );

  const {
    integratedDir,
    integratedXlsx,
  } = renameIntegratedStampArtifacts({
    moduleReportDir,
    scenarioName,
    network,
    oldStamp,
    newStamp,
  });

  await writeStepsXlsx(integratedXlsx, mergedRows);

  const individualDir = join(
    moduleReportDir,
    contrabassIndividualRunFolderName(
      newStamp,
      network,
      tcId,
    ),
  );

  if (!existsSync(individualDir)) {
    const parsed = parseContrabassIndividualXlsxFileName(
      basename(individualXlsxPath),
    );

    if (parsed) {
      const altDir = join(
        moduleReportDir,
        contrabassIndividualRunFolderName(
          parsed.stamp,
          parsed.network,
          parsed.tcId,
        ),
      );

      if (existsSync(altDir)) {
        patchTcImages(integratedDir, altDir, tcId);
      }
    }
  } else {
    patchTcImages(integratedDir, individualDir, tcId);
  }

  console.log(
    `\n통합 리포트 갱신 (${tcId}): ${integratedXlsx}\n`,
  );

  return true;
}

export async function postprocessContrabassIndividualCreateRun({
  rootDir,
  target,
}: {
  rootDir: string;
  target: string;
}) {
  if (!isContrabassIndividualRun()) {
    return;
  }

  const normalized = target.replaceAll('\\', '/');
  const moduleMatch = normalized.match(
    /product\/contrabass\/create\/(\d+_[^/]+)/,
  );

  if (!moduleMatch) {
    return;
  }

  const scenarioName = moduleMatch[1];
  const tcId = tcIdFromMergeTarget(normalized);

  if (!tcId) {
    return;
  }

  if (IMAGE_UPLOAD_TC.has(normalizeTcId(tcId))) {
    return;
  }

  const network = executionNetworkFromEnv();

  if (!network) {
    return;
  }

  const moduleReportDir = join(
    rootDir,
    'report',
    'run',
    'contrabass',
    'create',
    scenarioName,
  );
  const stamp = ensureRunStamp();
  const individualXlsxPath = join(
    moduleReportDir,
    contrabassIndividualXlsxFileName(
      tcId,
      network,
      stamp,
    ),
  );

  if (!existsSync(individualXlsxPath)) {
    return;
  }

  const patched = await patchLatestIntegratedFromIndividual({
    moduleReportDir,
    scenarioName,
    network,
    tcId,
    individualXlsxPath,
    newStamp: stamp,
  });

  if (patched) {
    return;
  }

  await synthesizeIntegratedReport({
    rootDir,
    moduleReportDir,
    scenarioName,
    network,
    stamp,
    flow: 'create',
  });
}

/** 모듈 merge·개별 후처리 공용 (이미지 업로드 단독 spec 제외) */
export function listContrabassSpecFiles(
  directory: string,
): string[] {
  return readdirSync(directory)
    .flatMap(name => {
      const path = join(directory, name);

      try {
        if (statSync(path).isDirectory()) {
          return listContrabassSpecFiles(path);
        }
      } catch {
        return [];
      }

      return name.endsWith('.spec.ts') ? [path] : [];
    })
    .filter(path => (
      basename(path) !== CONTRABASS_IMAGE_UPLOAD_SPEC
    ))
    .sort((a, b) => a.localeCompare(b));
}
