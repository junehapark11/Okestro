import {
  readFileSync,
  readdirSync,
  statSync,
  writeFileSync,
} from 'node:fs';
import {
  mkdir,
} from 'node:fs/promises';
import {
  resolve,
} from 'node:path';
import {
  stdout,
} from 'node:process';

import {
  TEST_EXECUTION_LABEL,
} from '../../../common/env/execution-network.mjs';
import {
  buildLogFileName,
  countLogTests,
  end_log,
  init_log,
  writeRunPreamble,
} from '../../../common/logging/scenario-log.mjs';
import {
  finalizeViolaScenarioReport,
} from '../../../common/reporting/product-report/finalize-viola-report.mjs';
import {
  runStampFromMs,
} from '../../../common/reporting/run-stamp.mjs';
import {
  color,
  LINE_WIDTH,
} from '../../../common/utils/ui.mjs';
import {
  fetchStorageClasses,
} from '../viola-common/api/api-config.mjs';
import {
  askScenarioPreconditions,
} from './scenario-preconditions.mjs';
import {
  resolveViolaLogContext,
  VIOLA_SCENARIOS,
} from '../viola-common/scenarios.mjs';

const BASIC_NUMBERS = [1, 2, 3, 4, 5, 6, 7, 8, 12];

const REQUIREMENTS = [
  {
    id: 1,
    label: 'GPU',
  },
  {
    id: 2,
    label: 'Helm',
  },
  {
    id: 3,
    label: 'StorageClass',
  },
  {
    id: 4,
    label: '현 고객사 요구사항 없음',
  },
];

const REQUIREMENT_PROMPT = '선택 (1-4 / 2,3 / 2-3 / a / x / s / q) > ';
const CONFIRM_PROMPT = '선택 (0 / 1) > ';

function sleep(ms) {
  return new Promise(done => {
    setTimeout(done, ms);
  });
}

function displayWidth(text) {
  let width = 0;

  for (const char of text) {
    width += /[\u1100-\u115F\u2329\u232A\u2E80-\uA4CF\uAC00-\uD7A3\uF900-\uFAFF\uFE10-\uFE19\uFE30-\uFE6F\uFF00-\uFF60\uFFE0-\uFFE6]/.test(char)
      ? 2
      : 1;
  }

  return width;
}

function padDisplay(text, width) {
  const gap = width - displayWidth(text);

  return gap > 0
    ? `${text}${' '.repeat(gap)}`
    : text;
}

function rule() {
  return `${color.dim}${'─'.repeat(LINE_WIDTH)}${color.reset}\n`;
}

function key(token, tone = color.cyan) {
  return `${tone}[${token}]${color.reset}`;
}

function statusLabel(on) {
  return on
    ? `${color.green}[ON]${color.reset}`
    : `${color.dim}[OFF]${color.reset}`;
}

function blankEnabled() {
  return {
    1: false,
    2: false,
    3: false,
    4: false,
  };
}

function writeError(message) {
  stdout.write(`\n${color.red}❌ ${message}${color.reset}\n`);
  stdout.write(
    `${color.yellow}다시 입력해 주세요.${color.reset}\n`,
  );
}

function scenarioCode(number) {
  return `S${String(number).padStart(2, '0')}`;
}

function indexScenarios(productPath) {
  const catalog = new Map();

  for (const meta of VIOLA_SCENARIOS) {
    const full = resolve(productPath, meta.folder);

    try {
      if (!statSync(full).isDirectory()) {
        continue;
      }
    } catch {
      continue;
    }

    const targets = readdirSync(full)
      .filter(entry => entry.endsWith('.spec.ts'))
      .sort((a, b) => a.localeCompare(b))
      .map(entry => `product/viola/${meta.folder}/${entry}`);

    catalog.set(meta.number, {
      number: meta.number,
      code: scenarioCode(meta.number),
      orderLabel: `S${meta.number}`,
      title: meta.title,
      folder: meta.folder,
      targets,
    });
  }

  return catalog;
}

function selectedNumbers(enabled) {
  const numbers = [...BASIC_NUMBERS];

  if (enabled[2]) {
    numbers.push(9);
  }

  if (enabled[3]) {
    numbers.push(11);
  }

  return numbers.sort((left, right) => left - right);
}

