import {
  openSync,
} from 'node:fs';
import {
  createInterface,
  type Interface,
} from 'node:readline/promises';
import {
  ReadStream,
  WriteStream,
} from 'node:tty';

import {
  expect,
  test,
  type Locator,
  type Page,
} from '@playwright/test';

import { UI_TIMEOUT } from '../../../common/utils/actions';

import { noteCreatedResource, writeScenarioLogLine } from '../../../common/logging/test-log';

import {
  listStorageClasses,
  type ViolaStorageClass,
} from './api/api';

import {
  getClusterName,
  getNamespace,
  globToRegExp,
  revealSelectOption,
} from './utils';

import {
  getYamlVar,
  loadYamlText,
} from './yaml/yaml';

const PV_PVC_STORAGE_CLASS_NAME = 'pv/pvc';
const PV_PVC_PROVISIONER = 'K8S에서 PV/PVC 생성해서 사용하기';
let selectedStorageClassName = '';

/* HARBOR_URL 호스트를 뽑아 process.env.IMAGE_REGISTRY에 넣습니다. */
export function setImageRegistryFromHarborUrl() {
  const harborUrl = process.env.HARBOR_URL?.trim() ?? '';
  const withoutScheme = harborUrl
    .replace(/\/+$/, '')
    .replace(/^https?:\/\//i, '');
  const registry = withoutScheme.split('/')[0] ?? '';

  if (!registry) {
    throw new Error(
      'IMAGE_REGISTRY를 만들 수 없습니다. .env의 HARBOR_URL을 확인해주세요',
    );
  }

  process.env.IMAGE_REGISTRY = registry;
  console.log(`[S9/S11] IMAGE_REGISTRY(HARBOR_URL): ${registry}`);
  console.log('');

  return registry;
}

function rememberStorageClassName(name: string) {
  selectedStorageClassName = name;
}

/* S9/S11 YAML에만 넣을 STORAGE_CLASS_NAME입니다. */
export function storageClassVars(scenario: string) {
  if (
    !selectedStorageClassName
    || (scenario !== 's09' && scenario !== 's11')
  ) {
    return {};
  }

  return {
    STORAGE_CLASS_NAME: selectedStorageClassName,
  };
}

/* S9/S11 실행 중 선택한 STORAGE_CLASS_NAME을 반환합니다. */
export function getStorageClassName() {
  if (!selectedStorageClassName) {
    throw new Error(
      'STORAGE_CLASS_NAME이 없습니다. S9/S11 실행 중 StorageClass를 선택해주세요',
    );
  }

  return selectedStorageClassName;
}

function displayWidth(text: string) {
  let width = 0;

  for (const char of text) {
    width += /[\u1100-\u115F\u2329\u232A\u2E80-\uA4CF\uAC00-\uD7A3\uF900-\uFAFF\uFE10-\uFE19\uFE30-\uFE6F\uFF00-\uFF60\uFFE0-\uFFE6]/.test(char)
      ? 2
      : 1;
  }

  return width;
}

function padDisplay(text: string, width: number) {
  const gap = width - displayWidth(text);

  return gap > 0
    ? `${text}${' '.repeat(gap)}`
    : text;
}

function openConsole() {
  const inputPath = process.platform === 'win32'
    ? 'CONIN$'
    : '/dev/tty';
  const outputPath = process.platform === 'win32'
    ? 'CONOUT$'
    : '/dev/tty';

  let inputFd: number;
  let outputFd: number;

  try {
    inputFd = openSync(inputPath, 'r');
    outputFd = openSync(outputPath, 'w');
  } catch {
    throw new Error(
      '콘솔 입력을 열 수 없습니다. 터미널에서 S9/S11을 실행해주세요',
    );
  }

  const input = new ReadStream(inputFd);
  const output = new WriteStream(outputFd);
  const reader = createInterface({
    input,
    output,
    terminal: true,
  });

  return {
    reader,
    write(line = '') {
      output.write(`${line}\n`);
    },
    close() {
      reader.close();
      input.destroy();
      output.destroy();
    },
  };
}

const scenarioPreconditions = {
  s09: {
    label: 'S9',
    number: '9',
    title: '[사전 확인] 시나리오 9 - Helm',
    info: '  ℹ️ MariaDB Helm 배포에 필요한 사전 설정을 확인합니다.',
    promptIndent: '    ',
    notes: [
      '    [엔지니어 확인]',
      '    - Harbor 내에 charts 폴더 생성 및 인증서 확인',
      '    - BIZ Cluster에 FluxCD 설치 확인',
      '    - BIZ Cluster에서 Helm Repository가 Harbor와 Nexus 등록 여부 확인',
      '      (kubectl get helmrepositories.source.toolkit.fluxcd.io -A)',
      '',
      '    [QA 확인]',
      '    - MariaDB chart harbor 업로드 완료',
    ],
    questions: [
      'Helm 관련 설정을 완료했나요?',
    ],
  },
  s11: {
    label: 'S11',
    number: '11',
    title: '[사전 확인] 시나리오 11 - 고객사 CSI / Harbor',
    info: '  ℹ️ MariaDB 배포에 필요한 사전 환경을 확인합니다.',
    promptIndent: '  ',
    notes: [] as string[],
    questions: [
      '클러스터에 CSI Driver가 설치되어 있나요?',
      'CSI Driver가 사용할 스토리지 서버가 정상적으로 동작하고 있나요?',
    ],
  },
};

async function askYesNo(
  reader: Interface,
  write: (line?: string) => void,
  question: string,
  promptIndent: string,
) {
  const prompt = `${promptIndent}▪ ${question} (y/n, Enter=y) > `;

  while (true) {
    const answer = (
      await reader.question(prompt)
    ).trim().toLowerCase();

    if (answer === '' || answer === 'y' || answer === 'n') {
      writeScenarioLogLine(
        `${prompt}${answer === '' ? 'y' : answer}`,
      );
      return answer !== 'n';
    }

    write('  y 또는 n을 입력해 주세요.');
  }
}

/*
 * 시나리오 9/11 사전 확인입니다.
 * 질문이 모두 y일 때만 진행하고, Enter는 y로 처리합니다.
 */
export async function confirmScenarioPreconditions(
  scenario: keyof typeof scenarioPreconditions,
) {
  const accepted = (process.env.VIOLA_BATCH_PRECHECK ?? '')
    .split(',')
    .map(item => item.trim())
    .filter(Boolean);

  if (accepted.includes(scenario)) {
    const config = scenarioPreconditions[scenario];
    console.log(
      `[${config.label}] 일괄 실행 전에 사전 확인을 마쳤습니다.\n`,
    );
    return;
  }

  const config = scenarioPreconditions[scenario];
  const consoleInput = openConsole();
  const stopped = `  ❌ 사전 확인이 완료되지 않아 시나리오 ${config.number}를 진행하지 않습니다.`;
  const rule = '─'.repeat(110);

  try {
    const write = (line = '') => {
      consoleInput.write(line);
      writeScenarioLogLine(line);
    };

    write(rule);
    write(config.title);
    write(rule);
    write('');
    write(config.info);
    write('');
    config.notes.forEach(line => {
      write(line);
    });

    if (config.notes.length > 0) {
      write('');
    }

    const answers = [];
    for (const question of config.questions) {
      answers.push(await askYesNo(
        consoleInput.reader,
        write,
        question,
        config.promptIndent,
      ));
      write('');
    }

    if (answers.some(answer => !answer)) {
      write(stopped);
      test.skip(
        true,
        `사전 확인에서 n이 입력되어 시나리오 ${config.number}를 진행하지 않습니다.`,
      );
    }

    console.log(`[${config.label}] 사전 확인을 통과했습니다.\n`);
  } finally {
    consoleInput.close();
  }
}

function storageClassRows(
  storageClasses: ViolaStorageClass[],
  includePvPvc: boolean,
) {
  const rows = storageClasses.map((item, index) => [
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
      PV_PVC_PROVISIONER,
      '-',
      '-',
    ],
    ...rows,
  ];
}

function printStorageClassTable(
  write: (line?: string) => void,
  storageClasses: ViolaStorageClass[],
  includePvPvc: boolean,
) {
  const headers = ['#', 'Name', 'Provisioner', 'Reclaim', 'Binding'];
  const rows = storageClassRows(storageClasses, includePvPvc);
  const widths = headers.map((header, column) => Math.max(
    displayWidth(header),
    ...rows.map(row => displayWidth(row[column])),
  ));
  const format = (cells: string[]) => `     ${cells
    .map((cell, index) => padDisplay(cell, widths[index]))
    .join('  ')}`;

  write('');
  write(`     ${'total'.padEnd(20)} : ${storageClasses.length}`);
  write('');
  write(format(headers));
  write(format(widths.map(width => '-'.repeat(width))));
  rows.forEach(row => {
    write(format(row));
  });
  write('');
}

/*
 * 콘솔에서 StorageClass를 고릅니다.
 * includePvPvc가 true이면 0번 pv/pvc도 보여 줍니다.
 * 선택한 값은 S9/S11 시나리오 변수로만 유지합니다.
 */
export async function selectStorageClass(
  page: Page,
  {
    includePvPvc = false,
  }: {
    includePvPvc?: boolean;
  } = {},
) {
  const preset = (
    includePvPvc
      ? process.env.VIOLA_STORAGE_CLASS_S09
      : process.env.VIOLA_STORAGE_CLASS_S11
  )?.trim();

  if (preset) {
    rememberStorageClassName(preset);
    console.log(
      `[S9/S11] 일괄 실행 전에 고른 STORAGE_CLASS_NAME: ${preset}`,
    );
    return preset;
  }

  const current = selectedStorageClassName;
  const storageClasses = await listStorageClasses(page);
  const listRange = storageClasses.length === 0
    ? ''
    : storageClasses.length === 1
      ? '1'
      : `1-${storageClasses.length}`;
  const rangeLabel = includePvPvc
    ? (
      listRange
        ? `0: ${PV_PVC_STORAGE_CLASS_NAME}, ${listRange}`
        : `0: ${PV_PVC_STORAGE_CLASS_NAME}`
    )
    : (listRange || '없음');
  const consoleInput = openConsole();

  try {
    const write = (line = '') => {
      consoleInput.write(line);
      writeScenarioLogLine(line);
    };
    const prompt = `사용할 StorageClass 번호 선택 (${rangeLabel}, Enter: 현재값 유지) > `;

    write(
      `[S9/S11] 현재 STORAGE_CLASS_NAME: ${current || '(없음)'}`,
    );
    printStorageClassTable(
      write,
      storageClasses,
      includePvPvc,
    );

    while (true) {
      const answer = (
        await consoleInput.reader.question(prompt)
      ).trim();
      writeScenarioLogLine(`${prompt}${answer}`);

      if (answer === '') {
        if (current) {
          console.log(`[S9/S11] STORAGE_CLASS_NAME: ${current}`);
          return current;
        }

        write('현재 값이 없습니다. 번호를 입력해 주세요.');
        continue;
      }

      const selected = Number(answer);
      let name = '';

      if (includePvPvc && answer === '0') {
        name = PV_PVC_STORAGE_CLASS_NAME;
      } else if (
        Number.isInteger(selected)
        && selected >= 1
        && selected <= storageClasses.length
      ) {
        name = storageClasses[selected - 1].name;
      }

      if (!name) {
        write(`${rangeLabel} 사이 번호를 입력해 주세요.`);
        continue;
      }

      rememberStorageClassName(name);
      console.log(`[S9/S11] STORAGE_CLASS_NAME: ${name}`);
      return name;
    }
  } finally {
    consoleInput.close();
  }
}

async function revealYamlText(
  page: Page,
  text: string,
) {
  const editor = page.locator('.monaco-editor').first();

  await editor.evaluate((root) => {
    const scroller = root.querySelector('.monaco-scrollable-element');

    if (scroller instanceof HTMLElement) {
      scroller.scrollTop = 0;
    }
  });

  for (let step = 0; step < 40; step += 1) {
    const lines = await editor
      .locator('.view-lines .view-line')
      .allInnerTexts();
    const visible = lines.some(line => line.replace(/\u00a0/g, ' ').includes(text));

    if (visible) {
      return;
    }

    const moved = await editor.evaluate((root) => {
      const scroller = root.querySelector('.monaco-scrollable-element');

      if (!(scroller instanceof HTMLElement)) {
        return false;
      }

      const before = scroller.scrollTop;
      scroller.scrollTop += 220;
      return scroller.scrollTop !== before;
    });

    if (!moved) {
      break;
    }
  }

  throw new Error(`YAML 편집기에서 "${text}" 줄을 찾지 못했습니다`);
}

async function replaceVisibleImageTag(
  page: Page,
  fromTag: string,
  toTag: string,
) {
  const imageLine = page
    .locator('.monaco-editor .view-lines .view-line')
    .filter({
      hasText: fromTag,
    })
    .first();

  await expect(
    imageLine,
    `화면에 보이는 YAML에서 ${fromTag} 줄을 찾지 못했습니다`,
  ).toBeVisible({
    timeout: UI_TIMEOUT,
  });
  await imageLine.click();
  await page.keyboard.press('End');

  for (let index = 0; index < fromTag.length; index += 1) {
    await page.keyboard.press('Backspace');
  }

  await page.keyboard.type(toTag);
}

async function replaceImageTagInMonaco(
  page: Page,
  fromTag: string,
  toTag: string,
) {
  return page.evaluate(({ fromTag: from, toTag: to }) => {
    const monaco = (
      window as Window & {
        monaco?: {
          editor: {
            getEditors?: () => {
              getValue?: () => string;
              setValue?: (next: string) => void;
              getModel?: () => {
                getValue: () => string;
                setValue: (next: string) => void;
              } | null;
            }[];
            getModels?: () => {
              getValue: () => string;
              setValue: (next: string) => void;
            }[];
          };
        };
      }
    ).monaco;

    const replaceImageTag = (yaml: string) => {
      if (!yaml.includes(from)) {
        return null;
      }

      return yaml.replaceAll(from, to);
    };

    const editors = monaco?.editor.getEditors?.() ?? [];

    for (const item of editors) {
      const current = item.getModel?.()?.getValue() ?? item.getValue?.() ?? '';
      const next = replaceImageTag(current);

      if (!next) {
        continue;
      }

      const model = item.getModel?.();

      if (model) {
        model.setValue(next);
      } else {
        item.setValue?.(next);
      }

      return true;
    }

    for (const model of monaco?.editor.getModels?.() ?? []) {
      const next = replaceImageTag(model.getValue());

      if (!next) {
        continue;
      }

      model.setValue(next);
      return true;
    }

    return false;
  }, {
    fromTag,
    toTag,
  });
}

async function changeImageTag(
  page: Page,
  fromTag: string,
  toTag: string,
) {
  const editor = page.locator('.monaco-editor').first();

  await expect(editor).toBeVisible({
    timeout: UI_TIMEOUT,
  });
  await revealYamlText(page, fromTag);

  const replaced = await replaceImageTagInMonaco(page, fromTag, toTag);

  if (!replaced) {
    await replaceVisibleImageTag(page, fromTag, toTag);
  }

  await revealYamlText(page, toTag);
  console.log(`\n  image 변경: ${fromTag} → ${toTag}`);
}

async function confirmImageEdit(
  page: Page,
  dialogText: string,
) {
  const confirmDialog = page
    .getByRole('dialog')
    .filter({
      hasText: dialogText,
    })
    .last();

  await expect(
    confirmDialog,
    '수정 확인 알림이 열리지 않았습니다',
  ).toBeVisible({
    timeout: UI_TIMEOUT,
  });

  const confirm = confirmDialog.getByRole('button', {
    name: '확인',
    exact: true,
  });

  await expect(confirm).toBeEnabled({
    timeout: UI_TIMEOUT,
  });
  await confirm.click();
  await expect(confirmDialog).toBeHidden({
    timeout: UI_TIMEOUT,
  });
}

/*
 * 상세 화면에서 image 태그를 바꿉니다.
 * catalog 이면 설치 목록 배포 상세의 values.yaml 을 수정합니다.
 * 아니면 StatefulSet YAML 을 수정합니다.
 */
export async function editSetImage(
  page: Page,
  fromTag: string,
  toTag: string,
  options: {
    catalog?: boolean;
  } = {},
) {
  if (options.catalog) {
    const edit = page
      .locator('.group-items')
      .getByRole('button', {
        name: '수정',
        exact: true,
      });

    await expect(
      edit,
      '배포 상세의 수정 버튼을 찾지 못했습니다',
    ).toBeVisible({
      timeout: UI_TIMEOUT,
    });
    await edit.click();
    await expect(
      page.getByText('values.yaml').first(),
      '배포 수정 화면이 열리지 않았습니다',
    ).toBeVisible({
      timeout: UI_TIMEOUT,
    });
    await changeImageTag(page, fromTag, toTag);

    const submit = page
      .locator('.footer-group')
      .getByRole('button', {
        name: '수정',
        exact: true,
      });

    await submit.scrollIntoViewIfNeeded();
    await expect(submit).toBeEnabled({
      timeout: UI_TIMEOUT,
    });
    await submit.click();
    await confirmImageEdit(page, '배포를 수정하시겠습니까?');
    console.log(`  배포 image 수정 완료: ${fromTag} → ${toTag}\n`);
    return;
  }

  const headerEdit = page
    .locator('.panel-header')
    .getByRole('button', {
      name: '수정',
      exact: true,
    });

  await expect(
    headerEdit,
    '상세 화면의 수정 버튼을 찾지 못했습니다',
  ).toBeVisible({
    timeout: UI_TIMEOUT,
  });
  await headerEdit.click();

  const validate = page.getByRole('button', {
    name: 'YAML 유효성 검사',
    exact: true,
  });

  await expect(
    validate,
    '수정 화면이 열리지 않았습니다',
  ).toBeVisible({
    timeout: UI_TIMEOUT,
  });
  await changeImageTag(page, fromTag, toTag);
  await validate.click();
  await expect(
    page.getByText('The requested YAML can be updated.'),
    'YAML 유효성 검사에 실패했습니다',
  ).toBeVisible({
    timeout: UI_TIMEOUT,
  });

  const submit = page.getByRole('button', {
    name: '수정',
    exact: true,
  }).last();

  await expect(submit).toBeEnabled({
    timeout: UI_TIMEOUT,
  });
  await submit.click();
  await confirmImageEdit(page, '알림');
  console.log(`  image 수정 완료: ${fromTag} → ${toTag}`);
}

const S9_HELM_CHART = 'mariadb';
const S9_HELM_CHART_VERSION = '21.0.6';
const S9_CATALOG_CATEGORY = '데이터베이스';
const S9_CATALOG_DESCRIPTION = 'bqa-catalog';

function escapeRegExp(value: string) {
  return value.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
}

function labeledFormItem(
  page: Page,
  label: string,
) {
  const labelText = page.getByText(label, {
    exact: true,
  });

  return page
    .locator('.form-item')
    .filter({
      visible: true,
      has: page.locator('.item-label').filter({
        has: labelText,
      }),
    })
    .or(
      page.locator('.ant-form-item').filter({
        visible: true,
        has: page.locator('.ant-form-item-label').filter({
          has: labelText,
        }),
      }),
    )
    .last();
}

async function openSelectDropdown(
  page: Page,
  select: Locator,
) {
  const input = select.locator('input').first();

  await select.locator('.ant-select-selector').click();

  const listId = await input.getAttribute('aria-controls');
  const dropdown = listId
    ? page.locator('.ant-select-dropdown').filter({
      has: page.locator(`[id="${listId}"]`),
    })
    : page.locator('.ant-select-dropdown:not(.ant-select-dropdown-hidden)');
  const opened = dropdown.last();

  await expect(
    opened,
    '선택 목록이 열리지 않았습니다',
  ).toBeVisible({
    timeout: UI_TIMEOUT,
  });

  return opened;
}

async function ensureHelmChartDeployType(page: Page) {
  const helmChart = page
    .getByRole('radio', {
      name: 'Helm Chart',
      exact: true,
    })
    .first();

  await expect(
    helmChart,
    'Helm Chart 배포 유형을 찾지 못했습니다',
  ).toBeVisible({
    timeout: UI_TIMEOUT,
  });

  if (await helmChart.isChecked()) {
    return;
  }

  await helmChart
    .locator('xpath=ancestor::label[1]')
    .click();
  await expect(helmChart).toBeChecked({
    timeout: UI_TIMEOUT,
  });
}

async function ensureFormCluster(
  page: Page,
  clusterName: string,
) {
  const select = labeledFormItem(page, '클러스터')
    .locator('.ant-select')
    .first();

  await expect(
    select,
    '클러스터 선택 상자를 찾지 못했습니다',
  ).toBeVisible({
    timeout: UI_TIMEOUT,
  });

  const selected = select
    .locator('.ant-select-selection-item')
    .first();
  const current = ((await selected.textContent()) ?? '').trim();

  if (current === clusterName) {
    return;
  }

  const dropdown = await openSelectDropdown(page, select);
  const option = dropdown
    .locator('.ant-select-item-option-content')
    .filter({
      hasText: new RegExp(`^${escapeRegExp(clusterName)}$`),
    })
    .first();

  await revealSelectOption(dropdown, option);

  await expect(
    option,
    `클러스터 "${clusterName}" 옵션을 찾지 못했습니다`,
  ).toBeVisible({
    timeout: UI_TIMEOUT,
  });
  await option.click();
  await expect(selected).toHaveText(clusterName, {
    timeout: UI_TIMEOUT,
  });
}

async function chooseLabeledSelect(
  page: Page,
  label: string,
  value: string,
) {
  const select = labeledFormItem(page, label)
    .locator('.ant-select')
    .first();

  await expect(
    select,
    `${label} 선택 상자를 찾지 못했습니다`,
  ).toBeVisible({
    timeout: UI_TIMEOUT,
  });
  await select.scrollIntoViewIfNeeded();
  await expect(
    select,
    `${label} 선택 상자가 비활성화 상태입니다`,
  ).not.toHaveClass(/ant-select-disabled/, {
    timeout: UI_TIMEOUT,
  });

  const selectedText = (
    await select.locator('.ant-select-selection-item').allInnerTexts()
  )
    .join(' ')
    .replace(/\s+/g, ' ')
    .trim();

  if (selectedText === value || selectedText.split(' ').includes(value)) {
    return;
  }

  const multiple = await select.evaluate((element) => {
    return element.classList.contains('ant-select-multiple');
  });

  if (multiple) {
    await select.locator('.ant-select-selector').click();

    const dropdown = page
      .locator('.ant-select-dropdown')
      .filter({
        visible: true,
      })
      .last();
    const row = dropdown
      .locator('.multiple-content')
      .filter({
        has: page.locator('span', {
          hasText: new RegExp(`^\\s*${escapeRegExp(value)}\\s*$`),
        }),
      })
      .first();
    const selected = select
      .locator('.ant-select-selection-item-content')
      .filter({
        hasText: new RegExp(`^\\s*${escapeRegExp(value)}\\s*$`),
      })
      .first();

    await expect(
      dropdown,
      `${label} 목록이 열리지 않았습니다`,
    ).toBeVisible({
      timeout: UI_TIMEOUT,
    });
    await revealSelectOption(dropdown, row);

    await expect(
      row,
      `${label}에서 "${value}"를 찾지 못했습니다`,
    ).toBeVisible({
      timeout: UI_TIMEOUT,
    });
    await row.locator('.ant-checkbox').click();
    await expect(
      selected,
      `${label}에 "${value}"가 선택되지 않았습니다`,
    ).toBeVisible({
      timeout: UI_TIMEOUT,
    });
    await page.keyboard.press('Escape');
    return;
  }

  const dropdown = await openSelectDropdown(page, select);
  const option = dropdown
    .locator('.ant-select-item-option-content')
    .filter({
      hasText: new RegExp(`^${escapeRegExp(value)}$`),
    })
    .first();

  await revealSelectOption(dropdown, option);

  await expect(
    option,
    `${label}에서 "${value}"를 찾지 못했습니다`,
  ).toBeVisible({
    timeout: UI_TIMEOUT,
  });
  await option.click();
  await expect(select).toContainText(value, {
    timeout: UI_TIMEOUT,
  });

  if (await dropdown.isVisible()) {
    await page.keyboard.press('Escape');
  }
}

async function fillCatalogNameAndCheckDuplicate(
  page: Page,
  name: string,
) {
  const item = labeledFormItem(page, '이름');
  const input = item.locator('input').first();

  await expect(
    input,
    '카탈로그 이름 입력을 찾지 못했습니다',
  ).toBeVisible({
    timeout: UI_TIMEOUT,
  });
  await expect(input).toBeEnabled({
    timeout: UI_TIMEOUT,
  });
  await input.fill(name);
  await expect(input).toHaveValue(name);

  await item.getByRole('button', {
    name: '중복확인',
    exact: true,
  }).click();
  await expect(
    page.getByText(/사용 가능|사용할 수 있|중복되지/),
    '카탈로그 이름 중복확인에 실패했습니다',
  ).toBeVisible({
    timeout: UI_TIMEOUT,
  });
}

/*
 * values.yaml Monaco의 모델 텍스트를 읽습니다.
 * value를 넘기면 그 내용으로 바꾸고 맨 첫 줄로 옮깁니다.
 * 이 화면은 window.monaco가 없을 수 있어, 없으면 빈 문자열을 반환합니다.
 */
async function syncValuesEditor(
  editor: Locator,
  value: string | null = null,
) {
  return editor.evaluate((root, next) => {
    type Editor = {
      getDomNode?: () => HTMLElement | null;
      getModel?: () => {
        getValue: () => string;
        setValue: (text: string) => void;
      } | null;
      getValue?: () => string;
      setValue?: (text: string) => void;
      setPosition?: (position: {
        lineNumber: number;
        column: number;
      }) => void;
      setScrollTop?: (top: number) => void;
      revealLine?: (line: number) => void;
    };

    const monaco = (
      window as Window & {
        monaco?: {
          editor: {
            getEditors?: () => Editor[];
          };
        };
      }
    ).monaco;
    const match = (monaco?.editor.getEditors?.() ?? []).find(item => {
      const node = item.getDomNode?.();

      return node === root
        || Boolean(node && (node.contains(root) || root.contains(node)));
    });

    if (!match) {
      return '';
    }

    if (typeof next === 'string') {
      const model = match.getModel?.();

      if (model) {
        model.setValue(next);
      }

      match.setValue?.(next);
    }

    match.setPosition?.({
      lineNumber: 1,
      column: 1,
    });
    match.setScrollTop?.(0);
    match.revealLine?.(1);

    return match.getModel?.()?.getValue() ?? match.getValue?.() ?? '';
  }, value);
}

/*
 * window.monaco가 없는 화면입니다.
 * insertText는 줄바꿈을 Enter로 처리해서 매 줄 들여쓰기가 누적됩니다.
 * 전체 선택 후 paste 이벤트로 원문 들여쓰기를 유지합니다.
 */
async function replaceValuesByPaste(
  page: Page,
  editor: Locator,
  value: string,
) {
  const input = editor.locator('textarea').first();
  const modifier = process.platform === 'darwin'
    ? 'Meta'
    : 'Control';

  await editor.click();
  await input.focus();
  await page.keyboard.press(`${modifier}+A`);
  await page.keyboard.press('Backspace');
  await editor.evaluate((root, text) => {
    const textarea = root.querySelector('textarea');

    if (!(textarea instanceof HTMLTextAreaElement)) {
      return;
    }

    textarea.focus();
    const data = new DataTransfer();
    data.setData('text/plain', text);
    textarea.dispatchEvent(new ClipboardEvent('paste', {
      bubbles: true,
      cancelable: true,
      clipboardData: data,
    }));
  }, value);
  await page.keyboard.press(`${modifier}+Home`);
}

const CATALOG_VALUES_HEAD = [
  'global:',
  '  imageRegistry: ""',
  '  imagePullSecrets: []',
  '  defaultStorageClass: ""',
].join('\n');

function catalogValuesApplied(text: string) {
  const normalized = text.replace(/\u00a0/g, ' ');

  return normalized.startsWith(`${CATALOG_VALUES_HEAD}\n`)
    && normalized.includes('\n  database: bqa_test_db\n');
}

async function readValuesDocument(
  page: Page,
  editor: Locator,
) {
  const modifier = process.platform === 'darwin'
    ? 'Meta'
    : 'Control';

  try {
    await page.context().grantPermissions([
      'clipboard-read',
      'clipboard-write',
    ]);
  } catch {
    /*
     * 권한 API가 없으면 브라우저 클립보드를 그대로 읽습니다.
     */
  }

  await editor.click();
  await page.keyboard.press(`${modifier}+A`);
  await page.keyboard.press(`${modifier}+C`);

  const text = await page.evaluate(async () => {
    try {
      return await navigator.clipboard.readText();
    } catch {
      return '';
    }
  });

  await page.keyboard.press(`${modifier}+Home`);

  return text;
}

/*
 * 카탈로그 허브에서 Helm Chart 카탈로그를 생성합니다.
 * 기본 정보의 README는 건드리지 않고, 상세 정의에는 s09/catalog.yml을 넣습니다.
 */
export async function createS9HelmCatalog(page: Page) {
  const registry = process.env.IMAGE_REGISTRY?.trim() ?? '';

  if (!registry) {
    throw new Error(
      'IMAGE_REGISTRY가 없습니다. HARBOR_URL로 레지스트리를 설정해주세요',
    );
  }

  const catalogName = getYamlVar('s09', 'CATALOG_HUB_NAME');
  const storageClassName = getStorageClassName();
  const useStaticPvc = storageClassName === 'pv/pvc';
  const valuesYaml = loadYamlText('s09/catalog.yml', {
    HARBOR_URL: registry,
    IMAGE_TAG: getYamlVar('s09', 'IMAGE_TAG_INITIAL'),
    EXISTING_CLAIM: useStaticPvc
      ? getYamlVar('s09', 'PVC_NAME')
      : '""',
    ...(useStaticPvc
      ? { STORAGE_CLASS_NAME: '""' }
      : {}),
  });
  const listCreate = page
    .getByRole('button', {
      name: /생성/,
    })
    .filter({
      hasText: '생성',
    })
    .first();

  await expect(
    listCreate,
    '카탈로그 생성 버튼을 찾지 못했습니다',
  ).toBeVisible({
    timeout: UI_TIMEOUT,
  });
  await listCreate.click();
  await expect(
    page.getByText('카탈로그 생성', {
      exact: true,
    }).last(),
  ).toBeVisible({
    timeout: UI_TIMEOUT,
  });

  await ensureHelmChartDeployType(page);
  await ensureFormCluster(page, getClusterName());
  await fillCatalogNameAndCheckDuplicate(page, catalogName);
  await chooseLabeledSelect(page, 'Helm Chart', S9_HELM_CHART);
  await chooseLabeledSelect(page, '차트 버전', S9_HELM_CHART_VERSION);
  await chooseLabeledSelect(page, '카테고리', S9_CATALOG_CATEGORY);

  const description = labeledFormItem(page, '설명')
    .locator('textarea')
    .first();

  await expect(
    description,
    '카탈로그 설명 입력을 찾지 못했습니다',
  ).toBeVisible({
    timeout: UI_TIMEOUT,
  });
  await description.fill(S9_CATALOG_DESCRIPTION);
  await expect(description).toHaveValue(S9_CATALOG_DESCRIPTION);

  const next = page.getByRole('button', {
    name: '다음',
    exact: true,
  });

  await next.scrollIntoViewIfNeeded();
  await expect(next).toBeEnabled({
    timeout: UI_TIMEOUT,
  });
  await next.click();

  /*
   * 상세 정의 에디터는 제목 글자가 아니라
   * section.section-body 안 #editor > .monaco-editor 입니다.
   */
  const valuesEditor = page
    .locator('#editor .monaco-editor')
    .filter({
      visible: true,
    })
    .first();

  await expect(
    valuesEditor,
    'values.yaml 에디터를 찾지 못했습니다',
  ).toBeVisible({
    timeout: UI_TIMEOUT,
  });
  /*
   * 차트 기본값도 global: 로 시작해서, 앞줄만 보면 넣은 것처럼 보입니다.
   * database 줄이 2칸 들여쓰기인지까지 확인합니다.
   * insertText는 줄마다 칸이 늘어 저장본이 깨집니다.
   */
  await expect.poll(async () => {
    let text = await readValuesDocument(page, valuesEditor);

    if (!catalogValuesApplied(text)) {
      const written = await syncValuesEditor(valuesEditor, valuesYaml);

      if (!catalogValuesApplied(written)) {
        await replaceValuesByPaste(page, valuesEditor, valuesYaml);
        text = await readValuesDocument(page, valuesEditor);
      }
    }

    return catalogValuesApplied(text);
  }, {
    message: 'values.yaml 에디터에 catalog.yml을 넣지 못했습니다',
    timeout: UI_TIMEOUT,
    intervals: [400, 800, 1_200],
  }).toBe(true);

  const create = page
    .locator('.footer-group')
    .getByRole('button', {
      name: '생성',
      exact: true,
    });

  await expect(create).toBeEnabled({
    timeout: UI_TIMEOUT,
  });
  await create.click();

  /*
   * 생성은 확인 팝업 없이 허브로 돌아갑니다.
   * 화면에는 "생성되었습니다" 토스트만 잠깐 남습니다.
   */
  await page.waitForURL(
    url => url.pathname.endsWith('/service-catalog/hub'),
    { timeout: UI_TIMEOUT },
  );
  await expect(
    page.getByText(/생성되었습니다|생성이 완료되었습니다/).first(),
    '카탈로그 생성 성공 메시지를 찾지 못했습니다',
  ).toBeVisible({
    timeout: UI_TIMEOUT,
  });
  noteCreatedResource('Catalog', catalogName);
}

/*
 * 카탈로그 상세에서 설치를 누른 뒤 네임스페이스와 배포 이름을 넣고 설치합니다.
 * 카드 클릭은 clickCatalogCard가 담당합니다. values.yaml은 화면에 채워진 값을 유지합니다.
 */
export async function installS9HelmCatalog(page: Page) {
  const openInstall = page.getByRole('button', {
    name: '설치',
    exact: true,
  }).first();

  await expect(
    openInstall,
    '카탈로그 설치 버튼을 찾지 못했습니다',
  ).toBeVisible({
    timeout: UI_TIMEOUT,
  });
  await expect(openInstall).toBeEnabled({
    timeout: UI_TIMEOUT,
  });
  await openInstall.click();

  await expect(
    page.getByText('카탈로그 설치', {
      exact: true,
    }).last(),
    '카탈로그 설치 화면이 열리지 않았습니다',
  ).toBeVisible({
    timeout: UI_TIMEOUT,
  });

  await chooseLabeledSelect(page, '네임스페이스', getNamespace());
  await fillCatalogNameAndCheckDuplicate(
    page,
    getYamlVar('s09', 'CATALOG_STATEFULSET_NAME'),
  );

  const install = page
    .locator('.footer-group')
    .getByRole('button', {
      name: '설치',
      exact: true,
    });

  await install.scrollIntoViewIfNeeded();
  await expect(install).toBeEnabled({
    timeout: UI_TIMEOUT,
  });
  await install.click();

  /*
   * 설치도 확인 팝업 없이 설치 목록으로 돌아갑니다.
   * 목록에 배포 이름이 보이면 설치 요청이 들어간 것입니다.
   */
  const deployName = getYamlVar('s09', 'CATALOG_STATEFULSET_NAME');

  await expect(
    page.getByRole('tab', {
      name: '설치 목록',
      selected: true,
    }),
    '카탈로그 설치 후 설치 목록으로 이동하지 않았습니다',
  ).toBeVisible({
    timeout: UI_TIMEOUT,
  });
  await expect(
    page.getByRole('button', {
      name: deployName,
      exact: true,
    }),
    '설치 목록에서 배포를 찾지 못했습니다',
  ).toBeVisible({
    timeout: UI_TIMEOUT,
  });
  noteCreatedResource('HelmRelease', deployName);
}

async function scrollYamlEditorBy(
  editor: Locator,
  amount: number,
) {
  return editor.evaluate((root, delta) => {
    const scroller = root.querySelector(
      '.monaco-scrollable-element',
    );

    if (!(scroller instanceof HTMLElement)) {
      return false;
    }

    const before = scroller.scrollTop;
    scroller.scrollTop += delta;
    return scroller.scrollTop !== before;
  }, amount);
}

async function visibleYamlLines(
  editor: Locator,
) {
  const texts = await editor
    .locator('.view-lines .view-line')
    .allInnerTexts();

  return texts.map((text) => text.replace(/\u00a0/g, ' '));
}

function yamlLinesHaveImageTag(
  lines: string[],
) {
  const hasImage = lines.some((line) => /^\s*image:\s*$/.test(line));
  const hasTag = lines.some((line) => /^\s*tag:\s*/.test(line));

  return hasImage && hasTag;
}

async function revealImageTagInYamlEditor(
  editor: Locator,
) {
  await editor.evaluate((root) => {
    const scroller = root.querySelector(
      '.monaco-scrollable-element',
    );

    if (scroller instanceof HTMLElement) {
      scroller.scrollTop = 0;
    }
  });

  let sawImage = false;

  for (let step = 0; step < 12; step++) {
    const lines = await visibleYamlLines(editor);

    if (yamlLinesHaveImageTag(lines)) {
      return;
    }

    if (lines.some((line) => /^\s*image:\s*$/.test(line))) {
      sawImage = true;
      await scrollYamlEditorBy(editor, 80);
      continue;
    }

    if (sawImage) {
      await scrollYamlEditorBy(editor, -160);
      return;
    }

    const moved = await scrollYamlEditorBy(editor, 160);

    if (!moved) {
      break;
    }
  }

  const lines = await visibleYamlLines(editor);

  expect(
    yamlLinesHaveImageTag(lines),
    'YAML 화면에서 image.tag가 보이지 않습니다',
  ).toBe(true);
}

function isRevisionNumberHeader(
  text: string,
) {
  return text === '리비전'
    || text.startsWith('리비전')
    || text === '번호'
    || text.startsWith('번호')
    || text === '버전'
    || /^버전(\s|$)/.test(text);
}

async function revisionHistoryTable(
  page: Page,
) {
  const table = page
    .locator('.ant-table')
    .filter({
      visible: true,
      has: page.locator('thead th').filter({
        hasText: /^리비전$|^번호$|^버전$/,
      }),
    })
    .last();

  await expect(
    table,
    '수정 이력 테이블을 찾지 못했습니다',
  ).toBeVisible({
    timeout: UI_TIMEOUT,
  });

  return table;
}

async function revisionNumberColumnIndex(
  table: Locator,
) {
  const headers = table.locator('thead th');
  const count = await headers.count();

  for (let index = 0; index < count; index++) {
    const text = (await headers.nth(index).innerText())
      .replace(/\s+/g, ' ')
      .trim();

    if (isRevisionNumberHeader(text)) {
      return index;
    }
  }

  throw new Error('수정 이력 테이블에서 리비전 컬럼을 찾지 못했습니다');
}

export async function closeRevisionYamlDialog(
  page: Page,
) {
  const dialog = page
    .getByRole('dialog')
    .filter({
      hasText: 'YAML',
    })
    .first();

  if (await dialog.count() === 0) {
    return;
  }

  const confirm = dialog.getByRole('button', {
    name: '확인',
    exact: true,
  });

  if (await confirm.count() > 0) {
    await confirm.click();
  } else {
    await page.keyboard.press('Escape');
  }

  await expect(dialog).toBeHidden({
    timeout: UI_TIMEOUT,
  });
}

/*
 * 수정 이력에서 지정한 번호(리비전)의 YAML 버튼을 열고,
 * values.yaml에서 image.tag가 보이도록 에디터를 스크롤합니다.
 */
export async function openRevisionYamlAndRevealImageTag(
  page: Page,
  revision: number,
) {
  const table = await revisionHistoryTable(page);
  const columnIndex = await revisionNumberColumnIndex(table);
  const rows = table.locator(
    'tbody.ant-table-tbody tr.ant-table-row',
  );

  await expect(
    rows.first(),
    '수정 이력 행을 찾지 못했습니다',
  ).toBeVisible({
    timeout: UI_TIMEOUT,
  });

  const rowCount = await rows.count();
  let targetRow = rows.first();
  let found = false;

  for (let index = 0; index < rowCount; index++) {
    const numberText = (
      await rows.nth(index).locator('td').nth(columnIndex).innerText()
    ).trim();

    if (numberText === String(revision)) {
      targetRow = rows.nth(index);
      found = true;
      break;
    }
  }

  expect(
    found,
    `수정 이력에서 번호 ${revision} 행을 찾지 못했습니다`,
  ).toBe(true);

  const yamlButton = targetRow
    .locator('td')
    .last()
    .locator('button')
    .first();

  await expect(
    yamlButton,
    `수정 이력 번호 ${revision} YAML 버튼을 찾지 못했습니다`,
  ).toBeVisible({
    timeout: UI_TIMEOUT,
  });
  await yamlButton.click();

  const dialog = page
    .getByRole('dialog')
    .filter({
      hasText: 'YAML',
    })
    .first();

  await expect(
    dialog,
    'YAML 화면이 열리지 않았습니다',
  ).toBeVisible({
    timeout: UI_TIMEOUT,
  });

  const editor = dialog
    .locator('.monaco-editor')
    .or(page.locator('.monaco-editor'))
    .first();

  await expect(
    editor,
    'YAML 에디터를 찾지 못했습니다',
  ).toBeVisible({
    timeout: UI_TIMEOUT,
  });

  await revealImageTagInYamlEditor(editor);
}

function catalogCardNamePattern(
  name: string | RegExp,
) {
  if (typeof name !== 'string') {
    return name;
  }

  if (!name.includes('*')) {
    return name;
  }

  const exact = globToRegExp(name);

  return new RegExp(
    exact.source.replace(/^\^/, '').replace(/\$$/, ''),
  );
}

/*
 * 카탈로그 허브 카드에서 이름(제목)을 클릭합니다.
 * 카드 본문은 클릭해도 상세로 들어가지 않으므로 제목 버튼/링크를 누릅니다.
 */
export async function clickCatalogCard(
  page: Page,
  name: string | RegExp,
) {
  const pattern = catalogCardNamePattern(name);
  const card = page
    .locator('.ant-card')
    .filter({
      visible: true,
      hasText: pattern,
    })
    .first();

  await expect(
    card,
    '카탈로그 카드를 찾지 못했습니다',
  ).toBeVisible({
    timeout: UI_TIMEOUT,
  });

  const title = card
    .getByRole('button', {
      name: pattern,
    })
    .or(
      card.getByRole('link', {
        name: pattern,
      }),
    )
    .or(
      card.getByText(pattern, {
        exact: false,
      }),
    )
    .first();

  await expect(
    title,
    '카탈로그 카드 제목을 찾지 못했습니다',
  ).toBeVisible({
    timeout: UI_TIMEOUT,
  });
  await title.scrollIntoViewIfNeeded();
  await title.click();
}
