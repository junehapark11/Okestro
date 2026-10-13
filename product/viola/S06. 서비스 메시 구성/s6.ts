import {
  expect,
  type Page,
} from '@playwright/test';

import {
  UI_TIMEOUT,
} from '../../../common/utils/actions';

import {
  clickTab,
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

  console.log(`[S6] Istio Injection: ${status}`);
}

/* 서비스 상세 리소스 상태에서 ClusterIP를 읽어 서비스 이름 키로 저장합니다. */
export async function saveServiceClusterIp(
  page: Page,
  serviceName: string,
) {
  await clickTab(page, '리소스 상태');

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

  await expect(
    table,
    '서비스 리소스 상태의 IP 테이블이 보이지 않습니다',
  ).toBeVisible({
    timeout: UI_TIMEOUT,
  });

  const row = table
    .locator('tbody tr.ant-table-row')
    .filter({
      hasText: 'ClusterIP',
    })
    .first();

  await expect(
    row,
    `"${serviceName}" 서비스의 ClusterIP 행이 보이지 않습니다`,
  ).toBeVisible({
    timeout: UI_TIMEOUT,
  });

  const clusterIp = (
    await row.locator('td.ant-table-cell').nth(1).innerText()
  ).trim();

  expect(
    clusterIp,
    `"${serviceName}" 서비스의 ClusterIP 값이 IP 형식이 아닙니다: "${clusterIp}"`,
  ).toMatch(/^\d{1,3}(?:\.\d{1,3}){3}$/);

  serviceClusterIps.set(serviceName, clusterIp);
  console.log(`[S6] ${serviceName} ClusterIP: ${clusterIp}`);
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