function requirementLabel(enabled) {
  if (enabled[4]) {
    return '현 고객사 요구사항 없음';
  }

  const names = [];

  if (enabled[2]) {
    names.push('Helm');
  }

  if (enabled[3]) {
    names.push('StorageClass');
  }

  return names.join(', ');
}

function hasSelection(enabled) {
  return enabled[2] || enabled[3] || enabled[4];
}

/*
 * 고객사 요구사항 입력을 반영합니다.
 * 1번과 a는 GPU(시나리오 10)가 포함되므로 선택 상태를 바꾸지 않습니다.
 */
export function applyRequirementChoice(enabled, raw) {
  const answer = raw.trim().toLowerCase();

  if (answer === 'q') {
    return {
      ok: true,
      action: 'quit',
      enabled,
    };
  }

  if (answer === 's') {
    return {
      ok: true,
      action: 'confirm',
      enabled,
    };
  }

  if (answer === 'x') {
    return {
      ok: true,
      action: 'paint',
      enabled: blankEnabled(),
    };
  }

  if (answer === 'a' || answer === '1') {
    return {
      ok: true,
      action: 'gpu',
      enabled,
    };
  }

  const ids = parseRequirementIds(answer);

  if (!ids) {
    return {
      ok: false,
      enabled,
      message: `잘못된 선택입니다: ${raw.trim() || '(빈 입력)'}`,
    };
  }

  if (ids.includes(1)) {
    return {
      ok: true,
      action: 'gpu',
      enabled,
    };
  }

  if (
    ids.includes(4)
    && ids.some(id => id === 2 || id === 3)
  ) {
    return {
      ok: false,
      enabled,
      message: '4번은 단독으로 선택합니다.',
    };
  }

  const next = {
    ...enabled,
    1: false,
  };

  if (ids.length === 1) {
    const id = ids[0];
    const turningOn = !next[id];

    if (id === 4 && turningOn) {
      next[2] = false;
      next[3] = false;
      next[4] = true;
    } else if ((id === 2 || id === 3) && turningOn) {
      next[4] = false;
      next[id] = true;
    } else {
      next[id] = turningOn;
    }

    return {
      ok: true,
      action: 'paint',
      enabled: next,
    };
  }

  if (ids.includes(4)) {
    next[2] = false;
    next[3] = false;
    next[4] = true;
  } else {
    if (ids.includes(2)) {
      next[2] = true;
    }

    if (ids.includes(3)) {
      next[3] = true;
    }

    next[4] = false;
  }

  return {
    ok: true,
    action: 'paint',
    enabled: next,
  };
}

function parseRequirementIds(answer) {
  const parts = answer.split(/[,\s]+/).filter(Boolean);
  const ids = [];

  if (parts.length === 0) {
    return null;
  }

  for (const part of parts) {
    const range = part.match(/^([1-4])-([1-4])$/);

    if (range) {
      let start = Number(range[1]);
      let end = Number(range[2]);

      if (start > end) {
        [start, end] = [end, start];
      }

      for (let number = start; number <= end; number += 1) {
        ids.push(number);
      }
      continue;
    }

    if (/^[1-4]$/.test(part)) {
      ids.push(Number(part));
      continue;
    }

    return null;
  }

  return [...new Set(ids)];
}

export function resolveBatchPlan(productPath, enabled) {
  const catalog = indexScenarios(productPath);
  const numbers = selectedNumbers(enabled);
  const basicNumbers = new Set(BASIC_NUMBERS);
  const scenarios = numbers.map(number => {
    const found = catalog.get(number);

    if (found) {
      return found;
    }

    return {
      number,
      code: scenarioCode(number),
      orderLabel: `S${number}`,
      title: '(폴더 없음)',
      folder: '',
      targets: [],
    };
  });

  return {
    requirementLabel: requirementLabel(enabled),
    scenarios,
    basic: scenarios.filter(item => basicNumbers.has(item.number)),
    extras: scenarios.filter(item => !basicNumbers.has(item.number)),
    missing: scenarios.filter(item => item.targets.length === 0),
  };
}

