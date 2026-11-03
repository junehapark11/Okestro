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

  for (const part of parts) {
    const n = Number(part);

    if (!Number.isInteger(n) || n < 1 || n > maxIndex) {
      return { type: 'invalid' };
    }

    if (!seen.has(n)) {
      seen.add(n);
      indexes.push(n);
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

function printWorkGuide(bullets) {
  stdout.write('\n');
  stdout.write(
    `  ${color.blue}ℹ${color.reset} ${color.white}작업 안내${color.reset}\n`,
  );

  for (const text of bullets) {
    stdout.write(`  ${color.white}· ${text}${color.reset}\n`);
  }

  stdout.write('\n');
}

function printScenarioXlsxStatusWorkGuide(
  emptyColumn,
) {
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
      '일부만 ✗이어도 해당 망·시나리오 xlsx가 있으면 다음 단계에서 선택할 수 있습니다.',
    );
  }

  printWorkGuide(bullets);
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

function formatScenarioMissingNetworksSuffix(
  missingNetworks,
  networks,
) {
  if (missingNetworks.length === 0) {
    return '';
  }

  if (missingNetworks.length === networks.length) {
    return ` ${color.dim}(망 ${networks.join(' · ')} xlsx 없음)${color.reset}`;
  }

  return ` ${color.dim}(${missingNetworks.join(' · ')} xlsx 없음)${color.reset}`;
}

function networksWithNoRunXlsx(
  picked,
  networks,
  runXlsxCoverage,
) {
  return networks.filter(
    net => networkPresentCount(
      picked,
      runXlsxCoverage,
      net,
    ) === 0,
  );
}

async function pauseScenariosMissingRunXlsx(
  input,
  redraw,
  picked,
  networks,
  runXlsxCoverage,
) {
  const hasAnyMissing = picked.some(
    scen => runXlsxCoverage.get(scen.key).missingNetworks.length > 0,
  );

  if (!hasAnyMissing) {
    return true;
  }

  const needsEmptyColumnConfirm = networksWithNoRunXlsx(
    picked,
    networks,
    runXlsxCoverage,
  ).length > 0;

  while (true) {
    redraw?.();
    screenOpen('선택 시나리오 — report/run xlsx 현황');

    stdout.write('\n');
    printScenarioRunXlsxMatrix(
      picked,
      networks,
      runXlsxCoverage,
    );

    printScenarioXlsxStatusWorkGuide(needsEmptyColumnConfirm);

    if (needsEmptyColumnConfirm) {
      opt('y', '계속 생성');
      opt('n', '뒤로가기');
      stdout.write('\n');

      const choice = (await readChoice(input)).trim().toLowerCase();

      if (choice === 'y' || choice === 'yes') {
        return true;
      }

      if (choice === 'n' || choice === 'no') {
        await pauseEnter(input);
        return BACK;
      }

      await pauseInvalid(input);
      continue;
    }

    stdout.write(`  ${color.dim}[Enter] 계속${color.reset}\n`);
    opt('b', '뒤로가기');
    stdout.write('\n');

    const choice = (await input.question('> ')).trim().toLowerCase();

    if (choice === 'b') {
      return BACK;
    }

    if (choice === '') {
      return true;
    }

    await pauseInvalid(input);
  }
}

async function scenarioMultiSelectScreen(
  input,
  redraw,
  rootDir,
  {
    productMode,
    networks,
    scenarios,
    hint,
  },
) {
  if (scenarios.length === 0) {
    return { empty: true };
  }

  const runXlsxCoverage = scenarioRunXlsxCoverage(rootDir, {
    productMode,
    networks,
    scenarios,
  });

  while (true) {
    redraw?.();
    screenOpen(
      '결과서에 포함할 시나리오를 선택하세요.',
      hint,
      `${color.dim}망별 xlsx 없음 — 목록에 해당 망 이름 표시${color.reset}`,
    );

    scenarios.forEach((item, index) => {
      const { missingNetworks } = runXlsxCoverage.get(item.key);
      const suffix = formatScenarioMissingNetworksSuffix(
        missingNetworks,
        networks,
      );

      opt(index + 1, `${item.label}${suffix}`);
    });
    stdout.write('\n');
    opt('a', '전체 선택');
    navBackMain();

    const choice = await readChoice(
      input,
      'Select (복수 선택 가능, 예: 1,2,5) > ',
    );
    const parsed = parseMultiChoice(choice, scenarios.length);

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

    const picked = parsed.indexes.map(i => scenarios[i - 1]);
    const keys = picked.map(s => s.key);

    const matrixOk = await pauseScenariosMissingRunXlsx(
      input,
      redraw,
      picked,
      networks,
      runXlsxCoverage,
    );

    if (matrixOk === BACK) {
      continue;
    }

    return {
      scenarioKeys: keys,
      scenarios: picked,
    };
  }
}

function mergeScenarioPicks(...picks) {
  const scenarios = [];
  const scenarioKeys = [];

  for (const pick of picks) {
    if (!pick || pick.empty) {
      continue;
    }

    scenarios.push(...pick.scenarios);
    scenarioKeys.push(...pick.scenarioKeys);
  }

  return {
    scenarios,
    scenarioKeys,
  };
}

async function screenScenarios(
  input,
  redraw,
  rootDir,
  productMode,
  networks,
) {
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
      const contraPick = await scenarioMultiSelectScreen(
        input,
        redraw,
        rootDir,
        {
          productMode,
          networks,
          scenarios: contrabassScenarios,
          hint: 'CONTRABASS — create · delete 를 한 목록에서 선택합니다.',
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
        const violaPick = await scenarioMultiSelectScreen(
          input,
          redraw,
          rootDir,
          {
            productMode,
            networks,
            scenarios: violaScenarios,
            hint: 'VIOLA — 시나리오 폴더 목록에서 선택합니다.',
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

        return mergeScenarioPicks(contraPick, violaPick);
      }
    }
  }

  const scenarios = listScenariosForProducts(
    rootDir,
    productMode,
  );
  const hint = productMode === 'viola'
    ? 'VIOLA — 시나리오 폴더 목록에서 선택합니다.'
    : 'CONTRABASS — create · delete 를 한 목록에서 선택합니다.';

  const pick = await scenarioMultiSelectScreen(
    input,
    redraw,
    rootDir,
    {
      productMode,
      networks,
      scenarios,
      hint,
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

function groupCandidates(candidates) {
  return {
    contrabass: candidates.filter(c => c.product === 'contrabass'),
    viola: candidates.filter(c => c.product === 'viola'),
  };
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
  scenario: 44,
  network: 14,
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
      + `번호 1~${totalCount} 복수 선택 (예: 1,3)${color.reset}\n`,
  );
}

function printXlsxNetworkSubgroup(network, count) {
  stdout.write(
    `\n  ${color.dim}▸ ${network}  ${count}건${color.reset}\n`,
  );
}

function xlsxRowPrefix(
  numLabel,
  scenarioText,
  networkText,
  stampText,
) {
  return `  ${color.cyan}${padCell(numLabel, XLSX_COL.num)}${color.reset}`
    + `${' '.repeat(XLSX_COL.gap)}`
    + `${color.white}${padCell(scenarioText, XLSX_COL.scenario)}${color.reset}`
    + `${' '.repeat(XLSX_COL.gap)}`
    + `${padCell(networkText, XLSX_COL.network)}`
    + `${' '.repeat(XLSX_COL.gap)}`
    + `${color.dim}${padCell(stampText, XLSX_COL.stamp)}${color.reset}`
    + `${' '.repeat(XLSX_COL.gap)}`;
}

function printXlsxTableHeader() {
  stdout.write(
    `${color.dim}${xlsxRowPrefix('#', '시나리오', '망', '수행 시각')}`
      + `${padCell('결과', XLSX_COL.result)}${color.reset}\n`,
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
      formatPerformStamp(item.stamp),
    ) + `${formatStatsCompact(stats)}\n`,
  );
  stdout.write(
    `  ${color.dim}${xlsxScenarioColumnIndent()}↳ ${item.fileName}${color.reset}\n`,
  );
}

async function xlsxProductPickScreen(
  input,
  redraw,
  {
    productTitle,
    items,
    networks,
    statsCache,
    screenHints,
  },
) {
  const networkGroups = groupCandidatesByNetworkOrder(items, networks);
  const totalCount = items.length;

  if (totalCount === 0) {
    await pauseMessage(
      input,
      `⚠️ ${productTitle} — 선택 가능한 xlsx 가 없습니다.`,
    );
    return BACK;
  }

  while (true) {
    redraw?.();
    screenOpen(
      '결과서에 포함할 테스트 결과(xlsx)를 선택하세요.',
      ...screenHints,
    );

    printXlsxContextBanner(
      networks,
      productTitle,
      totalCount,
    );
    printXlsxSectionHeader(productTitle, totalCount);

    const indexed = [];
    let rowNum = 0;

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

    stdout.write(`\n${line.thin}\n\n`);
    opt('a', '전체 선택');
    navBackMain();

    const choice = await readChoice(
      input,
      'Select (복수 선택 가능, 예: 1,2) > ',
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

    return parsed.indexes.map(n => indexed[n - 1]);
  }
}

async function screenXlsx(
  input,
  redraw,
  rootDir,
  {
    productMode,
    scenarioKeys,
    networks,
  },
) {
  const allEntries = scanMergedRunXlsx(rootDir);
  const candidates = filterRunCandidates(allEntries, {
    productMode,
    scenarioKeys,
    networks,
  });

  if (candidates.length === 0) {
    await pauseMessage(
      input,
      '⚠️ 선택 조건에 맞는 xlsx 가 없습니다.',
    );
    return BACK;
  }

  const statsCache = new Map();
  const { contrabass, viola } = groupCandidates(candidates);
  const pickOpts = {
    networks,
    statsCache,
    screenHints: [
      '선택한 파일은 tc_id 기준으로 합쳐 통합 결과서에 반영합니다.',
    ],
  };

  if (productMode === 'both') {
    while (true) {
      const contraPick = await xlsxProductPickScreen(
        input,
        redraw,
        {
          ...pickOpts,
          productTitle: 'CONTRABASS',
          items: contrabass,
          screenHints: [
            'CONTRABASS merged xlsx 를 선택합니다. (번호 1부터)',
            pickOpts.screenHints[0],
          ],
        },
      );

      if (contraPick === BACK || contraPick === MAIN_MENU) {
        return contraPick;
      }

      while (true) {
        const violaPick = await xlsxProductPickScreen(
          input,
          redraw,
          {
            ...pickOpts,
            productTitle: 'VIOLA',
            items: viola,
            screenHints: [
              'VIOLA merged xlsx 를 선택합니다. (번호 1부터)',
              pickOpts.screenHints[0],
            ],
          },
        );

        if (violaPick === MAIN_MENU) {
          return MAIN_MENU;
        }

        if (violaPick === BACK) {
          break;
        }

        return [...contraPick, ...violaPick];
      }
    }
  }

  const singleTitle = productMode === 'viola'
    ? 'VIOLA'
    : 'CONTRABASS';
  const singleItems = productMode === 'viola'
    ? viola
    : contrabass;

  const pick = await xlsxProductPickScreen(
    input,
    redraw,
    {
      ...pickOpts,
      productTitle: singleTitle,
      items: singleItems,
    },
  );

  if (pick === BACK || pick === MAIN_MENU) {
    return pick;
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

  const scenarioPick = await screenScenarios(
    input,
    redraw,
    rootDir,
    productMode,
    networks,
  );

  if (scenarioPick === BACK || scenarioPick === MAIN_MENU) {
    return scenarioPick;
  }

  let selectedMeta = await screenXlsx(
    input,
    redraw,
    rootDir,
    {
      productMode,
      scenarioKeys: scenarioPick.scenarioKeys,
      networks,
    },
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
