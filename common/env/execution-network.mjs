import {
  stdout,
} from 'node:process';

import {
  BACK,
  QUIT,
  select,
} from '../utils/menu.mjs';
import {
  color,
} from '../utils/ui.mjs';

export const EXECUTION_NETWORK_ENV = 'PW_EXECUTION_NETWORK';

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
  return env[EXECUTION_NETWORK_ENV]?.trim() ?? '';
}

async function promptManualExecutionNetwork(
  input,
) {
  stdout.write('\n');

  while (true) {
    stdout.write(
      `${color.dim}목록에 없는 망 이름을 입력하세요. [0] 이전 단계로${color.reset}\n\n`,
    );
    const answer = (await input.question(
      '수행망 (직접 입력) > ',
    )).trim();

    if (answer === '0') {
      return BACK;
    }

    if (!answer) {
      stdout.write(
        `\n${color.yellow}수행망 이름을 입력해 주세요.${color.reset}\n`,
      );
      continue;
    }

    return answer;
  }
}

export async function promptExecutionNetwork(
  input,
  {
    envValue = executionNetworkFromEnv(),
  } = {},
) {
  if (envValue) {
    stdout.write(
      `\n${color.dim}수행망: ${envValue} (${EXECUTION_NETWORK_ENV} 설정)${color.reset}\n`,
    );
    return envValue;
  }

  const choice = await select(
    input,
    [
      ...EXECUTION_NETWORK_CHOICES,
      EXECUTION_NETWORK_MANUAL_LABEL,
    ],
    {
      prompt: '수행망 > ',
      heading: '▸ 수행할 망을 선택하세요',
      backLabel: '이전 단계로',
    },
  );

  if (choice === BACK || choice === QUIT) {
    return choice;
  }

  if (choice === EXECUTION_NETWORK_MANUAL_LABEL) {
    return promptManualExecutionNetwork(input);
  }

  return choice;
}
