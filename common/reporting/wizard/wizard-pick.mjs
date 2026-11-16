import {
  stdout,
} from 'node:process';

import {
  BACK,
  select,
} from '../../utils/menu.mjs';
import {
  color,
} from '../../utils/ui.mjs';

import {
  canonicalNetwork,
  EXECUTION_NETWORK_CHOICES,
  EXECUTION_NETWORK_MANUAL_LABEL,
} from '../integration/run-sources.mjs';
import {
  MAIN_MENU,
  navBackMain,
  opt,
  pauseInvalid,
  readChoice,
  screenOpen,
} from './wizard-cli.mjs';
import { formatPerformStamp } from './wizard-pick-xlsx-ui.mjs';
import { screenCombinedProductPick } from './wizard-pick-run-select.mjs';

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
      stdout.write(
        `\n  ${color.dim}망 이름을 입력하세요.${color.reset}\n\n`,
      );
      const answer = (await input.question(
        `망 ${index} > `,
      )).trim();

      if (!answer) {
        await pauseInvalid(input);
        continue;
      }

      return canonicalNetwork(answer);
    }

    return canonicalNetwork(choice);
  }
}

const MAX_INTEGRATION_NETWORKS = 3;

async function screenNetworks(input, redraw) {
  while (true) {
    redraw?.();
    screenOpen(
      '통합 결과서에 반영할 망 개수와 수행망을 입력하세요.',
      `망이 여러 개면 통합 결과서에 망별 열이 생깁니다. (최대 ${MAX_INTEGRATION_NETWORKS}망)`,
    );

    navBackMain();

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

    if (
      !Number.isInteger(count)
      || count < 1
      || count > MAX_INTEGRATION_NETWORKS
    ) {
      await pauseInvalid(input);
      continue;
    }

    const networks = [];

    for (let i = 1; i <= count; i += 1) {
      const name = await promptNetworkName(input, i);

      if (name === MAIN_MENU) {
        return MAIN_MENU;
      }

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

async function screenConfirm(
  input,
  redraw,
  {
    productMode,
    networks,
    selectedMeta,
    outputPath,
    outputPaths,
    format = 'xlsx',
  },
) {
  while (true) {
    redraw?.();
    screenOpen(
      '아래 설정으로 통합 결과서를 생성합니다.',
    );

    stdout.write(`  형식     : ${format === 'pptx' ? 'PPT 증적 결과서' : '엑셀 결과서'}\n`);
    stdout.write(`  제품     : ${productMode}\n`);
    stdout.write(`  망       : ${networks.join(', ')}\n`);

    if (format === 'pptx') {
      for (const path of outputPaths ?? []) {
        stdout.write(`  출력     : ${path}\n`);
      }
    } else {
      stdout.write(`  L열      : 선택 run 중 최신 수행일\n`);
      stdout.write(`  출력     : ${outputPath}\n`);
    }

    stdout.write(`  선택 xlsx: ${selectedMeta.length}개\n`);
    stdout.write(
      `  증적 이미지: ${format === 'pptx' ? '포함' : '포함 (결과·증적 한 파일)'}\n\n`,
    );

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

// --- 결과서 형식 ---

const REPORT_FORMAT_CHOICES = [
  {
    id: 'xlsx',
    label: '엑셀 결과서 (xlsx)',
  },
  {
    id: 'pptx',
    label: 'PPT 증적 결과서 (pptx)',
  },
];

async function screenReportFormat(input, redraw) {
  while (true) {
    redraw?.();
    screenOpen(
      '생성할 결과서 형식을 선택하세요.',
      '엑셀: 템플릿 통합 결과서(xlsx)에 망별 결과·증적 이미지를 한 파일에 채웁니다.',
      'PPT: 제품별 캡처 템플릿에 집계·목차·TC별 증적 이미지를 넣습니다. 망이 여러 개면 망마다 pptx 1개, 두 제품이면 제품별로 생성됩니다.',
    );

    REPORT_FORMAT_CHOICES.forEach((item, index) => {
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

    const picked = REPORT_FORMAT_CHOICES[Number(choice) - 1];

    if (picked) {
      return picked.id;
    }

    await pauseInvalid(input);
  }
}

export {
  formatPerformStamp,
  screenCombinedProductPick,
  screenConfirm,
  screenNetworks,
  screenProduct,
  screenReportFormat,
};
