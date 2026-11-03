import {
  expect,
  type BrowserContext,
  type Locator,
  type Page,
} from '@playwright/test';

import {
  clickMenuItem,
  openMenuGroup,
} from '../../../common/utils/actions';
import { findTableRow, openRowAction, optionalRow } from '../ui/table';
import { clickListCreate, selectDropdownOption, submitCreateForm } from '../ui/form';

export const THRESHOLD_ALARM_SETTINGS = {
  severity: 'Warning',
  thresholdAbove: '80',
  thresholdBelow: '100',
  durationMinutes: 1,
} as const;

export type ThresholdAlarmCreateResult = {
  name: string;
  created: boolean;
};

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

  async openThresholdAlarm(): Promise<void> {
    await openMenuGroup(this.page, '관리');
    await clickMenuItem(this.page, '임계치 알람');
    await expect(this.page.getByRole('button', { name: /생성|Create/i }).first())
      .toBeVisible({ timeout: 20_000 });
  }

  async createThresholdAlarm(name: string): Promise<ThresholdAlarmCreateResult> {
    await this.openThresholdAlarm();
    await clickListCreate(this.page);
    const surface = await this.thresholdAlarmFormSurface();
    const nameInput = surface.getByRole('textbox', { name: /이름을 입력해 주세요/ }).first();
    await expect(nameInput).toBeVisible({ timeout: 20_000 });
    await nameInput.fill(name);

    const severityItem = surface.locator('.ant-form-item, .form-item')
      .filter({ hasText: /심각도|등급|레벨|Severity/i })
      .first();
    const severity = await severityItem.isVisible().catch(() => false)
      ? severityItem.locator('.ant-select').first()
      : surface.locator('.ant-select').first();
    await selectDropdownOption(severity, /Warning|경고/i);

    const settings = THRESHOLD_ALARM_SETTINGS;
    await this.fillSpinbutton(surface, /임계치 이상/, settings.thresholdAbove);
    await this.fillSpinbutton(surface, /임계치 이하/, settings.thresholdBelow);
    await this.fillSpinbutton(surface, /지속 시간/, String(settings.durationMinutes));

    try {
      await submitCreateForm(
        this.page,
        surface,
        (url, method) => method === 'POST' && /alarm|threshold|alert|metric/i.test(url),
        `임계치 알람 ${name} 생성`,
      );
    } catch (error) {
      const existingName = await this.reuseDuplicateThresholdAlarm(true);
      if (existingName) return { name: existingName, created: false };
      if (!await this.page.getByText(name, { exact: true }).first().isVisible().catch(() => false)) {
        throw error;
      }
    }

    const reused = await this.reuseDuplicateThresholdAlarm(false);
    if (reused) return { name: reused, created: false };

    await expect(this.page.getByText(name, { exact: true }).first())
      .toBeVisible({ timeout: 30_000 });
    return { name, created: true };
  }

  async deleteThresholdAlarm(name: string): Promise<boolean> {
    await this.openThresholdAlarm();
    const row = await optionalRow(this.page, name);
    if (!row) return false;
    await openRowAction(this.page, row, /^(삭제|Delete)$/i);
    const modal = this.page.locator('.ant-modal:visible').last();
    await expect(modal, `임계치 알람 ${name} 삭제 확인`).toBeVisible({ timeout: 10_000 });
    const acknowledgement = modal.locator('.ant-checkbox-wrapper, label')
      .filter({ hasText: /확인했습니다\.?|동의/ })
      .first();
    if (await acknowledgement.isVisible().catch(() => false)) {
      const input = acknowledgement.locator('input[type="checkbox"]').first();
      if (!await input.isChecked().catch(() => false)) await acknowledgement.click();
    }
    await modal.getByRole('button', { name: /^(삭제|Delete|확인|OK)$/i }).last().click();
    await expect(modal).toBeHidden({ timeout: 30_000 });
    await this.openThresholdAlarm();
    await expect(
      this.page.locator('tbody tr').filter({ hasText: name }),
      `임계치 알람 ${name}이 목록에서 사라져야 합니다.`,
    ).toHaveCount(0, { timeout: 60_000 });
    return true;
  }

  async ensureCloudViewPanel(): Promise<void> {
    const moveToAlarmCenter = await this.visibleCloudViewMoveButton();
    if (await moveToAlarmCenter.isVisible().catch(() => false)) return;

    const headerButton = this.page.getByRole('button', { name: /Cloud\s*View/i }).first();
    await expect(headerButton, 'Cloud View 버튼을 찾지 못했습니다.').toBeVisible({
      timeout: 20_000,
    });
    await headerButton.click();
    await expect(await this.visibleCloudViewMoveButton(), 'Cloud View 패널의 알림 센터 이동 버튼이 보이지 않습니다.')
      .toBeVisible({ timeout: 20_000 });
  }

  async openAlarmCenterFromCloudView(context: BrowserContext): Promise<Page> {
    await this.ensureCloudViewPanel();
    const moveToAlarmCenter = await this.visibleCloudViewMoveButton();
    await expect(moveToAlarmCenter, '알림 센터 이동 버튼을 찾지 못했습니다.').toBeVisible({ timeout: 15_000 });
    const popupPromise = context.waitForEvent('page', { timeout: 8_000 }).catch(() => undefined);
    await moveToAlarmCenter.click();
    const alarmCenterPage = await popupPromise ?? this.page;
    const search = this.alarmCenterSearchInput(alarmCenterPage);
    await expect(search, '알림 센터 검색창이 보이지 않습니다.').toBeVisible({ timeout: 20_000 });
    return alarmCenterPage;
  }

  async closeCloudViewPanel(target: Page = this.page): Promise<void> {
    const moveButton = target.getByRole('button', { name: /알림 센터 이동|알람 센터 이동/ }).first();
    if (!await moveButton.isVisible().catch(() => false)) return;

    const header = target.locator('div')
      .filter({ visible: true })
      .filter({ has: target.getByText('Cloud View', { exact: true }) })
      .filter({ has: moveButton })
      .last();
    const namedClose = header.getByRole('button', { name: /close|닫기|Close/i }).first();
    if (await namedClose.isVisible().catch(() => false)) {
      await namedClose.click();
    } else {
      const closeIcon = header.locator('button').filter({ hasText: /close|닫기|×/i }).first();
      if (await closeIcon.isVisible().catch(() => false)) {
        await closeIcon.click();
      } else {
        await header.locator('button').first().click();
      }
    }
    await expect(moveButton, 'Cloud View 패널이 닫히지 않았습니다.').toBeHidden({ timeout: 10_000 });
  }

  async searchAlarmCenterByPolicy(alarmCenterPage: Page, policyName: string): Promise<void> {
    const search = this.alarmCenterSearchInput(alarmCenterPage);
    await expect(search).toBeVisible({ timeout: 15_000 });
    await search.click();

    const fieldMenu = this.alarmCenterSearchFieldMenu(alarmCenterPage);
    await expect(fieldMenu, '알람 정책 검색 항목 목록이 열리지 않았습니다.')
      .toBeVisible({ timeout: 10_000 });
    const policyOption = fieldMenu.getByText('알람 정책', { exact: true }).first();
    await expect(policyOption, '검색 항목에서 알람 정책을 찾지 못했습니다.')
      .toBeVisible({ timeout: 10_000 });
    await policyOption.click();

    const valueInput = await this.visibleAlarmCenterSearchInput(alarmCenterPage);
    await valueInput.fill(policyName);
    await valueInput.press('Enter');
    await expect(
      alarmCenterPage.getByText(policyName, { exact: true }).first(),
      `알림 센터에서 알람 정책 "${policyName}" 검색 결과가 없습니다.`,
    ).toBeVisible({ timeout: 20_000 });
  }

  private async visibleCloudViewMoveButton(): Promise<Locator> {
    const byRole = this.page.getByRole('button', { name: /알림 센터 이동|알람 센터 이동/ }).first();
    if (await byRole.isVisible().catch(() => false)) return byRole;
    return this.page.getByText(/알림 센터 이동|알람 센터 이동/).filter({ visible: true }).first();
  }

  private alarmCenterSearchFieldMenu(page: Page): Locator {
    return page.locator('div')
      .filter({ visible: true })
      .filter({ has: page.getByText('알람 구분', { exact: true }) })
      .filter({ has: page.getByText('내용', { exact: true }) })
      .filter({ hasNot: page.getByText('발생 일시', { exact: true }) })
      .last();
  }

  private alarmCenterSearchInput(page: Page): Locator {
    return page.getByPlaceholder(/검색할 항목을 먼저 선택|검색|조회할 수 있는/).first();
  }

  private async visibleAlarmCenterSearchInput(page: Page): Promise<Locator> {
    const placeholder = this.alarmCenterSearchInput(page);
    if (await placeholder.isVisible().catch(() => false)) return placeholder;
    const textbox = page.getByRole('textbox').filter({ visible: true }).last();
    await expect(textbox, '알림 센터 검색 입력창을 찾지 못했습니다.').toBeVisible({ timeout: 10_000 });
    return textbox;
  }

  private duplicatePolicyDialog(): Locator {
    return this.page.locator('.ant-modal:visible, [role="dialog"]')
      .filter({ hasText: /임계치 정책 중복|동일한 대상|이미 있습니다/ })
      .last();
  }

  private async reuseDuplicateThresholdAlarm(waitForDialog: boolean): Promise<string | undefined> {
    const dialog = this.duplicatePolicyDialog();
    if (waitForDialog) {
      await dialog.waitFor({ state: 'visible', timeout: 8_000 }).catch(() => undefined);
    }
    if (!await dialog.isVisible().catch(() => false)) return undefined;

    await dialog.getByRole('button', { name: '확인', exact: true }).click();
    await expect(dialog).toBeHidden({ timeout: 10_000 });
    return this.findExistingThresholdAlarmByPolicy();
  }

  private async findExistingThresholdAlarmByPolicy(): Promise<string> {
    await this.openThresholdAlarm();
    const settings = THRESHOLD_ALARM_SETTINGS;
    const row = this.page.locator('tbody tr')
      .filter({ hasText: /CPU/i })
      .filter({ hasText: new RegExp(`${settings.thresholdAbove}%\\s*~\\s*${settings.thresholdBelow}%`) })
      .first();
    await expect(
      row,
      `동일한 임계치 정책(CPU/${settings.thresholdAbove}%~${settings.thresholdBelow}%)의 기존 알람을 목록에서 찾지 못했습니다.`,
    ).toBeVisible({ timeout: 20_000 });

    const nameLink = row.getByRole('link').first();
    const name = (
      await nameLink.isVisible().catch(() => false)
        ? await nameLink.innerText()
        : await row.locator('td').nth(1).innerText()
    ).trim();
    if (!name) {
      throw new Error('기존 임계치 알람 이름을 읽지 못했습니다.');
    }
    return name;
  }

  private async thresholdAlarmFormSurface(): Promise<Locator> {
    const dialog = this.page.getByRole('dialog').filter({ visible: true }).last();
    if (await dialog.isVisible().catch(() => false)) return dialog;
    const modal = this.page.locator('.ant-modal:visible').last();
    if (await modal.isVisible().catch(() => false)) return modal;
    return this.page.locator('body');
  }

  private async fillSpinbutton(
    surface: Locator,
    name: RegExp,
    value: string,
  ): Promise<void> {
    const named = surface.getByRole('spinbutton', { name }).first();
    const input = await named.isVisible().catch(() => false)
      ? named
      : surface.getByPlaceholder(name).first();
    await expect(input).toBeVisible({ timeout: 15_000 });
    await input.fill(value);
    await expect(input).toHaveValue(value);
  }
}
