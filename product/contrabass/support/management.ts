import {
  expect,
  type Locator,
  type Page,
} from '@playwright/test';

import {
  clickMenuItem,
  openMenuGroup,
} from '../../../common/utils/actions';

const SYSTEM_INSPECTION_RESULT_TIMEOUT_MS = 10 * 60_000;
const DIAGRAM_LOAD_TIMEOUT_MS = 60_000;
const TABLE_LOAD_TIMEOUT_MS = 30_000;

export const MANAGEMENT_DIAGRAMS = [
  '랙 구성도',
  '물리 네트워크 구성도',
  '가상 네트워크 구성도',
] as const;

export type ManagementDiagram = typeof MANAGEMENT_DIAGRAMS[number];

export class ManagementPage {
  private readonly selectAllCheckbox: Locator;
  private readonly executeButton: Locator;
  private readonly selectedItemCount: Locator;
  private readonly resultRows: Locator;
  private readonly monitoringMenu: Locator;
  private readonly diagramMenus: Record<ManagementDiagram, Locator>;
  private readonly dataCenterTable: Locator;
  private readonly equipmentExpandButtons: Locator;

  constructor(private readonly page: Page) {
    this.selectAllCheckbox = page.getByRole('checkbox', { name: 'Select all' });
    this.executeButton = page.getByRole('button', {
      name: 'add 실행',
      exact: true,
    });
    this.selectedItemCount = page.getByText(/\d+\s*개\s*선택\s*됨/).first();
    this.resultRows = page.locator('tr.ant-table-expanded-row');
    this.monitoringMenu = page
      .getByText('browse_activity모니터링', { exact: true })
      .filter({ visible: true })
      .first();
    this.diagramMenus = {
      '랙 구성도': page.getByText('랙 구성도', { exact: true }).filter({ visible: true }).first(),
      '물리 네트워크 구성도': page
        .getByText('물리 네트워크 구성도', { exact: true })
        .filter({ visible: true })
        .first(),
      '가상 네트워크 구성도': page
        .getByText('가상 네트워크 구성도', { exact: true })
        .filter({ visible: true })
        .first(),
    };
    this.dataCenterTable = page.locator('table').filter({
      has: page.getByRole('columnheader', { name: '랙 수', exact: true }),
    }).first();
    this.equipmentExpandButtons = page.getByRole('button', {
      name: 'Expand row',
      exact: true,
    });
  }

  async openSystemInspection(): Promise<void> {
    await openMenuGroup(this.page, '관리');
    await clickMenuItem(this.page, '시스템 점검');
    await expect(this.selectAllCheckbox).toBeVisible();
  }

  async selectAllInspectionItems(): Promise<number> {
    await this.selectAllCheckbox.check();
    await expect(this.selectAllCheckbox).toBeChecked();
    await expect(this.selectedItemCount).toBeVisible();

    const selectedItemCountText = await this.selectedItemCount.innerText();
    const countMatch = selectedItemCountText.match(/(\d+)\s*개/);
    const count = Number(countMatch?.[1]);
    if (!Number.isInteger(count) || count < 1) {
      throw new Error(`선택된 시스템 점검 항목 수를 확인할 수 없습니다: ${selectedItemCountText}`);
    }
    return count;
  }

  async executeInspection(expectedResultCount: number): Promise<void> {
    await expect(this.executeButton).toBeVisible();
    await this.executeButton.click();

    await expect(this.resultRows).toHaveCount(expectedResultCount, {
      timeout: SYSTEM_INSPECTION_RESULT_TIMEOUT_MS,
    });
    await expect.poll(async () => {
      const results = await this.resultRows.allTextContents();
      return results.length === expectedResultCount
        && results.every(result => result.trim().length > 0);
    }, {
      message: `선택한 시스템 점검 ${expectedResultCount}개의 결과가 모두 출력되어야 합니다.`,
      timeout: SYSTEM_INSPECTION_RESULT_TIMEOUT_MS,
      intervals: [500, 1_000, 2_000, 5_000],
    }).toBe(true);
  }