function paintRequirements(enabled, showTitle) {
  const nameWidth = Math.max(
    ...REQUIREMENTS.map(item => displayWidth(item.label)),
  );

  showTitle();
  stdout.write('\n▶ 고객사 요구사항을 선택하세요.\n');
  stdout.write(rule());
  stdout.write('\n');

  for (const item of REQUIREMENTS) {
    stdout.write(
      `${key(item.id)} ${padDisplay(item.label, nameWidth)}   ${statusLabel(enabled[item.id])}\n`,
    );
  }

  stdout.write('\n\n');
  stdout.write(rule());
  stdout.write(`🔧 일괄 설정\n`);
  stdout.write(
    `번호는 한 번에 하나씩 토글하거나, ${color.green}2,3${color.reset} · ${color.green}2-3${color.reset} 처럼 여러 개를 한 번에 선택할 수 있습니다.\n`,
  );
  stdout.write(
    `${key('a', color.green)} 전체 ON    ${key('x', color.yellow)} 전체 OFF\n`,
  );
  stdout.write('\n');
  stdout.write('📋 다음 단계\n');
  stdout.write(
    `${key('s')} 선택 완료 (수행 시나리오 확인)\n`,
  );
  stdout.write(
    `${key('q', color.dim)} 취소 (메인으로)\n`,
  );
  stdout.write(rule());
}

function paintScenarioLines(items) {
  for (const item of items) {
    stdout.write(` · ${item.code}: ${item.title}\n`);
  }
}

function paintConfirm(plan, showTitle) {
  showTitle();
  stdout.write('\n▶ 일괄 수행 예정 시나리오\n');
  stdout.write(rule());
  stdout.write('\n');
  stdout.write(`선택한 요구사항: ${plan.requirementLabel}\n`);
  stdout.write('\n');
  stdout.write('기본 세트 (항상 수행):\n');
  paintScenarioLines(plan.basic);

  if (plan.extras.length > 0) {
    stdout.write('\n');
    stdout.write('추가 시나리오:\n');
    paintScenarioLines(plan.extras);
  }

  if (plan.missing.length > 0) {
    stdout.write('\n');
    stdout.write(
      `${color.yellow}ℹ️ spec.ts가 없는 시나리오: ${plan.missing.map(item => item.code).join(' ')}${color.reset}\n`,
    );
  }

  stdout.write('\n');
  stdout.write(
    `실행 순서: ${plan.scenarios.map(item => item.orderLabel).join(' ')}\n`,
  );
  stdout.write('\n');
  stdout.write(rule());
  stdout.write(`${key(1)} 일괄 실행 시작\n`);
  stdout.write(`${key(0)} 뒤로가기 (요구사항 재선택)\n`);
  stdout.write(rule());
}

async function showGpuNotice(input, showTitle) {
  showTitle();
  stdout.write('\n');
  stdout.write(rule());
  stdout.write('\n');
  stdout.write(
    `  ${color.yellow}ℹ️  GPU는 아직 지원 예정입니다.${color.reset}\n`,
  );
  stdout.write('\n');
  stdout.write('     시나리오 10은 일괄 수행에 포함되지 않습니다.\n');
  stdout.write('     요구사항 선택 화면으로 돌아갑니다.\n');
  stdout.write('\n');
  stdout.write(rule());
  stdout.write('\n');
  await input.question('[Enter] 계속 진행');
}

async function confirmPlan(input, plan, showTitle) {
  while (true) {
    paintConfirm(plan, showTitle);
    const answer = (await input.question(CONFIRM_PROMPT)).trim().toLowerCase();

    if (answer === '0') {
      return 'back';
    }

    if (answer === 'q') {
      return 'quit';
    }

    if (answer === '1') {
      if (plan.missing.length > 0) {
        writeError(
          `spec.ts가 없습니다: ${plan.missing.map(item => item.code).join(', ')}`,
        );
        await sleep(1500);
        continue;
      }

      return 'run';
    }

    writeError(`잘못된 선택입니다: ${answer || '(빈 입력)'}`);
    await sleep(1500);
  }
}

