import {
  mkdir,
  rename,
  rm,
  writeFile,
} from 'node:fs/promises';
import {
  basename,
  join,
} from 'node:path';
import ExcelJS from 'exceljs';

import {
  OUTPUT_BASENAME,
  RESULT_DIR_REL,
  STAGING_DIR_REL,
} from './constants.mjs';
import {
  applyMultiEnvSummary,
  captureSummaryTemplateFormulas,
  flattenSummarySharedFormulas,
  copyTemplate,
  fillProductSheet,
  pruneProductSheets,
  pruneSummaryProductRows,
  resetSummaryLayoutState,
} from './excel-workbook.mjs';
import {
  collectEvidenceImages,
} from './evidence-images.mjs';
import {
  fillEvidenceSheets,
  findEvidenceSheet,
} from './evidence-sheet.mjs';
import {
  networksMatch,
  normalizeTcId,
  readStepsXlsx,
  serviceLabelFromScenarioFolder,
  stampToISODate,
  toTemplateResult,
} from './run-sources.mjs';
import {
  reportTimestamp,
} from '../run-stamp.mjs';

const RESULT_RANK = {
  fail: 3,
  pass: 2,
  'n/a': 1,
};

function maxResult(a, b) {
  return RESULT_RANK[a] >= RESULT_RANK[b] ? a : b;
}

function mergeNoteParts(parts) {
  return parts.filter(Boolean).join('\n\n');
}

// --- output paths ---

export async function resolveUniqueOutputPath(
  rootDir,
  productMode,
) {
  const dir = join(rootDir, RESULT_DIR_REL);
  const base = OUTPUT_BASENAME[productMode]
    ?? OUTPUT_BASENAME.both;
  const stamp = reportTimestamp();

  return join(dir, `${base}-${stamp}.xlsx`);
}

function stagingSessionDir(rootDir, sessionId) {
  return join(rootDir, STAGING_DIR_REL, sessionId);
}

export function collectMissingNetworkCoverage({
  productMode,
  selectedMeta,
  networkOrder,
}) {
  const products = productMode === 'both'
    ? ['contrabass', 'viola']
    : [productMode];
  const missing = [];

  for (const product of products) {
    for (const net of networkOrder) {
      const hasFile = selectedMeta.some(m => (
        m.product === product
        && networksMatch(m.network, net)
      ));

      if (!hasFile) {
        missing.push({
          product,
          network: net,
        });
      }
    }
  }

  return missing;
}

function missingNetworkSummaryLines(missing) {
  return missing.map(({ product, network }) => (
    `${product.toUpperCase()} · ${network}`
  ));
}

// --- merge selected run xlsx ---

async function buildProductMergeModel(
  selectedMeta,
  networkOrder,
) {
  const byNetwork = new Map();

  for (const net of networkOrder) {
    byNetwork.set(net, new Map());
  }

  let latestDate = '';

  for (const meta of selectedMeta) {
    const rows = await readStepsXlsx(meta.absPath);
    const performDate = stampToISODate(meta.stamp);
    const service = serviceLabelFromScenarioFolder(meta.scenario);

    if (performDate && performDate > latestDate) {
      latestDate = performDate;
    }

    const netKey = networkOrder.find(n => (
      networksMatch(n, meta.network)
    ));

    if (!netKey) {
      continue;
    }

    const netMap = byNetwork.get(netKey);

    for (const row of rows) {
      const tc = normalizeTcId(row.tcId);

      if (!tc) {
        continue;
      }

      const existing = netMap.get(tc);
      const result = row.result;
      const noteLine = result === 'fail'
        ? `${service}\n${row.error || ''}`.trim()
        : '';

      if (!existing) {
        netMap.set(tc, {
          result,
          noteParts: noteLine ? [noteLine] : [],
          performDate,
        });
        continue;
      }

      const mergedResult = maxResult(existing.result, result);
      const noteParts = [...existing.noteParts];

      if (result === 'fail' && noteLine) {
        noteParts.push(noteLine);
      }

      netMap.set(tc, {
        result: mergedResult,
        noteParts,
        performDate: existing.performDate > performDate
          ? existing.performDate
          : performDate,
      });
    }
  }

  const envs = networkOrder.map(env => {
    const map = byNetwork.get(env) ?? new Map();
    const rows = {};

    for (const [tc, data] of map) {
      rows[tc] = {
        result: toTemplateResult(data.result),
        note: mergeNoteParts(data.noteParts),
        performDate: data.performDate,
      };
    }

    return {
      env,
      rows,
    };
  });

  for (const env of envs) {
    for (const row of Object.values(env.rows)) {
      if (row.performDate && row.performDate > latestDate) {
        latestDate = row.performDate;
      }
    }
  }

  return {
    latestDate,
    envs,
  };
}

async function writeStagingMergeJson(stagingDir, product, model) {
  await writeFile(
    join(stagingDir, `merged-${product}.json`),
    `${JSON.stringify(model, null, 2)}\n`,
    'utf8',
  );
}

// --- generate final xlsx ---