  inspectionResults(): Locator {
    return this.resultRows;
  }

  async openMonitoring(): Promise<void> {
    await expect(this.monitoringMenu).toBeVisible();
    await this.monitoringMenu.click();
    await expect(this.diagramMenus['랙 구성도']).toBeVisible();
  }

  async openDiagram(diagram: ManagementDiagram): Promise<void> {
    const menu = this.diagramMenus[diagram];
    await expect(menu).toBeVisible();
    await menu.click();
    await expect(this.page.getByText(diagram, { exact: true }).last()).toBeVisible();
    await expect.poll(
      async () => this.page.locator('.ant-spin-spinning:visible').count(),
      {
        message: `${diagram} 로딩이 완료되어야 합니다.`,
        timeout: DIAGRAM_LOAD_TIMEOUT_MS,
        intervals: [250, 500, 1_000],
      },
    ).toBe(0);
  }

  async selectDataCenterWithMostRacks(): Promise<string> {
    await expect(this.dataCenterTable).toBeVisible({ timeout: TABLE_LOAD_TIMEOUT_MS });
    const rackCountColumnIndex = await this.dataCenterTable
      .getByRole('columnheader', { name: '랙 수', exact: true })
      .evaluate(header => (header as HTMLTableCellElement).cellIndex);

    const rows = this.dataCenterTable.locator('tbody tr.ant-table-row');
    await expect(rows.first()).toBeVisible({ timeout: TABLE_LOAD_TIMEOUT_MS });
    const rowCount = await rows.count();
    let selectedRowIndex = 0;
    let highestRackCount = -1;

    for (let rowIndex = 0; rowIndex < rowCount; rowIndex += 1) {
      const cells = await rows.nth(rowIndex).locator('td').allInnerTexts();
      const rackCountText = cells[rackCountColumnIndex];
      if (rackCountText === undefined) {
        throw new Error(`데이터센터 ${rowIndex + 1}행의 랙 수 셀을 찾을 수 없습니다.`);
      }
      const rackCount = Number.parseInt(rackCountText.trim(), 10);
      if (!Number.isInteger(rackCount)) {
        throw new Error(`데이터센터의 랙 수를 숫자로 읽을 수 없습니다: ${rackCountText}`);
      }
      if (rackCount > highestRackCount) {
        highestRackCount = rackCount;
        selectedRowIndex = rowIndex;
      }
    }

    if (highestRackCount < 1) {
      throw new Error('접속할 수 있는 랙이 있는 데이터센터가 없습니다.');
    }

    const selectedRow = rows.nth(selectedRowIndex);
    const dataCenterName = (await selectedRow.locator('td').first().innerText()).trim();
    const dataCenterButton = selectedRow.getByRole('button', {
      name: dataCenterName,
      exact: true,
    });
    await expect(dataCenterButton).toBeVisible();
    await dataCenterButton.click();
    await expect(this.dataCenterTable).not.toBeVisible({ timeout: TABLE_LOAD_TIMEOUT_MS });
    return dataCenterName;
  }

  async selectFirstRack(): Promise<string> {
    const rackTable = this.page.locator('table:visible').first();
    const firstRackRow = rackTable.locator('tbody tr.ant-table-row').first();
    await expect(firstRackRow).toBeVisible({ timeout: TABLE_LOAD_TIMEOUT_MS });
    const rackName = (await firstRackRow.locator('td').first().innerText()).trim();
    const rackButton = firstRackRow.getByRole('button', {
      name: rackName,
      exact: true,
    });
    await expect(rackButton).toBeVisible();
    await rackButton.click();
    await expect(this.equipmentExpandButtons.first()).toBeVisible({
      timeout: TABLE_LOAD_TIMEOUT_MS,
    });
    return rackName;
  }

  async expandFirstEquipment(): Promise<void> {
    const expandButton = this.equipmentExpandButtons.first();
    await expect(expandButton).toBeVisible();
    await expandButton.click();
    await expect(this.page.getByRole('button', {
      name: 'Collapse row',
      exact: true,
    }).first()).toBeVisible();
  }
}
