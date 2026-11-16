import { stdout } from 'node:process';

import { color, LINE_WIDTH } from '../../utils/ui.mjs';
import {
  networksMatch,
  runSelectionDedupeKey,
  stampToISODate,
} from '../integration/run-sources.mjs';
function charDisplayWidth(ch) {
  const code = ch.codePointAt(0);

  if (code === undefined) {
    return 0;
  }

  if (
    (code >= 0x1100 && code <= 0x11FF)
    || (code >= 0x3000 && code <= 0x303F)
    || (code >= 0x3130 && code <= 0x318F)
    || (code >= 0xAC00 && code <= 0xD7A3)
    || (code >= 0xFF01 && code <= 0xFF60)
    || (code >= 0xFFE0 && code <= 0xFFE6)
    || code === 0x25CB
    || code === 0x2717
  ) {
    return 2;
  }

  return 1;
}

function displayWidth(text) {
  let width = 0;

  for (const ch of String(text ?? '')) {
    width += charDisplayWidth(ch);
  }

  return width;
}

function truncateDisplay(text, maxWidth) {
  let width = 0;
  let out = '';

  for (const ch of String(text ?? '')) {
    const next = charDisplayWidth(ch);

    if (width + next > maxWidth - 1) {
      return `${out}…`;
    }

    out += ch;
    width += next;
  }

  return out;
}

/** 터미널 표시 너비(한글 2칸) 기준 패딩 */
function padCell(text, width) {
  const s = String(text ?? '');
  const w = displayWidth(s);

  if (w > width) {
    return truncateDisplay(s, width);
  }

  return s + ' '.repeat(width - w);
}

function networkPresentCount(
  picked,
  runXlsxCoverage,
  net,
) {
  let present = 0;

  for (const scen of picked) {
    const { missingNetworks } = runXlsxCoverage.get(scen.key);

    if (!missingNetworks.includes(net)) {
      present += 1;
    }
  }

  return present;
}

function padMatrixStatusCell(
  hasXlsx,
  width,
) {
  const label = hasXlsx ? '○' : '✗';
  const plain = padCell(label, width);
  const tone = hasXlsx ? color.green : color.red;
  const at = plain.indexOf(label);

  if (at === -1) {
    return plain;
  }

  return plain.slice(0, at)
    + `${tone}${label}${color.reset}`
    + plain.slice(at + label.length);
}

function formatPerformStamp(stamp) {
  if (!/^\d{12}$/.test(stamp)) {
    return stamp;
  }

  const date = stampToISODate(stamp);
  const hh = stamp.slice(6, 8);
  const mm = stamp.slice(8, 10);

  return `${date} ${hh}:${mm}`;
}

function colorizeSegment(source, needle, coloredNeedle) {
  const idx = source.indexOf(needle);

  if (idx === -1) {
    return source;
  }

  return source.slice(0, idx)
    + coloredNeedle
    + source.slice(idx + needle.length);
}

function formatStatsCompact(stats, resultColWidth) {
  const tcText = `TC ${stats.total}`;
  const passText = `PASS ${stats.pass}`;
  const failText = `FAIL ${stats.fail}`;
  const blockText = stats.block > 0 ? `BLOCK ${stats.block}` : '';

  let plain = padCell(tcText, 7)
    + padCell(passText, 9)
    + padCell(failText, 9);

  if (stats.block > 0) {
    plain += padCell(blockText, 9);
  }

  const width = resultColWidth ?? XLSX_COL.result;

  if (displayWidth(plain) <= width) {
    plain += ' '.repeat(width - displayWidth(plain));
  } else {
    plain = padCell(plain, width);
  }

  let line = colorizeSegment(
    plain,
    tcText,
    `${color.dim}${tcText}${color.reset}`,
  );
  line = colorizeSegment(
    line,
    passText,
    `${color.green}${passText}${color.reset}`,
  );
  line = colorizeSegment(
    line,
    failText,
    stats.fail > 0
      ? `${color.red}${failText}${color.reset}`
      : `${color.dim}${failText}${color.reset}`,
  );

  if (stats.block > 0) {
    line = colorizeSegment(
      line,
      blockText,
      `${color.yellow}${blockText}${color.reset}`,
    );
  }

  return line;
}

function sortItemsWithinNetworkGroup(items) {
  return [...items].sort((a, b) => {
    const byScenario = a.scenarioKey.localeCompare(b.scenarioKey);

    if (byScenario !== 0) {
      return byScenario;
    }

    return b.stamp.localeCompare(a.stamp);
  });
}