export async function generateIntegrationReport({
  rootDir,
  outputPath,
  productMode,
  networkOrder,
  selectedMeta,
  includeEvidenceImages = false,
  onEvidenceImage,
}) {
  const sessionId = reportTimestamp();
  const stagingDir = stagingSessionDir(rootDir, sessionId);
  await mkdir(stagingDir, { recursive: true });

  await writeFile(
    join(stagingDir, 'selection.json'),
    `${JSON.stringify({
      outputPath,
      productMode,
      networkOrder,
      files: selectedMeta.map(m => m.absPath),
    }, null, 2)}\n`,
    'utf8',
  );

  await copyTemplate(rootDir, outputPath);
  await pruneProductSheets(outputPath, productMode);

  const workbook = new ExcelJS.Workbook();
  await workbook.xlsx.readFile(outputPath);

  resetSummaryLayoutState();
  captureSummaryTemplateFormulas(workbook);
  pruneSummaryProductRows(workbook, productMode);

  const products = productMode === 'both'
    ? ['contrabass', 'viola']
    : [productMode];

  const stats = [];
  const missingCoverage = collectMissingNetworkCoverage({
    productMode,
    selectedMeta,
    networkOrder,
  });

  for (const product of products) {
    const metaForProduct = selectedMeta.filter(m => (
      m.product === product
    ));

    const model = await buildProductMergeModel(
      metaForProduct,
      networkOrder,
    );

    await writeStagingMergeJson(stagingDir, product, model);

    const fillStats = await fillProductSheet(
      workbook,
      product,
      model,
    );

    stats.push({
      product,
      ...fillStats,
    });
  }

  await applyMultiEnvSummary(
    workbook,
    networkOrder,
  );

  flattenSummarySharedFormulas(workbook);

  await workbook.xlsx.writeFile(outputPath);

  // 증적 이미지는 기본 결과서를 먼저 저장한 뒤 덧붙임 — 실패해도 이미지 없는 결과서는 남김
  let evidence = null;

  if (includeEvidenceImages) {
    try {
      ({ evidence } = await attachEvidenceToReport({
        reportPath: outputPath,
        outputPath,
        productMode,
        networkOrder,
        selectedMeta,
        onEvidenceImage,
      }));
    } catch (error) {
      evidence = {
        ...summarizeEvidence([]),
        error: `증적 이미지 삽입 실패(이미지 없이 저장됨): ${error?.message ?? error}`,
      };
    }
  }

  return {
    outputPath,
    stagingDir,
    stats,
    evidence,
    missingCoverage,
    missingNetworkSummary: missingNetworkSummaryLines(missingCoverage),
    outputName: basename(outputPath),
  };
}

// --- evidence images ---

function summarizeEvidence(results) {
  const sheets = results.flatMap(r => r.sheets);
  const sum = key => sheets.reduce((n, s) => n + s[key], 0);

  return {
    results,
    inserted: sum('images'),
    tcWithImages: sum('tcWithImages'),
    resized: sum('resized'),
    originalBytes: sum('originalBytes'),
    finalBytes: sum('finalBytes'),
    unmatchedNoTc: results.reduce((n, r) => n + r.unmatchedNoTc.length, 0),
    unmatchedNotInSheet: sheets.reduce((n, s) => n + s.notInSheet.length, 0),
    warnings: sheets.flatMap(s => s.warnings),
  };
}

async function insertEvidenceImages(
  workbook,
  {
    products,
    networkOrder,
    selectedMeta,
    onEvidenceImage,
  },
) {
  const collected = collectEvidenceImages({
    selectedMeta,
    networkOrder,
  });
  const results = [];

  for (const product of products) {
    const result = await fillEvidenceSheets(
      workbook,
      product,
      collected.get(product),
      { onImage: onEvidenceImage },
    );

    results.push(result);
  }

  return summarizeEvidence(results);
}

/** 이미 생성된 결과서에 증적 이미지만 추가해 새 파일로 저장 (원본 결과서는 그대로 둠) */
export async function attachEvidenceToReport({
  reportPath,
  outputPath,
  productMode,
  networkOrder,
  selectedMeta,
  onEvidenceImage,
}) {
  const workbook = new ExcelJS.Workbook();
  await workbook.xlsx.readFile(reportPath);

  const products = productMode === 'both'
    ? ['contrabass', 'viola']
    : [productMode];

  for (const product of products) {
    const sheet = findEvidenceSheet(workbook, product);

    if (sheet && sheet.getImages().length > 0) {
      throw new Error(`이미 증적 이미지가 들어 있는 결과서입니다: ${sheet.name}`);
    }
  }

  const evidence = await insertEvidenceImages(workbook, {
    products,
    networkOrder,
    selectedMeta,
    onEvidenceImage,
  });

  if (evidence.inserted > 0) {
    // 임시 파일에 쓰고 바꿔치기 — 쓰는 도중 실패해도 기존 파일은 온전
    const tmpPath = `${outputPath}.tmp-${process.pid}`;

    try {
      await workbook.xlsx.writeFile(tmpPath);
      await rename(tmpPath, outputPath);
    } catch (error) {
      await rm(tmpPath, { force: true });
      throw error;
    }
  }

  return {
    outputPath: evidence.inserted > 0 ? outputPath : null,
    evidence,
  };
}