export async function selectViolaBatch(input, {
  productPath,
  showTitle,
  values,
}) {
  let enabled = blankEnabled();

  while (true) {
    paintRequirements(enabled, showTitle);
    const answer = await input.question(REQUIREMENT_PROMPT);
    const result = applyRequirementChoice(enabled, answer);

    if (!result.ok) {
      writeError(result.message);
      await sleep(1500);
      continue;
    }

    enabled = result.enabled;

    if (result.action === 'quit') {
      return {
        kind: 'cancel',
      };
    }

    if (result.action === 'gpu') {
      await showGpuNotice(input, showTitle);
      continue;
    }

    if (result.action !== 'confirm') {
      continue;
    }

    if (!hasSelection(enabled)) {
      writeError('요구사항을 하나 선택해 주세요.');
      await sleep(1500);
      continue;
    }

    const plan = resolveBatchPlan(productPath, enabled);
    const choice = await confirmPlan(input, plan, showTitle);

    if (choice === 'back') {
      continue;
    }

    if (choice === 'quit') {
      return {
        kind: 'cancel',
      };
    }

    const precheck = await askIncludedPreconditions(
      input,
      plan,
      values,
    );

    return {
      kind: 'run',
      requirementLabel: plan.requirementLabel,
      scenarios: precheck.scenarios,
      precheckPassed: precheck.passed,
      precheckByNumber: precheck.precheckByNumber,
      storageClassByKey: precheck.storageClassByKey,
    };
  }
}

const batchPreconditions = [
  {
    number: 9,
    key: 's09',
    label: 'S9',
  },
  {
    number: 11,
    key: 's11',
    label: 'S11',
  },
];

/*
 * S9, S11이 포함되면 시나리오를 열기 전에 사전 확인을 받습니다.
 * n이면 그 시나리오만 빼고, 나머지는 S1부터 실행합니다.
 */
const PV_PVC_STORAGE_CLASS_NAME = 'pv/pvc';

const storageClassTargets = [
  {
    key: 's09',
    number: 9,
    label: 'S9',
    title: '[사전 확인] 시나리오 9 - StorageClass 목록 설정',
    includePvPvc: true,
  },
  {
    key: 's11',
    number: 11,
    label: 'S11',
    title: '[사전 확인] 시나리오 11 - StorageClass 목록 설정',
    includePvPvc: false,
  },
];

function storageClassRows(classes, includePvPvc) {
  const rows = classes.map((item, index) => [
    String(index + 1),
    item.name || '-',
    item.provisioner || '-',
    item.reclaimPolicy || '-',
    item.volumeBindingMode || '-',
  ]);

  if (!includePvPvc) {
    return rows;
  }

  return [
    [
      '0',
      PV_PVC_STORAGE_CLASS_NAME,
      'K8S에서 PV/PVC 생성해서 사용하기',
      '-',
      '-',
    ],
    ...rows,
  ];
}

function writeStorageClassTable(classes, includePvPvc) {
  const headers = ['#', 'Name', 'Provisioner', 'Reclaim', 'Binding'];
  const rows = storageClassRows(classes, includePvPvc);
  const widths = headers.map((header, column) => Math.max(
    displayWidth(header),
    ...rows.map(row => displayWidth(row[column] || '')),
  ));
  const format = cells => `  ${cells
    .map((cell, index) => padDisplay(cell, widths[index]))
    .join('  ')}`;

  stdout.write('\n');
  stdout.write(`  ${'total'.padEnd(20)} : ${classes.length}\n`);
  stdout.write('\n');
  stdout.write(`${format(headers)}\n`);
  stdout.write(`${format(widths.map(width => '-'.repeat(width)))}\n`);
  rows.forEach(row => {
    stdout.write(`${format(row)}\n`);
  });
  stdout.write('\n');
}

