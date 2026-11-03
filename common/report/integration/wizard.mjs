import {
  stdout,
} from 'node:process';

import {
  BACK,
  select,
} from '../../utils/menu.mjs';
import {
  color,
  line,
  LINE_WIDTH,
} from '../../utils/ui.mjs';
import {
  generateIntegrationReport,
  resolveUniqueOutputPath,
} from './build-report.mjs';
import {
  canonicalNetwork,
  EXECUTION_NETWORK_CHOICES,
  EXECUTION_NETWORK_MANUAL_LABEL,
  filterRunCandidates,
  listContrabassScenarios,
  listScenariosForProducts,
  listViolaScenarios,
  networksMatch,
  scanMergedRunXlsx,
  stampToISODate,
  xlsxPassFailStats,
} from './run-sources.mjs';

export const MAIN_MENU = 10;

// --- CLI helpers ---

function screenOpen(title, ...hints) {
  stdout.write('\n');
  stdout.write(`${color.white}▶ ${title}${color.reset}\n`);

  for (const hint of hints) {
    if (hint) {
      stdout.write(`  ${color.dim}${hint}${color.reset}\n`);
    }
  }

  stdout.write(`${line.thin}\n`);
  stdout.write('\n');
}

function opt(key, label) {
  stdout.write(`  ${color.cyan}[${key}]${color.reset} ${label}\n`);
}

function navBackMain() {
  stdout.write('\n');
  opt('b', '이전 단계로 돌아가기');
  opt('0', '메인 메뉴로 돌아가기');
  stdout.write('\n');
}

function parseMultiChoice(raw, maxIndex) {
  const trimmed = raw.trim().toLowerCase();

  if (trimmed === '0') {
    return { type: 'main' };
  }

  if (trimmed === 'b') {
    return { type: 'back' };
  }

  if (trimmed === 'a') {
    return {
      type: 'indexes',
      indexes: Array.from({ length: maxIndex }, (_, i) => i + 1),
    };
  }

  const parts = trimmed.split(/[\s,]+/).filter(Boolean);
  const indexes = [];
  const seen = new Set();

  const pushIndex = (n) => {
    if (!Number.isInteger(n) || n < 1 || n > maxIndex) {
      return false;
    }

    if (!seen.has(n)) {
      seen.add(n);
      indexes.push(n);
    }

    return true;
  };

  for (const part of parts) {
    const range = part.match(/^(\d+)-(\d+)$/);

    if (range) {
      let start = Number(range[1]);
      let end = Number(range[2]);

      if (!Number.isInteger(start) || !Number.isInteger(end)) {
        return { type: 'invalid' };
      }

      if (start > end) {
        [start, end] = [end, start];
      }

      for (let n = start; n <= end; n += 1) {
        if (!pushIndex(n)) {
          return { type: 'invalid' };
        }
      }

      continue;
    }

    const n = Number(part);

    if (!Number.isInteger(n) || !pushIndex(n)) {
      return { type: 'invalid' };
    }
  }

  if (indexes.length === 0) {
    return { type: 'invalid' };
  }

  return {
    type: 'indexes',
    indexes,
  };
}

async function readChoice(input, prompt = 'Select > ') {
  return (await input.question(prompt)).trim();
}

async function pauseInvalid(input) {
  stdout.write(
    `\n${color.red}❌ 잘못된 선택입니다.${color.reset}\n`,
  );
  await input.question('[Enter] 계속');
}

async function pauseMessage(input, message) {
  stdout.write(`\n${color.yellow}${message}${color.reset}\n`);
  await input.question('[Enter] 계속');
}

async function pauseEnter(input) {
  stdout.write('\n');
  await input.question('[Enter] 계속');
}

function scenarioXlsxStatusWorkGuideBullets(emptyColumn) {
  const bullets = [
    '시나리오별·망별 report/run merged xlsx 유무를 확인합니다.',
    '✗ 표시 조합은 xlsx 선택 후보에 포함되지 않습니다.',
  ];

  if (emptyColumn) {
    bullets.push(
      '0/N 망을 포함해 [y] 계속 시 통합 결과서 해당 망 결과 열이 비어 생성됩니다.',
    );
  } else {
    bullets.push(
      '일부만 ✗이어도 해당 망·시나리오 xlsx가 있으면 아래 목록에서 선택할 수 있습니다.',
    );
  }

  return bullets;
}

