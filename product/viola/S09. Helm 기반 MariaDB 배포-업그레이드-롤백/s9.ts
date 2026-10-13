import {
  expect,
  type Locator,
  type Page,
} from '@playwright/test';

import {
  UI_TIMEOUT,
} from '../../../common/utils/actions';

import {
  globToRegExp,
} from '../viola-common/utils';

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