async function askStorageClass(input, classes, target) {
  const listRange = classes.length === 0
    ? ''
    : classes.length === 1
      ? '1'
      : `1-${classes.length}`;
  const rangeLabel = target.includePvPvc
    ? (
      listRange
        ? `0: ${PV_PVC_STORAGE_CLASS_NAME}, ${listRange}`
        : `0: ${PV_PVC_STORAGE_CLASS_NAME}`
    )
    : (listRange || '없음');

  if (!target.includePvPvc && classes.length === 0) {
    throw new Error(
      `${target.label}에서 고를 StorageClass가 없습니다.`,
    );
  }

  const rule = '─'.repeat(LINE_WIDTH);

  stdout.write(`\n${rule}\n`);
  stdout.write(`${target.title}\n`);
  stdout.write(`${rule}\n`);
  writeStorageClassTable(classes, target.includePvPvc);

  const prompt = `[${target.label}] 사용할 StorageClass 번호 선택 (${rangeLabel}) > `;

  while (true) {
    const answer = (await input.question(prompt)).trim();

    if (target.includePvPvc && answer === '0') {
      return PV_PVC_STORAGE_CLASS_NAME;
    }

    const selected = Number(answer);

    if (
      Number.isInteger(selected)
      && selected >= 1
      && selected <= classes.length
    ) {
      return classes[selected - 1].name;
    }

    stdout.write(`${rangeLabel} 사이 번호를 입력해 주세요.\n`);
  }
}

async function askIncludedPreconditions(
  input,
  plan,
  values,
) {
  const included = batchPreconditions.filter(item => (
    plan.scenarios.some(scenario => scenario.number === item.number)
  ));
  const linesByKey = {};
  const precheckByNumber = {};
  const passed = [];
  const skipped = [];
  let activeKey = '';
  const record = (line = '') => {
    if (!activeKey) {
      return;
    }

    linesByKey[activeKey].push(line);
  };
  const io = {
    question: prompt => input.question(prompt),
    write(line = '') {
      stdout.write(`${line}\n`);
      record(line);
    },
    log(line) {
      record(line);
    },
  };

  if (included.length === 0) {
    return {
      scenarios: plan.scenarios,
      passed,
      precheckByNumber,
    };
  }

  stdout.write('\n');

  for (const item of included) {
    activeKey = item.key;
    linesByKey[item.key] = [];
    const accepted = await askScenarioPreconditions(item.key, io);
    const scenario = plan.scenarios.find(
      entry => entry.number === item.number,
    );

    precheckByNumber[item.number] = {
      lines: linesByKey[item.key],
      passed: accepted,
      scenario,
    };

    if (accepted) {
      passed.push(item.key);
    } else {
      skipped.push(item.label);
    }
  }

  const scenarios = plan.scenarios.filter(scenario => {
    if (scenario.number === 9) {
      return passed.includes('s09');
    }

    if (scenario.number === 11) {
      return passed.includes('s11');
    }

    return true;
  });

  if (skipped.length > 0) {
    const notice = `제외된 시나리오: ${skipped.join(', ')}. 나머지 시나리오를 S1부터 실행합니다.`;
    stdout.write(`\n${notice}\n`);

    for (const item of included) {
      if (precheckByNumber[item.number]?.passed) {
        continue;
      }

      precheckByNumber[item.number].lines.push('');
      precheckByNumber[item.number].lines.push(notice);
    }
  }

  const storageClassByKey = {};
  const storageTargets = storageClassTargets.filter(item => (
    passed.includes(item.key)
  ));

  if (storageTargets.length > 0) {
    const classes = await fetchStorageClasses(values);

    for (const target of storageTargets) {
      const name = await askStorageClass(input, classes, target);
      storageClassByKey[target.key] = name;
      stdout.write(`[${target.label}] STORAGE_CLASS_NAME: ${name}\n\n`);
      precheckByNumber[target.number]?.lines.push(
        `[${target.label}] STORAGE_CLASS_NAME: ${name}`,
      );
    }
  }

  return {
    scenarios,
    passed,
    precheckByNumber,
    storageClassByKey,
  };
}

/*
 * 선택한 시나리오의 spec.ts 를 순서대로 하나씩 실행합니다.
 * 시나리오마다 Playwright 프로세스를 끝내고 다음 시나리오를 엽니다.
 */
function writeFileOnlyLines(logSession, lines) {
  for (const line of lines) {
    logSession.writeLine(`LOG_FILE_ONLY\t${line}`);
  }
}

async function openScenarioLog(
  rootDir,
  item,
  tests,
  executionNetwork,
) {
  const logContext = resolveViolaLogContext(item.folder);

  return init_log({
    rootDir,
    ...logContext,
    target: item.targets[0] || `product/viola/${item.folder}`,
    tests,
    executionNetwork,
  });
}