function printCombinedPickScreenHeader(title, emptyColumn) {
  const bullets = scenarioXlsxStatusWorkGuideBullets(emptyColumn);

  stdout.write('\n');
  stdout.write(`  ${color.white}▶ ${title}${color.reset}\n\n`);
  stdout.write(
    `  ${color.blue}ℹ${color.reset} ${color.white}작업 안내${color.reset}\n`,
  );

  for (const text of bullets) {
    stdout.write(`  ${color.white}· ${text}${color.reset}\n`);
  }

  stdout.write('\n');
  stdout.write(`${line.thin}\n`);
  stdout.write('\n');
}

// --- wizard screens ---

const PRODUCT_CHOICES = [
  {
    id: 'contrabass',
    label: 'CONTRABASS',
  },
  {
    id: 'viola',
    label: 'VIOLA',
  },
  {
    id: 'both',
    label: 'CONTRABASS + VIOLA',
  },
];

async function screenProduct(input, redraw) {
  while (true) {
    redraw?.();
    screenOpen(
      '결과서에 포함할 제품을 선택하세요.',
      '취합된 run xlsx를 템플릿 통합 결과서로 생성합니다.',
    );

    PRODUCT_CHOICES.forEach((item, index) => {
      opt(index + 1, item.label);
    });
    navBackMain();

    const choice = await readChoice(input);

    if (choice === '0') {
      return MAIN_MENU;
    }

    if (choice === 'b') {
      return BACK;
    }

    const picked = PRODUCT_CHOICES[Number(choice) - 1];

    if (picked) {
      return picked.id;
    }

    await pauseInvalid(input);
  }
}

async function promptNetworkName(input, index) {
  while (true) {
    const choice = await select(
      input,
      [
        ...EXECUTION_NETWORK_CHOICES,
        EXECUTION_NETWORK_MANUAL_LABEL,
      ],
      {
        heading: `▸ 망 ${index} — 수행망 선택`,
        backLabel: '이전 단계로',
        prompt: 'Select > ',
      },
    );

    if (choice === BACK) {
      return BACK;
    }

    if (choice === EXECUTION_NETWORK_MANUAL_LABEL) {
      const manual = (await input.question(
        '수행망 (직접 입력) > ',
      )).trim();

      if (!manual) {
        stdout.write(
          `\n${color.yellow}망 이름을 입력해 주세요.${color.reset}\n`,
        );
        continue;
      }

      return canonicalNetwork(manual);
    }

    return canonicalNetwork(choice);
  }
}

async function screenNetworks(input, redraw) {
  while (true) {
    redraw?.();
    screenOpen(
      '결과서에 반영할 망 개수와 이름을 입력하세요.',
    );

    const countRaw = await readChoice(
      input,
      '결과서에 작성할 망 개수 > ',
    );

    if (countRaw === '0') {
      return MAIN_MENU;
    }

    if (countRaw === 'b') {
      return BACK;
    }

    const count = Number(countRaw);

    if (!Number.isInteger(count) || count < 1) {
      await pauseInvalid(input);
      continue;
    }

    const networks = [];

    for (let i = 1; i <= count; i += 1) {
      const name = await promptNetworkName(input, i);

      if (name === BACK) {
        break;
      }

      networks.push(name);
    }

    if (networks.length !== count) {
      continue;
    }

    return networks;
  }
}

function scenarioRunXlsxCoverage(
  rootDir,
  {
    productMode,
    networks,
    scenarios,
  },
) {
  const allEntries = scanMergedRunXlsx(rootDir);
  const byKey = new Map();

  for (const scen of scenarios) {
    const missingNetworks = networks.filter(net => (
      filterRunCandidates(allEntries, {
        productMode,
        scenarioKeys: [scen.key],
        networks: [net],
      }).length === 0
    ));

    byKey.set(scen.key, {
      missingNetworks,
      hasAll: missingNetworks.length === 0,
    });
  }

  return byKey;
}

