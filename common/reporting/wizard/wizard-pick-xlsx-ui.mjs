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

const SCENARIO_RUN_MATRIX = {
  scenarioMin: 14,
  netMin: 10,
  gap: 2,
};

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

/** 망 블록을 LINE_WIDTH 오른쪽에 고정 — 시나리오 열은 남는 너비 전부(잘림) */
function computeScenarioMatrixLayout(
  networks,
  picked,
  runXlsxCoverage,
  total,
) {
  const indentLen = 2;
  const gap = SCENARIO_RUN_MATRIX.gap;
  const netCount = networks.length;
  const gapTotal = netCount * gap;
  const tableInner = LINE_WIDTH - indentLen;

  let netNeed = SCENARIO_RUN_MATRIX.netMin;

  for (const net of networks) {
    const present = networkPresentCount(
      picked,
      runXlsxCoverage,
      net,
    );

    netNeed = Math.max(
      netNeed,
      displayWidth(net),
      displayWidth(`${present}/${total}`),
      displayWidth('○'),
      displayWidth('✗'),
    );
  }

  let netCol = Math.max(
    SCENARIO_RUN_MATRIX.netMin,
    netNeed + 1,
  );

  while (netCol >= SCENARIO_RUN_MATRIX.netMin) {
    const netBlock = netCount * netCol + gapTotal;
    const scenarioCol = tableInner - netBlock;

    if (scenarioCol >= SCENARIO_RUN_MATRIX.scenarioMin) {
      return {
        scenarioCol,
        netCol,
        gap: ' '.repeat(gap),
        indent: ' '.repeat(indentLen),
      };
    }

    netCol -= 1;
  }

  netCol = SCENARIO_RUN_MATRIX.netMin;
  const netBlock = netCount * netCol + gapTotal;

  return {
    scenarioCol: Math.max(
      SCENARIO_RUN_MATRIX.scenarioMin,
      tableInner - netBlock,
    ),
    netCol,
    gap: ' '.repeat(gap),
    indent: ' '.repeat(indentLen),
  };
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

function appendMatrixNetColumns(
  line,
  networks,
  netCol,
  gap,
  cellForNet,
) {
  let next = line;

  for (const net of networks) {
    next += gap + padCell(cellForNet(net), netCol);
  }

  return next;
}

function printScenarioRunXlsxMatrix(
  picked,
  networks,
  runXlsxCoverage,
) {
  const total = picked.length;
  const {
    scenarioCol,
    netCol,
    gap,
    indent,
  } = computeScenarioMatrixLayout(
    networks,
    picked,
    runXlsxCoverage,
    total,
  );

  let headerNet = indent + padCell('시나리오', scenarioCol);
  headerNet = appendMatrixNetColumns(
    headerNet,
    networks,
    netCol,
    gap,
    net => net,
  );

  stdout.write(`${color.dim}${headerNet}${color.reset}\n`);

  let headerRatio = indent + padCell('', scenarioCol);
  headerRatio = appendMatrixNetColumns(
    headerRatio,
    networks,
    netCol,
    gap,
    net => {
      const present = networkPresentCount(
        picked,
        runXlsxCoverage,
        net,
      );

      return `${present}/${total}`;
    },
  );

  stdout.write(`${color.dim}${headerRatio}${color.reset}\n\n`);

  for (const scen of picked) {
    const { missingNetworks } = runXlsxCoverage.get(scen.key);
    let line = indent + padCell(scen.label, scenarioCol);

    for (const net of networks) {
      const hasXlsx = !missingNetworks.includes(net);

      line += gap + padMatrixStatusCell(hasXlsx, netCol);
    }

    stdout.write(`${line}\n`);
  }

  stdout.write(
    `\n  ${color.dim}${color.green}○${color.reset}${color.dim} report/run xlsx 있음  `
      + `${color.red}✗${color.reset}${color.dim} 없음${color.reset}\n`,
  );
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

function printXlsxNetworkSectionHeader(
  network,
  count,
  {
    pickStep = false,
  } = {},
) {
  stdout.write(
    `\n${color.blue}${'─'.repeat(LINE_WIDTH)}${color.reset}\n`,
  );
  stdout.write(
    `  ${color.magenta}▸ ${network}${color.reset}`
      + `  ${color.dim}${count}건${color.reset}`,
  );

  if (pickStep) {
    stdout.write(
      `  ${color.cyan}｜ 이 망에서만 번호를 고릅니다${color.reset}`,
    );
  }

  stdout.write('\n');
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

    for (const item of group.items) {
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
}

function printAutoPickedRunSummaryForNetwork(network, autoPicked) {
  if (autoPicked.length === 0) {
    return;
  }

  stdout.write(
    `\n  ${color.green}▸ ${network} — 자동 선택 ${autoPicked.length}건`
      + `${color.reset}\n`,
  );

  for (const item of autoPicked) {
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

function printXlsxNetworkSubgroup(network, count) {
  printXlsxNetworkSectionHeader(network, count);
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

  if (missing.length === 0) {
    return;
  }

  stdout.write(
    `\n  ${color.dim}▸ report/run xlsx 없음 (${network})${color.reset}\n`,
  );

  for (const { label, net } of missing) {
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

  if (missing.length === 0) {
    return;
  }

  stdout.write(
    `\n  ${color.dim}▸ report/run xlsx 없음 (후보 제외)${color.reset}\n`,
  );

  for (const { label, net } of missing) {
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

function printXlsxSectionHeader(title, count) {
  const label = `${title}  ${count}건`;

  stdout.write(
    `\n  ${color.magenta}▸ ${label}${color.reset}\n`,
  );
  stdout.write(
    `${color.dim}${'─'.repeat(LINE_WIDTH)}${color.reset}\n`,
  );
  printXlsxTableHeader();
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

function printXlsxContextBannerForNetwork(
  network,
  productTitle,
  pickCount,
  autoCount,
  networkOrder,
) {
  const multi = networkOrder.length > 1;

  stdout.write(
    `\n  ${color.dim}${productTitle} ｜ `
      + `망 ${color.reset}${color.magenta}${network}${color.reset}`,
  );

  if (multi) {
    const idx = networkOrder.findIndex(n => networksMatch(n, network)) + 1;

    stdout.write(
      `${color.dim} (${idx}/${networkOrder.length}) ｜ ${color.reset}`,
    );
  }

  if (autoCount > 0) {
    stdout.write(
      `${color.green}자동 ${autoCount}건${color.reset}${color.dim} ｜ `,
    );
  }

  stdout.write(
    `${color.dim}선택 필요 ${pickCount}건 ｜ 시나리오순 · 최신순 ｜ `
      + (pickCount > 0
        ? `번호 1~${pickCount} (예: 1,3 · 1-${pickCount})${color.reset}`
        : `${color.reset}`),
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
  formatPerformStamp,
  groupCandidatesByNetworkOrder,
  networkPresentCount,
  sortItemsWithinNetworkGroup,
  printAutoPickedRunSummary,
  printAutoPickedRunSummaryForNetwork,
  printMissingRunXlsxCombos,
  printMissingRunXlsxCombosForNetwork,
  printScenarioRunXlsxMatrix,
  printXlsxContextBanner,
  printXlsxContextBannerForScenarioStep,
  printXlsxNetworkSectionHeader,
  printXlsxRow,
  printXlsxTableHeader,
  scenarioLabel,
};