function clipWidth(text, width) {
  if (displayWidth(text) <= width) {
    return text;
  }

  let clipped = '';
  let used = 0;

  for (const char of text) {
    const size = displayWidth(char);

    if (used + size > width - 1) {
      break;
    }

    clipped += char;
    used += size;
  }

  return `${clipped}…`;
}

function padEndWidth(text, width) {
  return `${clipWidth(text, width)}${' '.repeat(Math.max(0, width - displayWidth(clipWidth(text, width))))}`;
}

function padStartWidth(text, width) {
  return `${' '.repeat(Math.max(0, width - displayWidth(text)))}${text}`;
}

function lastCount(text, label) {
  const pattern = new RegExp(`^${label}\\s*:\\s*(\\d+)\\s*$`, 'gm');
  let found = null;

  for (const match of text.matchAll(pattern)) {
    found = Number(match[1]);
  }

  return found;
}

function failedItems(session) {
  const seen = new Set();
  const items = [];

  for (const step of session?.failedSteps ?? []) {
    const tcId = String(step.tcId ?? '').trim();
    const tcName = String(step.tcName ?? '').trim();
    const key = tcId || tcName;

    if (!key || seen.has(key)) {
      continue;
    }

    seen.add(key);
    items.push({
      tcId,
      tcName,
    });
  }

  return items;
}

function scenarioResultFromLog(item, logFile, scenarioFailed, failures = []) {
  let pass = null;
  let fail = null;
  let na = null;

  try {
    const text = readFileSync(logFile, 'utf8');
    pass = lastCount(text, 'PASS');
    fail = lastCount(text, 'FAIL');
    na = lastCount(text, 'BLOCK');
    const legacyNa = lastCount(text, 'N/A');
    const legacySkip = lastCount(text, 'SKIP');

    if (legacyNa) {
      na = (na ?? 0) + legacyNa;
    }

    if (legacySkip) {
      na = (na ?? 0) + legacySkip;
    }
  } catch {
    pass = null;
  }

  const status = scenarioFailed || (fail ?? 0) > 0
    ? 'FAIL'
    : 'OK';

  return {
    number: item.number,
    code: item.code,
    title: item.title,
    pass,
    fail,
    na,
    status,
    failures,
  };
}

function formatStamp(date) {
  const pad = value => String(value).padStart(2, '0');

  return `${date.getFullYear()}-${pad(date.getMonth() + 1)}-${pad(date.getDate())} ${pad(date.getHours())}:${pad(date.getMinutes())}:${pad(date.getSeconds())}`;
}

function formatClock(ms) {
  const total = Math.max(0, Math.round(ms / 1000));
  const hours = Math.floor(total / 3600);
  const minutes = Math.floor((total % 3600) / 60);
  const seconds = total % 60;
  const pad = value => String(value).padStart(2, '0');

  return `${pad(hours)}:${pad(minutes)}:${pad(seconds)}`;
}

function countText(value) {
  return value == null ? '-' : String(value);
}

function formatStatus(status, useColor) {
  const text = padStartWidth(status, 6);

  if (!useColor) {
    return text;
  }

  if (status === 'OK') {
    return `${color.green}${text}${color.reset}`;
  }

  if (status === 'FAIL') {
    return `${color.red}${text}${color.reset}`;
  }

  return `${color.yellow}${text}${color.reset}`;
}

