import {
  stdout,
} from 'node:process';

import {
  BACK,
  QUIT,
} from '../utils/menu.mjs';
import {
  color,
} from '../utils/ui.mjs';

export const TEST_EXECUTION_ENV = 'TEST_EXECUTION';

export const TEST_EXECUTION_LABEL = '테스트 수행망';

/** 제품 env · 메인 메뉴 변경 액션 표시명 */
export const CHANGE_TEST_EXECUTION_ACTION_LABEL = '테스트 수행 망 변경';

export const CHANGE_TEST_EXECUTION_MENU = Symbol(
  'changeTestExecution',
);

export const EXECUTION_NETWORK_CHOICES = [
  '운영망',
  '외부망',
  '내부망',
  'DR망',
];

export const EXECUTION_NETWORK_MANUAL_LABEL = '직접 입력';

const FILENAME_UNSAFE = /[\\/:*?"<>|]/g;

export function sanitizeExecutionNetworkForFile(
  label,
) {
  return String(label)
    .trim()
    .replace(FILENAME_UNSAFE, '_');
}

export function executionNetworkFromEnv(
  env = process.env,
) {
  return env[TEST_EXECUTION_ENV]?.trim() ?? '';
}

export function resolveTestExecution(
  values = {},
) {
  return String(values[TEST_EXECUTION_ENV] ?? '').trim();
}

export function formatTestExecutionDisplay(
  values = {},
) {
  const label = resolveTestExecution(values);

  return label || '(미설정)';
}

async function promptManualExecutionNetwork(
  input,
) {
  stdout.write('\n');

  while (true) {
    stdout.write(
      `${color.dim}목록에 없는 망 이름을 입력하세요. `
      + `[0] 환경 설정 메뉴로${color.reset}\n\n`,
    );
    const answer = (await input.question(
      `${TEST_EXECUTION_LABEL} (직접 입력) > `,
    )).trim();

    if (answer === '0') {
      return BACK;
    }

    if (!answer) {
      stdout.write(
        `\n${color.yellow}${TEST_EXECUTION_LABEL} 이름을 입력해 주세요.${color.reset}\n`,
      );
      continue;
    }

    return answer;
  }
}

export function printTestExecutionNumberedOptions() {
  stdout.write('\n');

  for (let i = 0; i < EXECUTION_NETWORK_CHOICES.length; i += 1) {
    stdout.write(
      `   ${color.cyan}${i + 1}.${color.reset} `
      + `${EXECUTION_NETWORK_CHOICES[i]}\n`,
    );
  }

  const manualIndex = EXECUTION_NETWORK_CHOICES.length + 1;

  stdout.write(
    `   ${color.cyan}${manualIndex}.${color.reset} `
    + `${EXECUTION_NETWORK_MANUAL_LABEL}\n`,
  );
  stdout.write(
    `   ${color.cyan}0.${color.reset} 이전 단계로\n`,
  );
}

/**
 * 공통 env prompt(📄 [n/total] …) 다음 번호 입력으로 선택.
 */
export async function readTestExecutionSelection(
  input,
  {
    current = '',
    printOptions = true,
  } = {},
) {
  if (printOptions) {
    printTestExecutionNumberedOptions();
  }

  while (true) {
    const answer = (await input.question(
      `\n   ✏️ ${color.cyan}${TEST_EXECUTION_LABEL}${color.reset} 선택 > `,
    )).trim();
    const command = answer.toLowerCase();

    if (command === 'q') {
      return QUIT;
    }

    if (command === 'b' || answer === '0') {
      return BACK;
    }

    if (answer === '') {
      if (String(current).trim()) {
        return String(current).trim();
      }

      stdout.write(
        `\n${color.yellow}${TEST_EXECUTION_LABEL}을 선택해 주세요 `
        + `(1~${EXECUTION_NETWORK_CHOICES.length + 1}).${color.reset}\n`,
      );
      continue;
    }

    const num = Number(answer);

    if (
      Number.isInteger(num)
      && num >= 1
      && num <= EXECUTION_NETWORK_CHOICES.length
    ) {
      return EXECUTION_NETWORK_CHOICES[num - 1];
    }

    if (
      Number.isInteger(num)
      && num === EXECUTION_NETWORK_CHOICES.length + 1
    ) {
      const manual = await promptManualExecutionNetwork(input);

      if (manual === BACK || manual === QUIT) {
        return manual;
      }

      return manual;
    }

    stdout.write(
      `\n${color.red}❌ 잘못된 선택입니다: ${answer}${color.reset}\n`,
    );
    stdout.write(
      `${color.yellow}1~${EXECUTION_NETWORK_CHOICES.length + 1} 번호 또는 `
      + `[0] 이전 단계로 입력해 주세요.${color.reset}\n`,
    );
  }
}

/** 메인·제품 env 「변경」 — env 단계 헤더 없이 목록+선택 */
export async function promptTestExecutionChoice(
  input,
  {
    heading = '',
  } = {},
) {
  if (heading) {
    stdout.write(`\n${heading}\n`);
  }

  return readTestExecutionSelection(input);
}

export async function changeTestExecution(
  input,
  environment,
  {
    currentValue = '',
  } = {},
) {
  const heading = currentValue.trim()
    ? `▸ ${TEST_EXECUTION_LABEL} 변경 (현재: ${currentValue.trim()})`
    : `▸ ${TEST_EXECUTION_LABEL} 설정`;

  const choice = await promptTestExecutionChoice(
    input,
    { heading },
  );

  if (choice === BACK || choice === QUIT) {
    return choice;
  }

  environment.updateEnv(
    {
      [TEST_EXECUTION_ENV]: choice,
    },
    ['root'],
  );

  stdout.write(
    `\n${color.green}✅ ${TEST_EXECUTION_LABEL}: ${choice}${color.reset}\n\n`,
  );

  return choice;
}

export function warnMissingTestExecution() {
  stdout.write(
    `\n${color.yellow}⚠️ ${TEST_EXECUTION_LABEL}(${TEST_EXECUTION_ENV})이 설정되지 않았습니다.`
    + `\n   공통 환경 설정에서 포털 URL·계정과 함께 ${TEST_EXECUTION_LABEL}을 설정해 주세요.`
    + `\n   메인 메뉴 [m] 또는 제품 환경 설정의 「${CHANGE_TEST_EXECUTION_ACTION_LABEL}」으로도 설정할 수 있습니다.${color.reset}\n\n`,
  );
}
