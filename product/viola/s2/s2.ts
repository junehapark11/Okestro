import {
  expect,
  type Locator,
  type Page,
  type TestInfo,
} from '@playwright/test';

import { mkdir } from 'node:fs/promises';
import { dirname } from 'node:path';

import {
  UI_TIMEOUT,
} from '../../../common/utils/actions';

import {
  writeSavedArtifact,
} from '../../../common/logging/test-log';

import {
  reportArtifactPath,
} from '../../../common/utils/screenshot';

import {
  clickTab,
  revealSelectOption,
} from '../viola-common/utils';

async function columnIndexByHeader(
  table: Locator,
  header: string,
) {
  const headers = table.locator('thead th');
  const count = await headers.count();

  for (let index = 0; index < count; index += 1) {
    const text = (await headers.nth(index).innerText())
      .replace(/\s+/g, ' ')
      .trim();

    if (text === header || text.includes(header)) {
      return index;
    }
  }

  throw new Error(
    `테이블에서 "${header}" 컬럼을 찾지 못했습니다`,
  );
}

function dataRows(
  table: Locator,
) {
  return table.locator(
    'tbody.ant-table-tbody tr.ant-table-row',
  );
}

async function readPodCountFraction(
  page: Page,
) {
  const label = page
    .getByText('파드 수', {
      exact: true,
    })
    .first();

  await expect(
    label,
    '기본 정보에서 "파드 수"를 찾지 못했습니다',
  ).toBeVisible({
    timeout: UI_TIMEOUT,
  });

  const text = await label.locator('xpath=..').innerText();
  const match = text
    .slice(text.indexOf('파드 수'))
    .replace(/\s+/g, '')
    .match(/(\d+)\/(\d+)/);

  if (!match) {
    throw new Error(
      `파드 수에서 "/" 앞뒤 숫자를 읽지 못했습니다: "${text.trim()}"`,
    );
  }

  return {
    ready: Number(match[1]),
    total: Number(match[2]),
  };
}

function podStatusTable(
  page: Page,
) {
  return page
    .locator('.ant-table')
    .filter({
      has: page.locator('thead th').filter({
        hasText: '상태',
      }),
    })
    .first();
}

function isRunningStatus(
  text: string,
) {
  return text
    .toUpperCase()
    .replace(/[^A-Z]/g, '') === 'RUNNING';
}

/*
 * 기본 정보의 파드 수 앞뒤가 같고,
 * 파드 표의 모든 행이 RUNNING일 때만 통과합니다.
 */
export async function expectStatusCountMatchesTotal(
  page: Page,
) {
  const podTable = podStatusTable(page);

  await expect(
    podTable,
    '상태 컬럼이 있는 파드 테이블이 보이지 않습니다',
  ).toBeVisible({
    timeout: UI_TIMEOUT,
  });

  await expect(async () => {
    const podCountFraction = await readPodCountFraction(page);

    expect(
      podCountFraction.ready,
      `파드 수 ${podCountFraction.ready}/${podCountFraction.total}의 앞뒤 숫자가 다릅니다`,
    ).toBe(podCountFraction.total);

    const statusIndex = await columnIndexByHeader(podTable, '상태');
    const podRows = dataRows(podTable);
    const podCount = await podRows.count();
    const statuses: string[] = [];

    for (let index = 0; index < podCount; index += 1) {
      const status = (await podRows.nth(index).locator('td').nth(statusIndex).innerText())
        .replace(/\s+/g, ' ')
        .trim();

      statuses.push(status);

      expect(
        isRunningStatus(status),
        `파드 ${index + 1}번째 상태가 RUNNING이 아닙니다: ${status || '없음'}`,
      ).toBe(true);
    }

    const runningCount = statuses
      .filter(status => isRunningStatus(status))
      .length;

    expect(
      runningCount,
      `실행 중인 파드 수(${runningCount})가 배포 완료된 파드 수(${podCountFraction.ready})와 다릅니다. 상태: ${statuses.join(', ') || '없음'}`,
    ).toBe(podCountFraction.ready);
    expect(
      podCount,
      `파드 상태가 모두 RUNNING이 아닙니다. 상태: ${statuses.join(', ')}`,
    ).toBe(runningCount);

    console.log(
      [
        '\n  [파드 상태 확인]',
        `  배포되어야 할 파드 수: ${podCountFraction.total}`,
        `  배포 완료된 파드 수: ${podCountFraction.ready}`,
        `  실행 중인 파드 수: ${runningCount}`,
      ].join('\n'),
    );
  }).toPass({
    timeout: UI_TIMEOUT,
  });
}

export async function downloadPodLog(
  page: Page,
  testInfo: TestInfo,
  container?: string,
  fileName?: string,
) {
  await clickTab(
    page,
    '로그',
  );

  const downloadButton = page.getByRole(
    'button',
    {
      name: '로그 다운로드',
      exact: true,
    },
  );

  await expect(downloadButton).toBeVisible({
    timeout: UI_TIMEOUT,
  });

  const logPanel = page
    .getByRole('tabpanel')
    .filter({
      has: downloadButton,
    });

  const containerSelect = logPanel
    .locator('.ant-select')
    .first();
  const selected = containerSelect
    .locator('.ant-select-selection-item')
    .first();

  await expect(containerSelect).toBeVisible({
    timeout: UI_TIMEOUT,
  });

  const current =
    (await selected.count()) > 0
      ? (
        (await selected.getAttribute('title'))
        ?? (await selected.textContent())
        ?? ''
      ).trim()
      : '';

  if (current !== container) {
    await containerSelect.click();

    const dropdown = page
      .locator(
        '.ant-select-dropdown:not(.ant-select-dropdown-hidden)',
      )
      .last();

    await expect(dropdown).toBeVisible({
      timeout: UI_TIMEOUT,
    });

    const options = dropdown.locator(
      '.ant-select-item-option',
    );
    const option = container
      ? options
        .filter({
          hasText: container,
        })
        .first()
      : options.first();

    await revealSelectOption(dropdown, option);

    await expect(option).toBeVisible({
      timeout: UI_TIMEOUT,
    });
    await option.click();

    await expect(selected).toBeVisible({
      timeout: UI_TIMEOUT,
    });

    if (container) {
      await expect(selected).toHaveText(
        container,
        {
          timeout: UI_TIMEOUT,
        },
      );
    }
  }

  /* 컨테이너를 고르기 전에는 다운로드 버튼이 비활성입니다. */
  await expect(downloadButton).toBeEnabled({
    timeout: UI_TIMEOUT,
  });

  const downloadPromise = page.waitForEvent(
    'download',
    {
      timeout: UI_TIMEOUT,
    },
  );

  await downloadButton.click();

  const download = await downloadPromise;
  const suggested = download.suggestedFilename().replace(/[\\/]/g, '');
  const requested = fileName?.trim().replace(/[\\/]/g, '') ?? '';
  const extension = suggested.includes('.')
    ? suggested.slice(suggested.lastIndexOf('.'))
    : '.log';
  const savedName = requested
    ? (requested.includes('.') ? requested : `${requested}${extension}`)
    : suggested;
  const filePath = reportArtifactPath(
    testInfo.file,
    savedName,
  );

  await mkdir(dirname(filePath), {
    recursive: true,
  });

  await download.saveAs(filePath);

  writeSavedArtifact('로그', 'log', filePath);

  return filePath;
}