function buildBatchSummaryLines({
  startedAt,
  requirementLabel,
  results,
  useColor,
  executionNetwork = '',
}) {
  const nameWidths = results.map(item => displayWidth(`${item.code} ${item.title}`));
  const nameWidth = Math.min(
    54,
    Math.max(displayWidth('시나리오'), ...nameWidths, 8),
  );
  const rule = '─'.repeat(LINE_WIDTH);
  const border = '═'.repeat(LINE_WIDTH);
  const totals = results.reduce((sum, item) => {
    if (item.pass == null && item.fail == null && item.na == null) {
      return sum;
    }

    return {
      pass: sum.pass + (item.pass ?? 0),
      fail: sum.fail + (item.fail ?? 0),
      na: sum.na + (item.na ?? 0),
      counted: true,
    };
  }, {
    pass: 0,
    fail: 0,
    na: 0,
    counted: false,
  });
  const totalStatus = results.some(item => item.status === 'FAIL')
    ? 'FAIL'
    : results.every(item => item.status === 'BLOCK')
      ? 'BLOCK'
      : 'OK';
  const header = [
    padEndWidth('시나리오', nameWidth),
    padStartWidth('Total', 5),
    padStartWidth('PASS', 5),
    padStartWidth('FAIL', 5),
    padStartWidth('BLOCK', 5),
    padStartWidth('Status', 6),
  ].join('  ');

  const lines = [
    border,
    'VIOLA 배치 테스트 결과',
    border,
    '',
    '테스트 정보',
    `Mode       : 전체 시나리오 (${requirementLabel})`,
    `${padDisplay(TEST_EXECUTION_LABEL, 22)}: ${executionNetwork.trim() || '미지정'}`,
    `Started at : ${formatStamp(startedAt)}`,
    `Duration   : ${formatClock(Date.now() - startedAt.getTime())}`,
    `Scenarios  : ${results.map(item => item.code).join(' → ')}`,
    '',
    '시나리오별 결과',
    header,
    rule,
  ];

  for (const item of results) {
    const total = item.pass == null && item.fail == null && item.na == null
      ? null
      : (item.pass ?? 0) + (item.fail ?? 0) + (item.na ?? 0);
    const name = padEndWidth(
      `${item.code} ${item.title}`,
      nameWidth,
    );

    lines.push([
      name,
      padStartWidth(countText(total), 5),
      padStartWidth(countText(item.pass), 5),
      padStartWidth(countText(item.fail), 5),
      padStartWidth(countText(item.na), 5),
      formatStatus(item.status, useColor),
    ].join('  '));
  }

  lines.push(rule);
  lines.push([
    padEndWidth('TOTAL', nameWidth),
    padStartWidth(totals.counted ? String(totals.pass + totals.fail + totals.na) : '-', 5),
    padStartWidth(totals.counted ? String(totals.pass) : '-', 5),
    padStartWidth(totals.counted ? String(totals.fail) : '-', 5),
    padStartWidth(totals.counted ? String(totals.na) : '-', 5),
    formatStatus(totalStatus, useColor),
  ].join('  '));

  const failures = results.flatMap(item => (
    (item.failures ?? []).map(failure => ({
      scenario: `${item.code} ${item.title}`,
      tcId: failure.tcId,
      tcName: failure.tcName,
    }))
  ));

  if (failures.length > 0) {
    lines.push('');
    lines.push(
      useColor
        ? `${color.red}실패 항목${color.reset}`
        : '실패 항목',
    );

    for (const failure of failures) {
      const line = `[${failure.scenario}]  ${failure.tcId} ${failure.tcName}`;

      lines.push(
        useColor
          ? `${color.red}${line}${color.reset}`
          : line,
      );
    }
  }

  lines.push(border);

  return lines;
}

async function writeBatchSummary({
  rootDir,
  startedAt,
  requirementLabel,
  results,
  executionNetwork = '',
}) {
  const logDir = 'log/viola/batch';
  const absoluteLogDir = resolve(rootDir, logDir);
  const fileName = buildLogFileName(
    'BATCH',
    startedAt,
    logDir,
  );
  const filePath = resolve(absoluteLogDir, fileName);
  const plainLines = buildBatchSummaryLines({
    startedAt,
    requirementLabel,
    results,
    useColor: false,
    executionNetwork,
  });

  await mkdir(absoluteLogDir, {
    recursive: true,
  });
  writeFileSync(
    filePath,
    `${plainLines.join('\n')}\n`,
    'utf8',
  );

  const coloredLines = buildBatchSummaryLines({
    startedAt,
    requirementLabel,
    results,
    useColor: true,
    executionNetwork,
  });

  stdout.write(`\n${coloredLines.join('\n')}\n`);
  stdout.write(
    `\n${color.dim}배치 요약 저장: ${logDir}/${fileName}${color.reset}\n`,
  );
}

