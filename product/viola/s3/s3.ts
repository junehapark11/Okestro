import {
  expect,
  type Locator,
  type Page,
} from '@playwright/test';

import {
  noteCreatedYaml,
} from '../../../common/logging/test-log';
import {
  UI_TIMEOUT,
} from '../../../common/utils/actions';

import {
  fillYamlEditor,
} from '../viola-common/utils';

import {
  getYamlVar,
  loadYamlText,
} from '../viola-common/yaml/yaml';

const serviceNodePorts = new Map<string, string>();
let savedPodNodeName: string | undefined;
const podIps = new Map<string, string>();
let savedNodeInstanceAddress: string | undefined;
let savedIngressHost: string | undefined;

type NodePortKey = 'NODE_PORT_1' | 'NODE_PORT_2' | 'NODE_PORT_3';

const NODE_PORT_KEYS: NodePortKey[] = [
  'NODE_PORT_1',
  'NODE_PORT_2',
  'NODE_PORT_3',
];

const PORT_VALIDATE_TIMEOUT = 10_000;
const PORT_ALLOCATED_PATTERN = /already allocated|port is already|provided port is already allocated/i;
const YAML_CREATABLE_PATTERN = /The requested YAML can be created|생성할 수 있습니다/;

let nodePorts: Record<NodePortKey, string> | undefined;
/*
 * NODE_PORT_1/2/3 +3 재시도는 시나리오 전체에서 1회만 허용합니다.
 * 서비스 생성 함수를 여러 번 호출해도 포트가 반복해서 올라가지 않습니다.
 */
let nodePortBumpUsed = false;

function tableByHeader(
  page: Page,
  header: string,
) {
  return page
    .locator('.ant-table')
    .filter({
      has: page.locator('thead th').filter({
        hasText: header,
      }),
    })
    .first();
}

function serviceAddressTable(
  page: Page,
) {
  return tableByHeader(page, '노드 포트');
}

async function columnIndexByHeader(
  table: Locator,
  header: string,
  options?: {
    exact?: boolean;
  },
) {
  const headers = table.locator('thead th');
  const count = await headers.count();

  for (let index = 0; index < count; index += 1) {
    const text = (await headers.nth(index).innerText())
      .replace(/\s+/g, ' ')
      .trim();

    if (options?.exact ? text === header : text.includes(header)) {
      return index;
    }
  }

  throw new Error(
    `테이블에서 "${header}" 컬럼을 찾지 못했습니다`,
  );
}

/* 서비스 상세의 서비스 주소 테이블에서 NodePort를 읽어 서비스 이름 키로 저장합니다. */
export async function saveServiceNodePort(
  page: Page,
  serviceName: string,
) {
  const table = serviceAddressTable(page);

  await expect(
    table,
    '서비스 주소 테이블이 보이지 않습니다',
  ).toBeVisible({
    timeout: UI_TIMEOUT,
  });

  const columnIndex = await columnIndexByHeader(table, '노드 포트');
  const cell = table
    .locator('tbody tr.ant-table-row')
    .first()
    .locator('td')
    .nth(columnIndex);

  await expect(
    cell,
    `"${serviceName}" 서비스의 노드 포트 셀이 보이지 않습니다`,
  ).toBeVisible({
    timeout: UI_TIMEOUT,
  });

  const nodePort = (await cell.innerText()).trim();

  expect(
    nodePort,
    `"${serviceName}" 서비스의 노드 포트 값이 숫자가 아닙니다: "${nodePort}"`,
  ).toMatch(/^\d+$/);

  serviceNodePorts.set(serviceName, nodePort);
  console.log(`  [S3] ${serviceName} NodePort: ${nodePort}`);
  console.log(
    `  [S3] saved NodePorts: ${JSON.stringify(Object.fromEntries(serviceNodePorts))}`,
  );
  return nodePort;
}

