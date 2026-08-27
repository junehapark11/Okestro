import {
  expect,
  type Page,
} from '@playwright/test';

import {
  UI_TIMEOUT,
  globToRegExp,
} from '../../../common/utils/actions';

const HPA_TRUE_TYPES = [
  'AbleToScale',
  'ScalingActive',
] as const;

function hpaStatusRow(
  page: Page,
  type: string,
) {
  return page
    .locator(
      'tbody.ant-table-tbody tr.ant-table-row',
    )
    .filter({
      has: page
        .locator('td.ant-table-cell')
        .getByText(type, {
          exact: true,
        }),
    })
    .first();
}

/* HPA 상태 정보에서 AbleToScale, ScalingActive가 TRUE인지 확인합니다. */
export async function expectHpaScaleStatusTrue(
  page: Page,
) {
  for (const type of HPA_TRUE_TYPES) {
    const row = hpaStatusRow(
      page,
      type,
    );

    await expect(
      row,
      `유형 "${type}" 행이 없습니다`,
    ).toBeVisible({
      timeout: UI_TIMEOUT,
    });

    await expect(
      row.locator('span.ant-tag'),
      `유형 "${type}" 상태가 TRUE가 아닙니다`,
    ).toHaveText(
      /^TRUE$/i,
      {
        timeout: UI_TIMEOUT,
      },
    );
  }
}

function toNamePattern(
  name: string | RegExp,
) {
  if (typeof name === 'string' && name.includes('*')) {
    return globToRegExp(name);
  }

  return name;
}

function parseCpuValue(
  text: string,
) {
  const normalized = text
    .replaceAll(',', '')
    .replaceAll(/\s/g, '');

  if (!normalized || normalized === '-') {
    return 0;
  }

  const match = normalized.match(/^(-?\d*\.?\d+)/);

  if (!match) {
    return 0;
  }

  return Number(match[1]);
}

/* 이름에 맞는 행 중 CPU(mCore)가 가장 큰 파드를 클릭합니다. */
export async function clickTableNameWithCpu(
  page: Page,
  name: string | RegExp,
) {
  const pattern = toNamePattern(name);
  const rows = page
    .locator(
      'tbody.ant-table-tbody tr.ant-table-row',
    )
    .filter({
      has: page.getByRole('button', {
        name: pattern,
      }),
    });

  await expect(
    rows.first(),
    `이름 "${String(name)}"에 해당하는 행이 없습니다`,
  ).toBeVisible({
    timeout: UI_TIMEOUT,
  });

  let targetRow = rows.first();

  await expect(async () => {
    const count = await rows.count();
    let bestCpu = 0;
    let found = false;

    for (let index = 0; index < count; index++) {
      const row = rows.nth(index);
      const cpuCell = row
        .locator('td[title*="mCore"]')
        .first();

      if (await cpuCell.count() === 0) {
        continue;
      }

      const cpu = parseCpuValue(
        (await cpuCell.getAttribute('title'))
        ?? '',
      );

      if (cpu > bestCpu) {
        bestCpu = cpu;
        targetRow = row;
        found = true;
      }
    }

    expect(
      found,
      `이름 "${String(name)}" 중 CPU가 0이 아닌 파드가 없습니다`,
    ).toBe(true);
  }).toPass({
    timeout: UI_TIMEOUT,
  });

  const control = targetRow
    .getByRole('button', {
      name: pattern,
    })
    .first();

  await expect(control).toBeVisible({
    timeout: UI_TIMEOUT,
  });
  await control.scrollIntoViewIfNeeded();
  await control.click();
}

export function getClusterName() {
  const clusterName = process.env.CLUSTER_NAME;

  if (!clusterName) {
    throw new Error(
      '.env 파일에 CLUSTER_NAME 값을 설정해주세요',
    );
  }

  return clusterName;
}

function dashboardClusterTab(
  page: Page,
  clusterName: string,
) {
  return page
    .getByRole('tab', {
      name: clusterName,
      exact: true,
    })
    .first();
}

async function scrollDashboardOnce(
  page: Page,
) {
  const panel = page
    .getByRole('tabpanel')
    .first();

  await expect(panel).toBeVisible({
    timeout: UI_TIMEOUT,
  });
  await panel.hover();
  await page.mouse.wheel(0, 1300);
}

/*
 * 대시보드에서 CLUSTER_NAME 탭이 선택돼 있는지 확인합니다.
 * 아니면 해당 클러스터를 선택하고, 이미 맞으면 화면을 한 번 내립니다.
 */
export async function selectDashboardClusterOrScroll(
  page: Page,
  clusterName = getClusterName(),
) {
  const clusterTab = dashboardClusterTab(
    page,
    clusterName,
  );

  await expect(
    clusterTab,
    `대시보드에 클러스터 "${clusterName}" 탭이 없습니다`,
  ).toBeVisible({
    timeout: UI_TIMEOUT,
  });

  const selected = await clusterTab.getAttribute(
    'aria-selected',
  );

  if (selected === 'true') {
    await scrollDashboardOnce(page);
    return;
  }

  await clusterTab.click();
  await expect(
    clusterTab,
    `클러스터 "${clusterName}" 탭이 선택되지 않았습니다`,
  ).toHaveAttribute(
    'aria-selected',
    'true',
    {
      timeout: UI_TIMEOUT,
    },
  );
}

/* 사이드바 알림 메뉴를 클릭하고 알림 팝오버가 열릴 때까지 기다립니다. */
export async function openNotification(
  page: Page,
) {
  const menu = page.getByRole('menuitem', {
    name: /알림/,
  });

  await expect(
    menu,
    '알림 메뉴를 찾지 못했습니다',
  ).toBeVisible({
    timeout: UI_TIMEOUT,
  });
  await menu.scrollIntoViewIfNeeded();
  await menu.click();

  await expect(
    page.getByRole('tab', {
      name: '읽지 않음',
      exact: true,
    }),
    '알림 팝오버가 열리지 않았습니다',
  ).toBeVisible({
    timeout: UI_TIMEOUT,
  });
}