function networksWithNoSelectedXlsx(selectedMeta, networks) {
  return networks.filter(
    net => !selectedMeta.some(
      item => networksMatch(item.network, net),
    ),
  );
}

async function confirmSelectedNetworksGap(
  input,
  redraw,
  {
    productTitle,
    selectedMeta,
    networks,
  },
) {
  const missingNets = networksWithNoSelectedXlsx(
    selectedMeta,
    networks,
  );

  if (missingNets.length === 0) {
    return true;
  }

  while (true) {
    redraw?.();
    screenOpen(`${productTitle} — 선택 xlsx 망 확인`);

    stdout.write(
      `\n  ${color.yellow}⚠️ 선택한 xlsx에 다음 망 결과가 없습니다: `
        + `${missingNets.join(', ')}${color.reset}\n`,
    );
    stdout.write(
      `  ${color.dim}계속하면 통합 결과서 해당 망 열이 비어 생성됩니다.${color.reset}\n\n`,
    );

    opt('y', '계속');
    opt('n', '다시 선택');
    navBackMain();
    stdout.write('\n');

    const choice = (await readChoice(input)).trim().toLowerCase();

    if (choice === '0') {
      return MAIN_MENU;
    }

    if (choice === 'b' || choice === 'n' || choice === 'no') {
      return BACK;
    }

    if (choice === 'y' || choice === 'yes') {
      return true;
    }

    await pauseInvalid(input);
  }
}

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

