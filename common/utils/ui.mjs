import {
  stdout,
} from 'node:process';

export const color = {
  reset: '\x1b[0m',
  blue: '\x1b[34m',
  cyan: '\x1b[36m',
  magenta: '\x1b[35m',
  white: '\x1b[37m',
  yellow: '\x1b[33m',
  green: '\x1b[32m',
  red: '\x1b[31m',
  dim: '\x1b[2m',
};

export const line = {
  single: `${color.blue}${'─'.repeat(56)}${color.reset}`,
  double: `${color.blue}${'═'.repeat(56)}${color.reset}`,
  thin: `${color.white}${'─'.repeat(56)}${color.reset}`,
};

export function printHeader(
  products,
  version,
) {
  const productLabel = products
    .map(name => name.toUpperCase())
    .join(' · ');

  stdout.write('\n');
  stdout.write(
    `${color.blue}💻 Playwright Automation Tool${color.reset}\n`,
  );
  stdout.write(`${line.single}\n`);
  stdout.write(
    `📄 Script Version     : ${version}\n`,
  );
  stdout.write(
    `👤 Maintained by      : BQA Team\n`,
  );
  stdout.write(`${line.double}\n`);
}

export function printSelectMenu(
  choices,
  {
    showDivider = true,
    backLabel,
    backPosition = 'bottom',
    letterChoices = [],
  } = {},
) {
  if (showDivider) {
    stdout.write(`\n${line.thin}\n`);
  } else {
    stdout.write('\n');
  }

  if (backLabel && backPosition === 'top') {
    stdout.write(`[0] ${backLabel}\n\n`);
  }

  choices.forEach((choice, index) => {
    stdout.write(`[${index + 1}] ${choice}\n`);
  });

  if (letterChoices.length > 0) {
    stdout.write('\n');
    for (const item of letterChoices) {
      stdout.write(`[${item.key}] ${item.label}\n`);
    }
  }

  if (backLabel && backPosition !== 'top') {
    stdout.write(`\n[0] ${backLabel}\n`);
  }

  stdout.write('\n');
}

export function printEnvPromptGuide(promptLabel) {
  stdout.write(`\n${line.thin}\n\n`);
  stdout.write(
    `   💡 ${color.yellow}[Enter]${color.reset}: 현재값 유지\n`,
  );
  stdout.write(
    `      ${color.yellow}[입력]${color.reset} : 새 값 변경\n`,
  );
  stdout.write(
    `      ${color.yellow}[b]${color.reset}    : 이전 항목으로\n`,
  );
  stdout.write(
    `      ${color.yellow}[q]${color.reset}    : 스크립트 종료\n\n`,
  );
  stdout.write(
    `${color.green}>>>>${color.reset} ${promptLabel} 환경변수를 설정합니다\n`,
  );
}

export function printEnvPromptItem({
  index,
  total,
  key,
  value,
}) {
  stdout.write(
    `\n📄 ${color.cyan}[${index}/${total}] ${key}${color.reset}\n`,
  );

  stdout.write('\n');
  stdout.write(
    `현재 ${key}: ${color.magenta}${value}${color.reset}\n`,
  );

  if (key === 'BF_EMAIL_CODE') {
    stdout.write(
      `\n   ⏳${color.dim}이메일 확인 코드가 있으면 입력하고, 없으면 Enter로 건너뛰세요.${color.reset}\n`,
    );
  }
}

export function envPromptQuestion(key, example) {
  const hint = example
    ? `${color.dim}(ex: ${example} )${color.reset}`
    : '';

  return `\n   ✏️ 새로운 ${color.cyan}${key}${color.reset} 입력${hint} > `;
}
