import {
  stdout,
} from 'node:process';

import {
  color,
  line,
} from '../../utils/ui.mjs';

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
      '시나리오·망당 xlsx가 1건이면 자동 선택하고, 2건 이상일 때는 망·시나리오별 화면에서 고릅니다.',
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
function evidenceProgressPrinter() {
  let count = 0;

  return {
    onImage() {
      count += 1;

      if (count === 1 || count % 10 === 0) {
        stdout.write(`\r  ${color.dim}증적 이미지 처리 중… ${count}개${color.reset}`);
      }
    },
    done() {
      if (count > 0) {
        stdout.write(`\r  ${color.dim}증적 이미지 처리 완료: ${count}개${color.reset}\n`);
      }
    },
  };
}

function formatMB(bytes) {
  return `${(bytes / 1024 / 1024).toFixed(1)}MB`;
}

function printEvidenceSummary(evidence) {
  if (!evidence) {
    return;
  }

  stdout.write('\n');

  if (evidence.error) {
    stdout.write(`  ${color.yellow}⚠️ ${evidence.error}${color.reset}\n`);
  } else if (evidence.inserted === 0) {
    stdout.write(
      `  ${color.yellow}⚠️ 선택한 run 폴더에서 TC 증적 이미지를 찾지 못해 이미지 없이 생성했습니다.${color.reset}\n`,
    );
  } else {
    for (const r of evidence.results) {
      for (const s of r.sheets) {
        stdout.write(
          `  · ${s.sheet}: TC ${s.tcWithImages}개 / 이미지 ${s.images}장\n`,
        );
      }
    }

    stdout.write(
      `  · 이미지 용량: ${formatMB(evidence.originalBytes)} → ${formatMB(evidence.finalBytes)} (축소 ${evidence.resized}장)\n`,
    );
  }

  if (evidence.unmatchedNoTc > 0) {
    stdout.write(
      `  ${color.yellow}· TC ID가 없는 이미지 ${evidence.unmatchedNoTc}장은 넣지 않았습니다.${color.reset}\n`,
    );
  }

  if (evidence.unmatchedNotInSheet > 0) {
    stdout.write(
      `  ${color.yellow}· 증적 시트에 없는 TC 이미지 ${evidence.unmatchedNotInSheet}장은 넣지 않았습니다.${color.reset}\n`,
    );
  }

  for (const warning of evidence.warnings.slice(0, 5)) {
    stdout.write(`  ${color.yellow}· ${warning}${color.reset}\n`);
  }

  if (evidence.warnings.length > 5) {
    stdout.write(`  ${color.yellow}· 그 외 경고 ${evidence.warnings.length - 5}건${color.reset}\n`);
  }
}

export {
  evidenceProgressPrinter,
  formatMB,
  navBackMain,
  opt,
  parseMultiChoice,
  pauseEnter,
  pauseInvalid,
  pauseMessage,
  printCombinedPickScreenHeader,
  readChoice,
  scenarioXlsxStatusWorkGuideBullets,
  screenOpen,
  printEvidenceSummary,
};