/* 이전에 saveServiceNodePort로 저장한 NodePort를 반환합니다. */
export function getServiceNodePort(
  serviceName: string,
) {
  const nodePort = serviceNodePorts.get(serviceName);

  if (!nodePort) {
    throw new Error(
      `"${serviceName}" 서비스의 NodePort 중복 등의 이유로 Service의 NodePort 확인 불가`,
    );
  }

  return nodePort;
}

/* 파드 목록 테이블의 노드 컬럼을 읽어 저장합니다. */
export async function savePodNode(
  page: Page,
) {
  const table = tableByHeader(page, '노드');

  await expect(
    table,
    '파드 목록 테이블이 보이지 않습니다',
  ).toBeVisible({
    timeout: UI_TIMEOUT,
  });

  const columnIndex = await columnIndexByHeader(table, '노드', {
    exact: true,
  });
  const cell = table
    .locator('tbody tr.ant-table-row')
    .first()
    .locator('td')
    .nth(columnIndex);

  await expect(
    cell,
    '파드 목록의 노드 셀이 보이지 않습니다',
  ).toBeVisible({
    timeout: UI_TIMEOUT,
  });

  const nodeName = (await cell.innerText()).trim();

  expect(
    nodeName,
    `파드 노드 값이 비어 있습니다: "${nodeName}"`,
  ).not.toBe('');

  savedPodNodeName = nodeName;
  console.log(`\n  [S3] Pod Node: ${nodeName}`);
  return nodeName;
}

/* 이전에 savePodNode로 저장한 노드 이름을 반환합니다. */
export function getPodNode() {
  if (!savedPodNodeName) {
    throw new Error(
      '파드 노드가 Running 되지 않거나 ImagePullBackOff 상태로 인한 Pod Node 확인 불가',
    );
  }

  return savedPodNodeName;
}

/* 파드 상세 사이드바의 파드 IP를 읽어 파드 이름 키로 저장합니다. */
export async function savePodIp(
  page: Page,
  podName: string,
) {
  const item = page
    .locator('li.ant-list-item')
    .filter({
      has: page.locator('.key-area', {
        hasText: '파드 IP',
      }),
    })
    .first();

  await expect(
    item,
    '파드 상세에서 파드 IP 항목이 보이지 않습니다',
  ).toBeAttached({
    timeout: UI_TIMEOUT,
  });
  await item.scrollIntoViewIfNeeded();

  const value = item.locator('.value-area .text').first();

  await expect(
    value,
    '파드 상세의 파드 IP 값이 보이지 않습니다',
  ).toBeVisible({
    timeout: UI_TIMEOUT,
  });

  const podIp = (await value.innerText()).trim();

  expect(
    podIp,
    `파드 IP 값이 IP 형식이 아닙니다: "${podIp}"`,
  ).toMatch(/^\d{1,3}(?:\.\d{1,3}){3}$/);

  podIps.set(podName, podIp);
  console.log(`  [S3] ${podName} Pod IP: ${podIp}`);

  const savedLines = [...podIps.entries()]
    .map(([name, ip]) => `  - ${name} : ${ip}`)
    .join('\n');
  console.log(`  [S3] saved Pod IPs\n${savedLines}`);
  return podIp;
}

/* 이전에 savePodIp로 저장한 포드 IP를 반환합니다. */
export function getPodIp(
  podName: string,
) {
  const podIp = podIps.get(podName);

  if (!podIp) {
    throw new Error(
      `"${podName}" 파드가 Running 상태가 아니므로 Pod IP 확인 불가`,
    );
  }

  return podIp;
}

function stripPort(
  address: string,
) {
  const colon = address.lastIndexOf(':');

  if (colon <= 0) {
    return address;
  }

  return address.slice(0, colon);
}