/** wizard 망 순서대로 묶고, 각 망 안에서는 시나리오 · 최신 stamp 순 */
function groupCandidatesByNetworkOrder(items, networkOrder) {
  const groups = [];
  const placed = new Set();

  for (const net of networkOrder) {
    const groupItems = sortItemsWithinNetworkGroup(
      items.filter(item => networksMatch(item.network, net)),
    );

    for (const item of groupItems) {
      placed.add(item.absPath);
    }

    if (groupItems.length > 0) {
      groups.push({
        network: net,
        items: groupItems,
      });
    }
  }

  const rest = sortItemsWithinNetworkGroup(
    items.filter(item => !placed.has(item.absPath)),
  );

  if (rest.length > 0) {
    groups.push({
      network: rest[0]?.network ?? '기타',
      items: rest,
    });
  }

  return groups;
}

function scenarioLabel(item) {
  if (item.flow) {
    return `${item.scenario} · ${item.flow}`;
  }

  return item.scenario;
}

const XLSX_COL = computeXlsxTableColumns();

/** 터미널 너비(LINE_WIDTH) 안에 결과(TC/PASS/FAIL/BLOCK) 열이 잘리지 않도록 맞춥니다. */
function computeXlsxTableColumns() {
  const gap = 2;
  const num = 4;
  const network = 10;
  const report = 11;
  const stamp = 17;
  const result = 38;
  const indent = 2;
  const used = indent
    + num + gap
    + network + gap
    + report + gap
    + stamp + gap
    + result;

  return {
    num,
    scenario: Math.max(16, LINE_WIDTH - used),
    network,
    report,
    stamp,
    result,
    gap,
  };
}

function xlsxScenarioColumnIndent() {
  return ' '.repeat(2 + XLSX_COL.num + XLSX_COL.gap);
}

function formatXlsxChoiceNum(num) {
  return `[${String(num).padStart(2, '0')}]`;
}

function printXlsxContextBanner(
  networks,
  productTitle,
  pickCount,
  autoCount,
) {
  stdout.write(
    `\n  ${color.dim}${productTitle} ｜ `
      + `망 ${networks.join(' → ')} ｜ ${color.reset}`,
  );

  if (autoCount > 0) {
    stdout.write(
      `${color.green}자동 ${autoCount}건${color.reset}${color.dim} ｜ `,
    );
  }

  stdout.write(
    `${color.dim}선택 필요 ${pickCount}건 ｜ 망별 · 시나리오순 · 최신순 ｜ `
      + (pickCount > 0
        ? `번호 1~${pickCount} (예: 1,3 · 1-${pickCount}) ｜ `
        : '')
      + `${color.reset}`,
  );
}

function ambiguousGroupsMissingSelection(ambiguousItems, userPicked) {
  const needed = new Set(
    ambiguousItems.map(item => runSelectionDedupeKey(item)),
  );
  const covered = new Set(
    userPicked.map(item => runSelectionDedupeKey(item)),
  );

  return [...needed].filter(key => !covered.has(key)).length;
}

function printXlsxNetworkSectionHeader(network, count) {
  stdout.write(
    `\n${color.blue}${'─'.repeat(LINE_WIDTH)}${color.reset}\n`,
  );
  stdout.write(
    `  ${color.magenta}▸ ${network}${color.reset}`
      + `  ${color.dim}${count}건${color.reset}\n`,
  );
}

function printAutoPickedItemLines(items) {
  for (const item of items) {
    stdout.write(
      `  ${color.green}✓${color.reset} `
        + `${color.white}${scenarioLabel(item)}${color.reset} ｜ `
        + `${formatPerformStamp(item.stamp)}\n`,
    );
    stdout.write(
      `    ${color.dim}↳ ${item.fileName}${color.reset}\n`,
    );
  }
}

function printAutoPickedRunSummary(autoPicked, networkOrder) {
  if (autoPicked.length === 0) {
    return;
  }

  stdout.write(
    `\n  ${color.green}▸ 시나리오·망당 1건 — 자동 선택 ${autoPicked.length}건`
      + `${color.reset}\n`,
  );

  const groups = groupCandidatesByNetworkOrder(
    autoPicked,
    networkOrder,
  );

  for (const group of groups) {
    printXlsxNetworkSectionHeader(group.network, group.items.length);
    printAutoPickedItemLines(group.items);
  }
}

function printAutoPickedRunSummaryForNetwork(network, autoPicked) {
  if (autoPicked.length === 0) {
    return;
  }

  stdout.write(
    `\n  ${color.green}▸ ${network} — 자동 선택 ${autoPicked.length}건`
      + `${color.reset}\n`,
  );

  printAutoPickedItemLines(autoPicked);
}

function printMissingRunXlsxRows(title, rows) {
  if (rows.length === 0) {
    return;
  }

  stdout.write(
    `\n  ${color.dim}▸ ${title}${color.reset}\n`,
  );

  for (const { label, net } of rows) {
    stdout.write(
      `${color.dim}${xlsxRowPrefix(
        '',
        label,
        net,
        padMatrixStatusCell(false, XLSX_COL.report),
        '',
      )}${color.reset}\n`,
    );
  }
}

