import {
  readdirSync,
  statSync,
} from 'node:fs';
import {
  basename,
  dirname,
  join,
} from 'node:path';

import ExcelJS from 'exceljs';

import {
  sanitizeExecutionNetworkForFile,
  EXECUTION_NETWORK_CHOICES,
  EXECUTION_NETWORK_MANUAL_LABEL,
} from '../../env/execution-network.mjs';
import {
  isMergedScenarioReportFileName,
} from '../report-names.mjs';

export {
  EXECUTION_NETWORK_CHOICES,
  EXECUTION_NETWORK_MANUAL_LABEL,
};

// --- network ---

export function canonicalNetwork(label) {
  return String(label ?? '')
    .trim()
    .replace(/\s+/g, ' ');
}

function networkCompareKey(label) {
  return canonicalNetwork(label)
    .replace(/\s+/g, '')
    .toLowerCase();
}

export function networksMatch(a, b) {
  const left = canonicalNetwork(a);
  const right = canonicalNetwork(b);

  if (left === right) {
    return true;
  }

  if (networkCompareKey(left) === networkCompareKey(right)) {
    return true;
  }

  return sanitizeExecutionNetworkForFile(left)
    === sanitizeExecutionNetworkForFile(right);
}

function networkFromFileSegment(segment) {
  return canonicalNetwork(segment.replace(/_/g, ' '));
}

// --- labels ---

export function serviceLabelFromScenarioFolder(folderName) {
  const base = String(folderName ?? '').trim();
  const stripped = base.replace(/^\d+_/, '');
  const word = stripped.replace(/_/g, ' ').trim();

  if (!word) {
    return base;
  }

  return word.charAt(0).toUpperCase() + word.slice(1).toLowerCase();
}

// --- parse run xlsx path ---

export function parseMergedRunXlsx(absPath) {
  const fileName = basename(absPath);

  if (!isMergedScenarioReportFileName(fileName)) {
    return null;
  }

  const match = fileName.match(/^(.+)-(\d{12})\.xlsx$/);

  if (!match) {
    return null;
  }

  const prefix = match[1];
  const stamp = match[2];
  const scenarioDir = basename(dirname(absPath));

  let product;
  let flow;
  let scenario = scenarioDir;

  const parts = absPath.replaceAll('\\', '/').split('/');
  const runIdx = parts.indexOf('run');

  if (runIdx === -1) {
    return null;
  }

  const productSeg = parts[runIdx + 1];

  if (productSeg === 'contrabass') {
    product = 'contrabass';
    flow = parts[runIdx + 2];
    scenario = parts[runIdx + 3] ?? scenarioDir;
  } else if (productSeg === 'viola') {
    product = 'viola';
    flow = '';
    scenario = parts[runIdx + 2] ?? scenarioDir;
  } else {
    return null;
  }

  if (!prefix.startsWith(`${scenario}-`)) {
    return null;
  }

  const networkSeg = prefix.slice(scenario.length + 1);

  return {
    absPath,
    fileName,
    product,
    flow,
    scenario,
    network: networkFromFileSegment(networkSeg),
    stamp,
    scenarioKey: product === 'contrabass'
      ? `${flow}/${scenario}`
      : scenario,
  };
}

export function stampToISODate(stamp) {
  if (!/^\d{12}$/.test(stamp)) {
    return '';
  }

  const yy = stamp.slice(0, 2);
  const mm = stamp.slice(2, 4);
  const dd = stamp.slice(4, 6);

  return `20${yy}-${mm}-${dd}`;
}

// --- read run steps xlsx ---

function cellText(value) {
  if (value == null) {
    return '';
  }

  if (
    typeof value === 'object'
    && 'richText' in value
    && Array.isArray(value.richText)
  ) {
    return value.richText.map(part => part.text).join('');
  }

  return String(value);
}

function parseResult(value) {
  const result = value.trim().toLowerCase();

  if (result === 'pass') {
    return 'pass';
  }

  if (result === 'fail') {
    return 'fail';
  }

  if (result === 'n/a' || result === 'block') {
    return 'n/a';
  }

  return 'fail';
}

export function normalizeTcId(tcId) {
  return tcId.trim().toUpperCase().replace(/_/g, '-');
}

export function toTemplateResult(result) {
  switch (result) {
    case 'pass':
      return 'PASS';
    case 'fail':
      return 'FAIL';
    case 'n/a':
      return 'N/A';
    default:
      return 'N/A';
  }
}

export async function readStepsXlsx(filePath) {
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
      testTitle: cellText(row.getCell(1).value),
      tcId: cellText(row.getCell(2).value),
      tcName: cellText(row.getCell(3).value),
      result: parseResult(cellText(row.getCell(4).value)),
      error: cellText(row.getCell(5).value) || '',
    });
  });

  return rows;
}