export async function runViolaBatch({
  rootDir,
  values,
  runTests,
  scenarios,
  requirementLabel,
  precheckPassed = [],
  precheckByNumber = {},
  storageClassByKey = {},
  executionNetwork = '',
}) {
  const orderLine = scenarios.map(item => item.orderLabel).join(' ');
  const batchNotes = [
    `일괄 실행 · 선택한 요구사항: ${requirementLabel}`,
    `실행 순서: ${orderLine}`,
  ];
  const runValues = {
    ...values,
  };
  const failed = [];
  const batchStartedAtMs = Date.now();
  const batchStartedAt = new Date(batchStartedAtMs);
  const batchRunStamp = runStampFromMs(batchStartedAtMs);
  const scenarioResults = [];

  if (precheckPassed.length > 0) {
    runValues.VIOLA_BATCH_PRECHECK = precheckPassed.join(',');
  }

  if (storageClassByKey.s09) {
    runValues.VIOLA_STORAGE_CLASS_S09 = storageClassByKey.s09;
  }

  if (storageClassByKey.s11) {
    runValues.VIOLA_STORAGE_CLASS_S11 = storageClassByKey.s11;
  }

  for (const precheck of Object.values(precheckByNumber)) {
    if (precheck.passed || !precheck.scenario?.folder) {
      continue;
    }

    const logSession = await openScenarioLog(
      rootDir,
      precheck.scenario,
      0,
      executionNetwork,
    );

    writeFileOnlyLines(logSession, [
      ...batchNotes,
      ...precheck.lines,
    ]);
    logSession.writeLine('사전 확인에서 제외되어 이 시나리오는 실행하지 않았습니다.');
    await end_log(logSession);
  }

  stdout.write('\nChromium은 시나리오 하나씩 순서대로 엽니다.\n\n');

  for (let index = 0; index < scenarios.length; index += 1) {
    const item = scenarios[index];
    const logContext = resolveViolaLogContext(item.folder);
    const tests = item.targets.reduce(
      (total, target) => total + countLogTests(
        rootDir,
        target,
        logContext.logDir,
      ),
      0,
    );
    const logSession = await openScenarioLog(
      rootDir,
      item,
      tests,
      executionNetwork,
    );
    const precheck = precheckByNumber[item.number];

    writeFileOnlyLines(logSession, batchNotes);

    if (precheck?.lines?.length) {
      writeFileOnlyLines(logSession, precheck.lines);
    }

    logSession.writeLine(
      `▶ [${index + 1}/${scenarios.length}] ${item.code} ${item.title}`,
    );

    let scenarioFailed = false;

    for (const target of item.targets) {
      writeRunPreamble(logSession, target);

      const exitCode = await runTests(
        target,
        runValues,
        {
          logSession,
          runStartedAt: batchStartedAtMs,
          runStamp: batchRunStamp,
          args: [
            '--workers=1',
            '--project=chromium',
          ],
        },
      );

      if (exitCode !== 0) {
        scenarioFailed = true;
      }
    }

    await finalizeViolaScenarioReport({
      rootDir,
      scenarioName: item.folder,
      runStamp: batchRunStamp,
      runStartedAt: batchStartedAtMs,
      executionNetwork,
    });

    if (scenarioFailed) {
      failed.push(item);
      logSession.writeLine(`❌ ${item.code} 실행이 실패했습니다.`);
    }

    if (index < scenarios.length - 1) {
      logSession.writeLine('');
      logSession.writeLine('');
    }

    const logFile = logSession.filePath;
    await end_log(logSession);
    scenarioResults.push(
      scenarioResultFromLog(
        item,
        logFile,
        scenarioFailed,
        failedItems(logSession),
      ),
    );
  }

  for (const precheck of Object.values(precheckByNumber)) {
    if (precheck.passed || !precheck.scenario) {
      continue;
    }

    scenarioResults.push({
      number: precheck.scenario.number,
      code: precheck.scenario.code,
      title: precheck.scenario.title,
      pass: null,
      fail: null,
      na: null,
      status: 'BLOCK',
      failures: [],
    });
  }

  scenarioResults.sort((left, right) => left.number - right.number);
  await writeBatchSummary({
    rootDir,
    startedAt: batchStartedAt,
    requirementLabel,
    results: scenarioResults,
    executionNetwork,
  });

  return failed.length === 0;
}
