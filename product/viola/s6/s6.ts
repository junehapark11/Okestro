import {
  expect,
  type Page,
} from '@playwright/test';

import {
  UI_TIMEOUT,
} from '../../../common/utils/actions';

import {
  clickTab,
  revealSelectOption,
} from '../viola-common/utils';

const serviceClusterIps = new Map<string, string>();

export type IstioInjectionStatus = '활성화' | '비활성화';

/* 네임스페이스 상세에서 Istio Injection을 활성화 또는 비활성화하고, 기본 정보 값이 맞는지 확인합니다. */
export async function setIstioInjection(
  page: Page,
  status: IstioInjectionStatus,
) {
  const settingsButton = page.getByRole(
    'button',
    {
      name: 'Istio Injection 설정',
      exact: true,
    },
  );

  await expect(
    settingsButton,
    'Istio Injection 설정 버튼이 보이지 않습니다',
  ).toBeVisible({
    timeout: UI_TIMEOUT,
  });
  await settingsButton.click();

  const modal = page
    .getByRole('dialog')
    .filter({
      hasText: 'Istio Injection 설정',
    })
    .first();

  await expect(
    modal,
    'Istio Injection 설정 팝업이 보이지 않습니다',
  ).toBeVisible({
    timeout: UI_TIMEOUT,
  });

  const select = modal.locator('.ant-select').first();

  await expect(
    select,
    'Istio Injection 상태 드롭다운이 보이지 않습니다',
  ).toBeVisible({
    timeout: UI_TIMEOUT,
  });
  await select.locator('.ant-select-selector').click({
    force: true,
  });

  const dropdown = page
    .locator(
      '.ant-select-dropdown:not(.ant-select-dropdown-hidden)',
    )
    .last();

  await expect(
    dropdown,
    'Istio Injection 상태 드롭다운이 열리지 않았습니다',
  ).toBeVisible({
    timeout: UI_TIMEOUT,
  });

  const option = dropdown
    .locator('.ant-select-item-option')
    .filter({
      hasText: new RegExp(`^${status}$`),
    })
    .first();

  await revealSelectOption(dropdown, option);

  await expect(
    option,
    `${status} 옵션이 보이지 않습니다`,
  ).toBeVisible({
    timeout: UI_TIMEOUT,
  });
  await option.click();

  const apply = modal.getByRole(
    'button',
    {
      name: '적용',
      exact: true,
    },
  );

  await expect(
    apply,
    '적용 버튼이 보이지 않습니다',
  ).toBeVisible({
    timeout: UI_TIMEOUT,
  });
  await apply.click();

  await expect(
    modal,
    'Istio Injection 설정 팝업이 닫히지 않았습니다',
  ).toBeHidden({
    timeout: UI_TIMEOUT,
  });

  await page.waitForTimeout(5_000);

  const item = page
    .locator('li.ant-list-item')
    .filter({
      has: page.locator('.key-area', {
        hasText: 'Istio Injection',
      }),
    })
    .first();

  await expect(
    item,
    '기본 정보에서 Istio Injection 항목이 보이지 않습니다',
  ).toBeVisible({
    timeout: UI_TIMEOUT,
  });
  await expect(
    item.locator('.value-area .text').first(),
    `Istio Injection이 ${status}가 아닙니다`,
  ).toHaveText(status, {
    timeout: UI_TIMEOUT,
  });

  console.log(`\n  [S6] Istio Injection: ${status}\n`);
}

async function readClusterIpFromBasicInfo(
  page: Page,
) {
  const labels = [
    'Cluster IP',
    'ClusterIP',
    '클러스터 IP',
    '클러스터IP',
  ];

  for (const label of labels) {
    const item = page
      .locator('li.ant-list-item')
      .filter({
        has: page.locator('.key-area', {
          hasText: label,
        }),
      })
      .first();

    if (!(await item.isVisible().catch(() => false))) {
      continue;
    }

    const value = (
      await item.locator('.value-area .text').first().innerText()
    ).trim();

    if (/^\d{1,3}(?:\.\d{1,3}){3}$/.test(value)) {
      return value;
    }
  }

  return undefined;
}

async function readIpFromAddressTable(
  page: Page,
) {
  const table = page
    .locator('.ant-table')
    .filter({
      has: page.locator('thead th').filter({
        hasText: '유형',
      }),
    })
    .filter({
      has: page.locator('thead th').filter({
        hasText: 'IP',
      }),
    })
    .first();

  if (!(await table.isVisible().catch(() => false))) {
    return undefined;
  }

  /*
   * istio-gateway처럼 유형이 NodePort여도 IP 컬럼에 ClusterIP 값이 있습니다.
   * ClusterIP 행을 우선하고, 없으면 첫 행 IP를 사용합니다.
   */
  const preferred = table
    .locator('tbody tr.ant-table-row')
    .filter({
      hasText: 'ClusterIP',
    })
    .first();
  const row = (await preferred.isVisible().catch(() => false))
    ? preferred
    : table.locator('tbody tr.ant-table-row').first();

  if (!(await row.isVisible().catch(() => false))) {
    return undefined;
  }

  const value = (
    await row.locator('td.ant-table-cell').nth(1).innerText()
  ).trim();

  return /^\d{1,3}(?:\.\d{1,3}){3}$/.test(value)
    ? value
    : undefined;
}

/* 서비스 상세 리소스 상태의 서비스 주소 IP를 읽어 저장합니다. */
export async function saveServiceClusterIp(
  page: Page,
  serviceName: string,
) {
  let clusterIp = await readClusterIpFromBasicInfo(page);

  if (!clusterIp) {
    await clickTab(page, '리소스 상태');
    clusterIp = await readIpFromAddressTable(page);
  }

  if (!clusterIp) {
    throw new Error(
      `"${serviceName}" 서비스의 IP를 서비스 상세에서 찾지 못했습니다`,
    );
  }

  serviceClusterIps.set(serviceName, clusterIp);
  console.log(`\n  [S6] ${serviceName} ClusterIP: ${clusterIp}`);
  return clusterIp;
}

/* 이전에 saveServiceClusterIp로 저장한 ClusterIP를 반환합니다. */
export function getServiceClusterIp(
  serviceName: string,
) {
  const clusterIp = serviceClusterIps.get(serviceName);

  if (!clusterIp) {
    throw new Error(
      `"${serviceName}" 서비스의 ClusterIP가 저장되어 있지 않습니다. 서비스 상세에서 saveServiceClusterIp를 먼저 호출하세요`,
    );
  }

  return clusterIp;
}