/* 노드 목록의 인스턴스 주소에서 포트를 제외하고 저장합니다. */
export async function saveNodeInstanceAddress(
  page: Page,
) {
  const table = tableByHeader(page, '인스턴스 주소');

  await expect(
    table,
    '노드 목록 테이블이 보이지 않습니다',
  ).toBeVisible({
    timeout: UI_TIMEOUT,
  });

  const columnIndex = await columnIndexByHeader(table, '인스턴스 주소');
  const cell = table
    .locator('tbody tr.ant-table-row')
    .first()
    .locator('td')
    .nth(columnIndex);

  await expect(
    cell,
    '노드 목록의 인스턴스 주소 셀이 보이지 않습니다',
  ).toBeVisible({
    timeout: UI_TIMEOUT,
  });

  const rawAddress = (await cell.innerText()).trim();

  expect(
    rawAddress,
    `인스턴스 주소 값이 비어 있습니다: "${rawAddress}"`,
  ).not.toBe('');

  const instanceAddress = stripPort(rawAddress);

  savedNodeInstanceAddress = instanceAddress;
  console.log(`  [S3] Node Instance Address: ${instanceAddress}`);
  return instanceAddress;
}

/* 이전에 saveNodeInstanceAddress로 저장한 인스턴스 주소(포트 제외)를 반환합니다. */
export function getNodeInstanceAddress() {
  if (!savedNodeInstanceAddress) {
    throw new Error(
      '노드 인스턴스 주소가 저장되어 있지 않습니다. 노드 목록에서 saveNodeInstanceAddress를 먼저 호출하세요',
    );
  }

  return savedNodeInstanceAddress;
}

function ingressAddressTable(
  page: Page,
) {
  return page
    .locator('.ant-table')
    .filter({
      has: page.locator('thead th').filter({
        hasText: '호스트',
      }),
    })
    .filter({
      has: page.locator('thead th').filter({
        hasText: '시크릿',
      }),
    })
    .first();
}

/* 인그레스 상세의 서비스 주소 테이블에서 호스트를 읽어 저장합니다. */
export async function saveIngressHost(
  page: Page,
) {
  const table = ingressAddressTable(page);

  await expect(
    table,
    '인그레스 서비스 주소 테이블이 보이지 않습니다',
  ).toBeVisible({
    timeout: UI_TIMEOUT,
  });

  const columnIndex = await columnIndexByHeader(table, '호스트', {
    exact: true,
  });
  const cell = table
    .locator('tbody tr.ant-table-row')
    .first()
    .locator('td')
    .nth(columnIndex);

  await expect(
    cell,
    '인그레스 서비스 주소의 호스트 셀이 보이지 않습니다',
  ).toBeVisible({
    timeout: UI_TIMEOUT,
  });

  const host = (await cell.innerText()).trim();

  expect(
    host,
    `인그레스 호스트 값이 비어 있습니다: "${host}"`,
  ).not.toBe('');

  savedIngressHost = host;
  console.log(`  [S3] Ingress Host: ${host}`);
  return host;
}

/* 이전에 saveIngressHost로 저장한 호스트를 반환합니다. */
export function getIngressHost() {
  if (!savedIngressHost) {
    throw new Error(
      'Ingress 생성 실패 등으로 Ingress Host 확인 불가',
    );
  }

  return savedIngressHost;
}

function ensureNodePorts() {
  if (!nodePorts) {
    nodePorts = {
      NODE_PORT_1: getYamlVar('s03', 'NODE_PORT_1'),
      NODE_PORT_2: getYamlVar('s03', 'NODE_PORT_2'),
      NODE_PORT_3: getYamlVar('s03', 'NODE_PORT_3'),
    };
  }

  return nodePorts;
}

function bumpNodePortsBy3() {
  const ports = ensureNodePorts();

  for (const key of NODE_PORT_KEYS) {
    ports[key] = String(Number(ports[key]) + 3);
  }

  console.log(
    `  [S3] NodePort 충돌로 포트를 +3 합니다: ${ports.NODE_PORT_1}, ${ports.NODE_PORT_2}, ${ports.NODE_PORT_3}`,
  );
}