export async function xlsxPassFailStats(filePath) {
  const rows = await readStepsXlsx(filePath);
  let pass = 0;
  let fail = 0;
  let skip = 0;

  for (const row of rows) {
    if (!normalizeTcId(row.tcId)) {
      continue;
    }

    if (row.result === 'pass') {
      pass += 1;
    } else if (row.result === 'fail') {
      fail += 1;
    } else {
      skip += 1;
    }
  }

  return {
    total: pass + fail + skip,
    pass,
    fail,
    skip,
    rows,
  };
}

// --- discover report/run ---

function listDirs(path) {
  try {
    return readdirSync(path).filter(name => {
      try {
        return statSync(join(path, name)).isDirectory();
      } catch {
        return false;
      }
    });
  } catch {
    return [];
  }
}

export function listContrabassScenarios(rootDir) {
  const scenarios = [];

  for (const flow of ['create', 'delete']) {
    const base = join(
      rootDir,
      'report',
      'run',
      'contrabass',
      flow,
    );

    for (const folder of listDirs(base).sort()) {
      scenarios.push({
        product: 'contrabass',
        flow,
        scenario: folder,
        key: `${flow}/${folder}`,
        label: `${flow} · ${folder}`,
      });
    }
  }

  return scenarios;
}

export function listViolaScenarios(rootDir) {
  const base = join(rootDir, 'report', 'run', 'viola');

  return listDirs(base).sort().map(folder => ({
    product: 'viola',
    flow: '',
    scenario: folder,
    key: folder,
    label: folder,
  }));
}

export function listScenariosForProducts(rootDir, productMode) {
  const out = [];

  if (productMode === 'contrabass' || productMode === 'both') {
    out.push(...listContrabassScenarios(rootDir));
  }

  if (productMode === 'viola' || productMode === 'both') {
    out.push(...listViolaScenarios(rootDir));
  }

  return out;
}

function listMergedXlsxInScenarioDir(dir) {
  try {
    return readdirSync(dir)
      .filter(name => (
        isMergedScenarioReportFileName(name)
        && !name.startsWith('~$')
      ))
      .map(name => join(dir, name));
  } catch {
    return [];
  }
}

export function scanMergedRunXlsx(rootDir) {
  const files = [];
  const contrabassRoot = join(
    rootDir,
    'report',
    'run',
    'contrabass',
  );

  for (const flow of ['create', 'delete']) {
    const flowDir = join(contrabassRoot, flow);

    for (const scenario of listDirs(flowDir)) {
      files.push(...listMergedXlsxInScenarioDir(
        join(flowDir, scenario),
      ));
    }
  }

  const violaRoot = join(rootDir, 'report', 'run', 'viola');

  for (const scenario of listDirs(violaRoot)) {
    files.push(...listMergedXlsxInScenarioDir(
      join(violaRoot, scenario),
    ));
  }

  return files
    .map(path => parseMergedRunXlsx(path))
    .filter(Boolean);
}

export function filterRunCandidates(
  entries,
  {
    productMode,
    scenarioKeys,
    networks,
  },
) {
  const keySet = new Set(scenarioKeys);

  return entries.filter(entry => {
    if (productMode === 'contrabass' && entry.product !== 'contrabass') {
      return false;
    }

    if (productMode === 'viola' && entry.product !== 'viola') {
      return false;
    }

    if (productMode === 'both'
      && entry.product !== 'contrabass'
      && entry.product !== 'viola') {
      return false;
    }

    if (!keySet.has(entry.scenarioKey)) {
      return false;
    }

    return networks.some(net => networksMatch(net, entry.network));
  });
}

function runSelectionDedupeKey(meta) {
  return [
    meta.product,
    meta.scenarioKey,
    canonicalNetwork(meta.network),
  ].join('\0');
}

/**
 * 같은 제품·시나리오·망에 run xlsx가 여러 개면 stamp가 가장 최신인 하나만 남깁니다.
 * 통합 결과·증적 이미지는 이 목록만 사용합니다.
 */
export function dedupeSelectedRunToLatest(selectedMeta) {
  const bestByKey = new Map();

  for (const meta of selectedMeta) {
    const key = runSelectionDedupeKey(meta);
    const existing = bestByKey.get(key);

    if (!existing || meta.stamp > existing.stamp) {
      bestByKey.set(key, meta);
    }
  }

  const seen = new Set();
  const kept = [];

  for (const meta of selectedMeta) {
    const key = runSelectionDedupeKey(meta);
    const winner = bestByKey.get(key);

    if (meta !== winner || seen.has(key)) {
      continue;
    }

    seen.add(key);
    kept.push(meta);
  }

  return {
    kept,
    droppedCount: selectedMeta.length - kept.length,
  };
}
