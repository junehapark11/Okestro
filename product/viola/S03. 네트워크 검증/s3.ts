import {
  expect,
  type Locator,
  type Page,
} from '@playwright/test';

import {
  UI_TIMEOUT,
} from '../../../common/utils/actions';

const serviceNodePorts = new Map<string, string>();
let savedPodNodeName: string | undefined;
const podIps = new Map<string, string>();
let savedNodeInstanceAddress: string | undefined;
let savedIngressHost: string | undefined;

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
  console.log(`[Service] ${serviceName} NodePort: ${nodePort}`);
  console.log(
    `[Service] saved NodePorts: ${JSON.stringify(Object.fromEntries(serviceNodePorts))}`,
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
      `"${serviceName}" 서비스의 NodePort가 저장되어 있지 않습니다. 서비스 상세에서 saveServiceNodePort를 먼저 호출하세요`,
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
  console.log(`[S3] Pod Node: ${nodeName}`);
  return nodeName;
}

/* 이전에 savePodNode로 저장한 노드 이름을 반환합니다. */
export function getPodNode() {
  if (!savedPodNodeName) {
    throw new Error(
      '파드 노드가 저장되어 있지 않습니다. 파드 목록에서 savePodNode를 먼저 호출하세요',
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
  console.log(`[S3] ${podName} Pod IP: ${podIp}`);
  console.log(`[S3] saved Pod IPs: ${JSON.stringify(Object.fromEntries(podIps))}`);
  return podIp;
}

/* 이전에 savePodIp로 저장한 포드 IP를 반환합니다. */
export function getPodIp(
  podName: string,
) {
  const podIp = podIps.get(podName);

  if (!podIp) {
    throw new Error(
      `"${podName}" 파드의 IP가 저장되어 있지 않습니다. 파드 상세에서 savePodIp를 먼저 호출하세요`,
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
  console.log(`[S3] Node Instance Address: ${instanceAddress}`);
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
  console.log(`[S3] Ingress Host: ${host}`);
  return host;
}

/* 이전에 saveIngressHost로 저장한 호스트를 반환합니다. */
export function getIngressHost() {
  if (!savedIngressHost) {
    throw new Error(
      '인그레스 호스트가 저장되어 있지 않습니다. 인그레스 상세에서 saveIngressHost를 먼저 호출하세요',
    );
  }

  return savedIngressHost;
}