async function waitYamlValidationResult(
  page: Page,
) {
  const deadline = Date.now() + PORT_VALIDATE_TIMEOUT;

  while (Date.now() < deadline) {
    const alertText = (
      await page
        .locator('.ant-alert, .ant-alert-message, [role="alert"]')
        .allInnerTexts()
        .catch(() => [])
    ).join('\n');
    const bodyText = await page.locator('body').innerText().catch(() => '');
    const text = `${alertText}\n${bodyText}`;

    if (YAML_CREATABLE_PATTERN.test(text)) {
      return 'creatable' as const;
    }

    if (PORT_ALLOCATED_PATTERN.test(text)) {
      return 'allocated' as const;
    }

    await page.waitForTimeout(300);
  }

  /*
   * 10초 안에 성공/충돌 문구가 없으면 포트 충돌로 보고 재시도합니다.
   */
  return 'timeout' as const;
}

async function cancelServiceCreateForm(
  page: Page,
) {
  const cancel = page
    .locator('.footer-group')
    .getByRole('button', {
      name: '취소',
      exact: true,
    });

  if (await cancel.isVisible().catch(() => false)) {
    await cancel.click();
  }
}

async function openServiceYamlCreateForm(
  page: Page,
) {
  const listCreate = page
    .getByRole('button', {
      name: /생성/,
    })
    .filter({
      hasText: '생성',
    })
    .first();

  await expect(listCreate).toBeVisible({
    timeout: UI_TIMEOUT,
  });
  await listCreate.click();

  const advancedMode = page
    .getByText('고급 모드', {
      exact: true,
    })
    .first();

  await expect(advancedMode).toBeVisible({
    timeout: UI_TIMEOUT,
  });
  await advancedMode.click();
  await expect(page.locator('.monaco-editor').first()).toBeVisible({
    timeout: UI_TIMEOUT,
  });
}

async function confirmServiceCreate(
  page: Page,
) {
  const footerCreate = page
    .locator('.footer-group')
    .getByRole('button', {
      name: '생성',
      exact: true,
    });

  await expect(footerCreate).toBeEnabled({
    timeout: UI_TIMEOUT,
  });
  await footerCreate.click();

  const confirmDialog = page
    .getByRole('dialog')
    .filter({
      hasText: '알림',
    })
    .last();

  await expect(confirmDialog).toBeVisible({
    timeout: UI_TIMEOUT,
  });
  await confirmDialog.getByRole('button', {
    name: '확인',
    exact: true,
  }).click();
  await expect(confirmDialog).toBeHidden({
    timeout: UI_TIMEOUT,
  });
}

/*
 * Service 목록에서 YAML로 NodePort 서비스를 만듭니다.
 * YAML 유효성 검사에서 포트 충돌이면 NODE_PORT_1/2/3을 +3 하고 재시도합니다.
 * +3는 시나리오 전체에서 1회만 적용하며, 이후 서비스(039 등)는 그 포트를 그대로 씁니다.
 * 이미 +3 했는데도 충돌이면 예외를 던져 runStep soft fail로 남깁니다.
 */
export async function createServiceFromYamlWithPortRetry(
  page: Page,
  file: string,
) {
  const ports = ensureNodePorts();

  for (;;) {
    await openServiceYamlCreateForm(page);

    const validate = page.getByRole('button', {
      name: 'YAML 유효성 검사',
      exact: true,
    });

    const yaml = loadYamlText(file, ports);
    await fillYamlEditor(page, yaml);
    await expect(validate).toBeVisible({
      timeout: UI_TIMEOUT,
    });
    await validate.click();

    const result = await waitYamlValidationResult(page);

    if (result === 'creatable') {
      await confirmServiceCreate(page);
      noteCreatedYaml(yaml);
      return;
    }

    await cancelServiceCreateForm(page);

    /*
     * already allocated 또는 10초 타임아웃이면 포트 충돌로 봅니다.
     * 시나리오에서 아직 +3 한 적이 없을 때만 올리고 재시도합니다.
     */
    if (!nodePortBumpUsed) {
      bumpNodePortsBy3();
      nodePortBumpUsed = true;
      continue;
    }

    const message = '재시도 1회 이후에도 NodePort 중복으로 인한 실패';
    process.stdout.write(`${message}\n`);
    throw new Error(message);
  }
}