function printMissingRunXlsxCombosForNetwork(
  scenarios,
  runXlsxCoverage,
  network,
  scenarioKey,
) {
  const missing = [];

  for (const scen of scenarios) {
    if (scenarioKey && scen.key !== scenarioKey) {
      continue;
    }

    const { missingNetworks } = runXlsxCoverage.get(scen.key);

    if (missingNetworks.includes(network)) {
      missing.push({
        label: scen.label,
        net: network,
      });
    }
  }

  printMissingRunXlsxRows(`report/run xlsx 없음 (${network})`, missing);
}

function printMissingRunXlsxCombos(
  scenarios,
  runXlsxCoverage,
) {
  const missing = [];

  for (const scen of scenarios) {
    const { missingNetworks } = runXlsxCoverage.get(scen.key);

    for (const net of missingNetworks) {
      missing.push({
        label: scen.label,
        net,
      });
    }
  }

  printMissingRunXlsxRows('report/run xlsx 없음 (후보 제외)', missing);
}

function xlsxReportPresenceCell() {
  return padMatrixStatusCell(true, XLSX_COL.report);
}

function xlsxRowPrefix(
  numLabel,
  scenarioText,
  networkText,
  reportCell,
  stampText,
) {
  return `  ${color.cyan}${padCell(numLabel, XLSX_COL.num)}${color.reset}`
    + `${' '.repeat(XLSX_COL.gap)}`
    + `${color.white}${padCell(scenarioText, XLSX_COL.scenario)}${color.reset}`
    + `${' '.repeat(XLSX_COL.gap)}`
    + `${padCell(networkText, XLSX_COL.network)}`
    + `${' '.repeat(XLSX_COL.gap)}`
    + `${reportCell}`
    + `${' '.repeat(XLSX_COL.gap)}`
    + `${color.dim}${padCell(stampText, XLSX_COL.stamp)}${color.reset}`
    + `${' '.repeat(XLSX_COL.gap)}`;
}

function printXlsxTableHeader(options = {}) {
  const reportHeader = padCell('report 유무', XLSX_COL.report);
  const netHeader = options.omitNetworkColumn ? '' : '망';
  const scenarioHeader = options.omitScenarioColumn ? '' : '시나리오';

  stdout.write(
    `${color.dim}${xlsxRowPrefix(
      '#',
      scenarioHeader,
      netHeader,
      reportHeader,
      '수행 시각',
    )}${padCell('결과', XLSX_COL.result)}${color.reset}\n`,
  );
}

function printXlsxRow(num, item, stats, options = {}) {
  const numLabel = formatXlsxChoiceNum(num);
  const networkText = options.omitNetworkColumn
    ? ''
    : item.network;
  const scenarioText = options.omitScenarioColumn
    ? ''
    : scenarioLabel(item);

  stdout.write(
    xlsxRowPrefix(
      numLabel,
      scenarioText,
      networkText,
      xlsxReportPresenceCell(),
      formatPerformStamp(item.stamp),
    ) + `${formatStatsCompact(stats, XLSX_COL.result)}\n`,
  );
  stdout.write(
    `  ${color.dim}${xlsxScenarioColumnIndent()}↳ ${item.fileName}${color.reset}\n`,
  );
}

function printXlsxContextBannerForScenarioStep({
  productTitle,
  network,
  scenarioTitle,
  pickCount,
  stepIndex,
  stepTotal,
  networkOrder,
}) {
  const multiNetwork = networkOrder.length > 1;

  stdout.write(
    `\n  ${color.dim}${productTitle} ｜ `
      + `시나리오 ${color.reset}${color.white}${scenarioTitle}${color.reset}`,
  );

  if (multiNetwork) {
    stdout.write(
      `${color.dim} ｜ 망 ${color.reset}${color.magenta}${network}${color.reset}`,
    );
  }

  stdout.write(
    `${color.dim} ｜ 단계 ${stepIndex + 1}/${stepTotal} ｜ `
      + `후보 ${pickCount}건 · 최신순 ｜ `
      + `번호 1~${pickCount} (예: 1 · 1-${pickCount})${color.reset}\n`,
  );
}

export {
  ambiguousGroupsMissingSelection,
  networkPresentCount,
  sortItemsWithinNetworkGroup,
  printAutoPickedRunSummary,
  printAutoPickedRunSummaryForNetwork,
  printMissingRunXlsxCombos,
  printMissingRunXlsxCombosForNetwork,
  printXlsxContextBanner,
  printXlsxContextBannerForScenarioStep,
  printXlsxRow,
  printXlsxTableHeader,
  scenarioLabel,
};