function formatStatsCompact(stats) {
  const tcText = `TC ${stats.total}`;
  const passText = `PASS ${stats.pass}`;
  const failText = `FAIL ${stats.fail}`;
  const skipText = stats.skip > 0 ? `SKIP ${stats.skip}` : '';

  let plain = padCell(tcText, 7)
    + padCell(passText, 10)
    + padCell(failText, 10);

  if (stats.skip > 0) {
    plain += padCell(skipText, 10);
  }

  plain = padCell(plain, XLSX_COL.result);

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

  if (stats.skip > 0) {
    line = colorizeSegment(
      line,
      skipText,
      `${color.yellow}${skipText}${color.reset}`,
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

const XLSX_COL = {
  num: 4,
  scenario: 40,
  network: 10,
  report: 12,
  stamp: 19,
  result: 30,
  gap: 2,
};

function xlsxScenarioColumnIndent() {
  return ' '.repeat(2 + XLSX_COL.num + XLSX_COL.gap);
}

function formatXlsxChoiceNum(num) {
  return `[${String(num).padStart(2, '0')}]`;
}

function printXlsxContextBanner(networks, productTitle, totalCount) {
  stdout.write(
    `\n  ${color.dim}${productTitle} ｜ `
      + `망 ${networks.join(' → ')} ｜ `
      + `후보 ${totalCount}건 ｜ 망별 · 시나리오순 · 최신순 ｜ `
      + `번호 1~${totalCount} 복수 선택 (예: 1,3 · 1-${totalCount})${color.reset}\n`,
  );
}

function printXlsxNetworkSubgroup(network, count) {
  stdout.write(
    `\n  ${color.dim}▸ ${network}  ${count}건${color.reset}\n`,
  );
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

function printXlsxTableHeader() {
  const reportHeader = padCell('report 유무', XLSX_COL.report);

  stdout.write(
    `${color.dim}${xlsxRowPrefix(
      '#',
      '시나리오',
      '망',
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

function printXlsxRow(num, item, stats) {
  const numLabel = formatXlsxChoiceNum(num);

  stdout.write(
    xlsxRowPrefix(
      numLabel,
      scenarioLabel(item),
      item.network,
      xlsxReportPresenceCell(),
      formatPerformStamp(item.stamp),
    ) + `${formatStatsCompact(stats)}\n`,
  );
  stdout.write(
    `  ${color.dim}${xlsxScenarioColumnIndent()}↳ ${item.fileName}${color.reset}\n`,
  );
}

async function combinedProductPickScreen(
  input,
  redraw,
  rootDir,
  {
    productTitle,
    productFilter,
    scenarios,
    networks,
    statsCache,
  },
) {
  if (scenarios.length === 0) {
    return { empty: true };
  }

  const runXlsxCoverage = scenarioRunXlsxCoverage(rootDir, {
    productMode: productFilter,
    networks,
    scenarios,
  });

  const scenarioKeys = scenarios.map(scen => scen.key);
  const allEntries = scanMergedRunXlsx(rootDir);
  const items = filterRunCandidates(allEntries, {
    productMode: productFilter,
    scenarioKeys,
    networks,
  });

  const networkGroups = groupCandidatesByNetworkOrder(items, networks);
  const totalCount = items.length;
  const anyNetWithoutXlsx = networks.some(
    net => networkPresentCount(
      scenarios,
      runXlsxCoverage,
      net,
    ) === 0,
  );

  while (true) {
    redraw?.();
    printCombinedPickScreenHeader(
      `${productTitle} — merged xlsx 선택`,
      anyNetWithoutXlsx,
    );

    printXlsxContextBanner(
      networks,
      productTitle,
      totalCount,
    );
    printXlsxSectionHeader(productTitle, totalCount);

    const indexed = [];
    let rowNum = 0;

    if (totalCount === 0) {
      stdout.write(
        `\n  ${color.yellow}⚠️ 선택 가능한 merged xlsx 가 없습니다.${color.reset}\n`,
      );
    } else {
      for (const group of networkGroups) {
        printXlsxNetworkSubgroup(group.network, group.items.length);

        for (const item of group.items) {
          rowNum += 1;
          indexed.push(item);

          if (!statsCache.has(item.absPath)) {
            statsCache.set(
              item.absPath,
              await xlsxPassFailStats(item.absPath),
            );
          }

          printXlsxRow(rowNum, item, statsCache.get(item.absPath));
        }
      }
    }

    printMissingRunXlsxCombos(
      scenarios,
      runXlsxCoverage,
    );

    if (totalCount === 0) {
      navBackMain();
      stdout.write('\n');

      const choice = (await readChoice(input)).trim().toLowerCase();

      if (choice === '0') {
        return MAIN_MENU;
      }

      if (choice === 'b') {
        return BACK;
      }

      await pauseInvalid(input);
      continue;
    }

    stdout.write(`\n${line.thin}\n\n`);
    opt('a', '전체 선택');
    navBackMain();

    const choice = await readChoice(
      input,
      `Select (복수 선택, 예: 1,2 · 1-${indexed.length}) > `,
    );
    const parsed = parseMultiChoice(choice, indexed.length);

    if (parsed.type === 'main') {
      return MAIN_MENU;
    }

    if (parsed.type === 'back') {
      return BACK;
    }

    if (parsed.type === 'invalid') {
      await pauseInvalid(input);
      continue;
    }

    const selected = parsed.indexes.map(n => indexed[n - 1]);
    const gapOk = await confirmSelectedNetworksGap(
      input,
      redraw,
      {
        productTitle,
        selectedMeta: selected,
        networks,
      },
    );

    if (gapOk === BACK) {
      continue;
    }

    if (gapOk === MAIN_MENU) {
      return MAIN_MENU;
    }

    return selected;
  }
}

async function screenCombinedProductPick(
  input,
  redraw,
  rootDir,
  productMode,
  networks,
) {
  const statsCache = new Map();
  const pickOpts = {
    networks,
    statsCache,
  };

  if (productMode === 'both') {
    const contrabassScenarios = listContrabassScenarios(rootDir);
    const violaScenarios = listViolaScenarios(rootDir);

    if (contrabassScenarios.length === 0
      && violaScenarios.length === 0) {
      await pauseMessage(
        input,
        '⚠️ report/run 아래 시나리오 폴더가 없습니다.',
      );
      return BACK;
    }

    while (true) {
      const contraPick = await combinedProductPickScreen(
        input,
        redraw,
        rootDir,
        {
          ...pickOpts,
          productTitle: 'CONTRABASS',
          productFilter: 'contrabass',
          scenarios: contrabassScenarios,
        },
      );

      if (contraPick === BACK || contraPick === MAIN_MENU) {
        return contraPick;
      }

      if (contraPick.empty) {
        await pauseMessage(
          input,
          '⚠️ Contrabass 시나리오 폴더가 없습니다.',
        );
        return BACK;
      }

      while (true) {
        const violaPick = await combinedProductPickScreen(
          input,
          redraw,
          rootDir,
          {
            ...pickOpts,
            productTitle: 'VIOLA',
            productFilter: 'viola',
            scenarios: violaScenarios,
          },
        );

        if (violaPick === MAIN_MENU) {
          return MAIN_MENU;
        }

        if (violaPick === BACK) {
          break;
        }

        if (violaPick.empty) {
          await pauseMessage(
            input,
            '⚠️ Viola 시나리오 폴더가 없습니다. Contrabass 선택만 반영합니다.',
          );
          return contraPick;
        }

        return [...contraPick, ...violaPick];
      }
    }
  }

  const scenarios = listScenariosForProducts(
    rootDir,
    productMode,
  );
  const productTitle = productMode === 'viola'
    ? 'VIOLA'
    : 'CONTRABASS';

  const pick = await combinedProductPickScreen(
    input,
    redraw,
    rootDir,
    {
      ...pickOpts,
      productTitle,
      productFilter: productMode,
      scenarios,
    },
  );

  if (pick === BACK || pick === MAIN_MENU) {
    return pick;
  }

  if (pick.empty) {
    await pauseMessage(
      input,
      '⚠️ report/run 아래 시나리오 폴더가 없습니다.',
    );
    return BACK;
  }

  return pick;
}

async function screenConfirm(
  input,
  redraw,
  {
    productMode,
    networks,
    selectedMeta,
    outputPath,
  },
) {
  while (true) {
    redraw?.();
    screenOpen(
      '아래 설정으로 통합 결과서를 생성합니다.',
    );

    stdout.write(`  제품     : ${productMode}\n`);
    stdout.write(`  망       : ${networks.join(', ')}\n`);
    stdout.write(`  L열      : 선택 run 중 최신 수행일\n`);
    stdout.write(`  출력     : ${outputPath}\n`);
    stdout.write(`  선택 xlsx: ${selectedMeta.length}개\n\n`);

    opt(1, '생성');
    navBackMain();

    const choice = await readChoice(input);

    if (choice === '0') {
      return MAIN_MENU;
    }

    if (choice === 'b') {
      return BACK;
    }

    if (choice === '1') {
      return true;
    }

    await pauseInvalid(input);
  }
}

export async function runIntegrationReportWizard({
  input,
  rootDir,
  redraw,
}) {
  const productMode = await screenProduct(input, redraw);

  if (productMode === BACK || productMode === MAIN_MENU) {
    return productMode;
  }

  const networks = await screenNetworks(input, redraw);

  if (networks === BACK || networks === MAIN_MENU) {
    return networks;
  }

  const selectedMeta = await screenCombinedProductPick(
    input,
    redraw,
    rootDir,
    productMode,
    networks,
  );

  if (selectedMeta === BACK || selectedMeta === MAIN_MENU) {
    return selectedMeta;
  }

  const outputPath = await resolveUniqueOutputPath(
    rootDir,
    productMode,
  );

  const confirmed = await screenConfirm(
    input,
    redraw,
    {
      productMode,
      networks,
      selectedMeta,
      outputPath,
    },
  );

  if (confirmed === BACK || confirmed === MAIN_MENU) {
    return confirmed;
  }

  stdout.write(
    `\n${color.dim}통합 결과서 생성 중…${color.reset}\n`,
  );

  const result = await generateIntegrationReport({
    rootDir,
    outputPath,
    productMode,
    networkOrder: networks,
    selectedMeta,
  });

  stdout.write(
    `\n${color.green}✅ 저장: ${result.outputPath}${color.reset}\n\n`,
  );

  await input.question('[Enter] 계속');

  return null;
}
