import {
  readdirSync,
  statSync,
} from 'node:fs';
import {
  basename,
  join,
  resolve,
} from 'node:path';

import {
  readStepsXlsx,
} from './read-steps-xlsx';
import {
  type StepResultRow,
  writeStepsXlsx,
} from './write-steps-xlsx';

function reportTimestamp(
  date = new Date(),
) {
  const year = String(date.getFullYear()).slice(-2);
  const month = String(date.getMonth() + 1).padStart(2, '0');
  const day = String(date.getDate()).padStart(2, '0');
  const hour = String(date.getHours()).padStart(2, '0');
  const minute = String(date.getMinutes()).padStart(2, '0');
  const second = String(date.getSeconds()).padStart(2, '0');

  return `${year}${month}${day}${hour}${minute}${second}`;
}

function moduleMergeLabel(
  folderName: string,
) {
  const match = folderName.match(
    /^(\d+)_(.+)$/,
  );

  if (!match) {
    return folderName;
  }

  const suffix = match[2].charAt(0).toUpperCase()
    + match[2].slice(1);

  return `${match[1]}.${suffix}`;
}

function isMergedModuleXlsx(
  fileName: string,
) {
  return /^\d+\.[A-Za-z]+-\d{12}\.xlsx$/.test(
    fileName,
  );
}

function tcIdFromSpecPath(
  specPath: string,
) {
  return basename(specPath, '.spec.ts')
    .replace(/^\d+_/, '');
}

function listContrabassSpecFiles(
  directory: string,
): string[] {
  return readdirSync(directory)
    .flatMap(name => {
      const path = join(directory, name);

      if (statSync(path).isDirectory()) {
        return listContrabassSpecFiles(path);
      }

      return name.endsWith('.spec.ts') ? [path] : [];
    })
    .filter(path => (
      basename(path) !== '10_INT_CON_004.spec.ts'
    ))
    .sort((a, b) => a.localeCompare(b));
}

function collectRunXlsxFiles(
  moduleReportDir: string,
  runStartedAt: number,
) {
  const latestByTcId = new Map<
    string,
    {
      tcId: string;
      filePath: string;
      mtimeMs: number;
    }
  >();

  for (const entry of readdirSync(moduleReportDir)) {
    const subPath = join(
      moduleReportDir,
      entry,
    );

    if (!statSync(subPath).isDirectory()) {
      continue;
    }

    for (const file of readdirSync(subPath)) {
      if (
        !file.endsWith('.xlsx')
        || isMergedModuleXlsx(file)
      ) {
        continue;
      }

      const filePath = join(subPath, file);
      const { mtimeMs } = statSync(filePath);

      if (mtimeMs < runStartedAt - 1_000) {
        continue;
      }

      const existing = latestByTcId.get(entry);

      if (
        !existing
        || mtimeMs > existing.mtimeMs
      ) {
        latestByTcId.set(entry, {
          tcId: entry,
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
) {
  const normalized = target.replaceAll(
    '\\',
    '/',
  );
  const createReportRoot = resolve(
    rootDir,
    'report/contrabass/create',
  );

  try {
    if (!statSync(createReportRoot).isDirectory()) {
      return [];
    }
  } catch {
    return [];
  }

  const moduleMatch = normalized.match(
    /product\/contrabass\/create\/(\d+_[^/]+)/,
  );

  if (moduleMatch) {
    return [
      join(
        createReportRoot,
        moduleMatch[1],
      ),
    ];
  }

  if (
    normalized === 'product/contrabass/create'
    || normalized.endsWith('/contrabass/create')
  ) {
    return readdirSync(createReportRoot)
      .filter(name => (
        statSync(join(createReportRoot, name))
          .isDirectory()
      ))
      .map(name => join(createReportRoot, name));
  }

  return [];
}

function sortXlsxFilesBySpecOrder(
  rootDir: string,
  moduleReportDir: string,
  xlsxFiles: {
    tcId: string;
    filePath: string;
  }[],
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

export async function mergeContrabassCreateModuleReports({
  rootDir,
  target,
  runStartedAt,
}: {
  rootDir: string;
  target: string;
  runStartedAt: number;
}) {
  const moduleReportDirs = resolveModuleReportDirs(
    rootDir,
    target,
  );
  const mergedPaths: string[] = [];

  for (const moduleReportDir of moduleReportDirs) {
    const xlsxFiles = sortXlsxFilesBySpecOrder(
      rootDir,
      moduleReportDir,
      collectRunXlsxFiles(
        moduleReportDir,
        runStartedAt,
      ),
    );

    if (xlsxFiles.length === 0) {
      continue;
    }

    const allRows: StepResultRow[] = [];

    for (const { filePath } of xlsxFiles) {
      const rows = await readStepsXlsx(filePath);
      allRows.push(...rows);
    }

    if (allRows.length === 0) {
      continue;
    }

    const moduleName = basename(moduleReportDir);
    const label = moduleMergeLabel(moduleName);
    const outputPath = join(
      moduleReportDir,
      `${label}-${reportTimestamp()}.xlsx`,
    );

    await writeStepsXlsx(outputPath, allRows);
    mergedPaths.push(outputPath);
    console.log(
      `\n병합 리포트 저장: ${outputPath}\n`,
    );
  }

  return mergedPaths;
}
