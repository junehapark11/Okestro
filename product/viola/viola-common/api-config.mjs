import {
  stdout,
} from 'node:process';

import {
  chromium,
} from '@playwright/test';

import {
  BACK,
  QUIT,
  select,
} from '../../../common/utils/menu.mjs';
import {
  color,
  envPromptQuestion,
  line,
  printEnvPromptGuide,
  printEnvPromptItem,
} from '../../../common/utils/ui.mjs';

const LOGIN_TIMEOUT = 30_000;
const API_TIMEOUT = 30_000;
const VIOLA_API_ENV_TOTAL = 5;
let violaEnvTotal = VIOLA_API_ENV_TOTAL;
const HARBOR_IMAGE_SUFFIX = '/library/nginx-golden:v1.2';
const HARBOR_LIST_PATH = '/v1/viola/admin/v1/k8s/image-registry';
const NAMESPACE_PATH = '/v1/viola/admin/v1/k8s/namespaces';
const STORAGE_CLASS_PATH = '/v1/viola/admin/v1/k8s/multi-cluster/storage-class';
const MANUAL_HARBOR_LABEL = '직접 설정';
const CREATE_NAMESPACE_LABEL = '새로 생성';
const SELECT_NAMESPACE_LABEL = '기존 목록에서 선택';
const KEEP_NAMESPACE = Symbol('keep-namespace');
const KEEP_CURRENT = Symbol('keep-current');

function sleep(ms) {
  return new Promise(done => {
    setTimeout(done, ms);
  });
}

function asRecord(value) {
  return value !== null && typeof value === 'object' && !Array.isArray(value)
    ? value
    : undefined;
}

function asList(payload) {
  const data = asRecord(payload)?.data ?? payload;

  if (Array.isArray(data)) return data;
  if (Array.isArray(data?.list)) return data.list;
  if (Array.isArray(data?.content)) return data.content;
  if (Array.isArray(data?.data)) return data.data;
  if (Array.isArray(data?.items)) return data.items;
  if (asRecord(data)) return [data];

  return [];
}

function textValue(value) {
  return typeof value === 'string' && value.trim() !== ''
    ? value.trim()
    : '';
}

function field(record, keys) {
  for (const key of keys) {
    const value = textValue(record?.[key]);
    if (value) return value;
  }

  return '';
}

function uniqueById(resources) {
  const seen = new Set();

  return resources.filter(resource => {
    if (!resource?.id || seen.has(resource.id)) return false;
    seen.add(resource.id);
    return true;
  });
}

function headerValue(value) {
  return /[^\u0000-\u00ff]/.test(value)
    ? encodeURIComponent(value)
    : value;
}

function harborHost(value) {
  const trimmed = textValue(value).replace(/\/+$/, '');
  if (!trimmed) return '';

  if (/^https?:\/\//i.test(trimmed)) {
    try {
      return new URL(trimmed).host;
    } catch {
      return '';
    }
  }

  const host = trimmed.split('/')[0];
  return /^[a-z0-9-]+(\.[a-z0-9-]+)+(:\d+)?$/i.test(host) ? host : '';
}

function harborImage(value) {
  const host = harborHost(value);
  if (!host) return '';
  if (host.toLowerCase().endsWith(HARBOR_IMAGE_SUFFIX)) return host;
  return `${host}${HARBOR_IMAGE_SUFFIX}`;
}

function manualHarborImage(value) {
  const withoutScheme = textValue(value)
    .replace(/\/+$/, '')
    .replace(/^https?:\/\//i, '');

  if (!withoutScheme) return '';
  if (withoutScheme.toLowerCase().endsWith(HARBOR_IMAGE_SUFFIX)) {
    return withoutScheme;
  }

  return `${withoutScheme}${HARBOR_IMAGE_SUFFIX}`;
}

function harborAddress(record) {
  return harborHost(field(record, [
    'imageRegistryHost',
    'realUrl',
    'url',
    'registryUrl',
    'harborUrl',
    'repositoryUrl',
    'repoUrl',
    'registryAddress',
    'repositoryAddress',
    'address',
    'endpoint',
    'externalUrl',
    'externalURL',
  ]));
}

function harborRecords(payload) {
  const listed = asList(payload)
    .map(item => asRecord(item))
    .filter(record => record && harborAddress(record));

  if (listed.length > 0) return listed;

  const data = asRecord(asRecord(payload)?.data) ?? asRecord(payload);
  if (!data) return [];

  return Object.values(data).flatMap(value => (
    Array.isArray(value)
      ? value
        .map(item => asRecord(item))
        .filter(record => record && harborAddress(record))
      : []
  ));
}

function nodeRoleText(record) {
  const raw = record?.role ?? record?.roles ?? record?.nodeRole;
  const values = (Array.isArray(raw) ? raw : [raw])
    .map(role => textValue(role))
    .filter(Boolean);

  return [...new Set(values)].join(', ');
}

function isWorkerNode(record) {
  const roles = [
    field(record, ['role', 'nodeRole']),
    ...[]
      .concat(record.roles ?? [])
      .map(role => textValue(role)),
  ].filter(Boolean).map(role => role.toLowerCase());

  if (roles.length === 0) return true;

  const controlPlane = roles.some(role => (
    role.includes('control-plane') || role === 'master'
  ));
  const worker = roles.some(role => role.includes('worker'));

  return !controlPlane || worker;
}

function belongsToProvider(record, providerId) {
  const owner = field(record, ['providerId', 'provider_id']);
  return owner === '' || owner === providerId;
}

function clusterStatusText(record) {
  const value = record?.clusterStatus;
  if (value === null || value === undefined || value === '') return '-';
  if (typeof value === 'object') return '-';

  const text = String(value).trim();
  return text || '-';
}

function isNamespaceName(value) {
  return value.length <= 63
    && /^[a-z0-9]([-a-z0-9]*[a-z0-9])?$/.test(value);
}

function printClusterTable(clusters) {
  const headers = ['#', 'CLUSTER_NAME', 'GPU_USED', 'STATUS', 'PROVIDER_ID'];
  const rows = clusters.map((cluster, index) => [
    String(index + 1),
    cluster.name,
    cluster.gpuUsed,
    cluster.status,
    cluster.id,
  ]);
  const widths = headers.map((header, column) => Math.max(
    header.length,
    ...rows.map(row => row[column].length),
  ));
  const format = cells => `   ${cells
    .map((cell, column) => String(cell).padEnd(widths[column]))
    .join('   ')}`;

  stdout.write(`\n   📊 총 ${clusters.length}개 클러스터\n\n`);
  stdout.write(`${format(headers)}\n`);
  stdout.write(`${format(widths.map(width => '─'.repeat(width)))}\n`);
  for (const row of rows) {
    stdout.write(`${format(row)}\n`);
  }
  stdout.write('\n');
}

class ViolaResourceClient {
  #request;

  #token;

  constructor(request, token) {
    this.#request = request;
    this.#token = token;
  }

  #headers(headers, json) {
    return {
      Accept: 'application/json, text/plain, */*',
      Authorization: `Bearer ${this.#token}`,
      ...(json ? { 'Content-Type': 'application/json' } : {}),
      ...headers,
    };
  }

  async #exchange(method, path, {
    headers = {},
    data,
    allowFailure = false,
  } = {}) {
    const requestOptions = {
      headers: this.#headers(headers, data !== undefined),
      timeout: API_TIMEOUT,
      ...(data === undefined ? {} : { data }),
    };
    const response = method === 'POST'
      ? await this.#request.post(path, requestOptions)
      : await this.#request.get(path, requestOptions);
    const body = await response.text();
    let payload;

    try {
      payload = body ? JSON.parse(body) : {};
    } catch {
      if (allowFailure) {
        return {
          ok: false,
          status: response.status(),
          message: `JSON 응답을 읽지 못했습니다 (HTTP ${response.status()})`,
        };
      }
      throw new Error(
        `[Viola 환경설정] JSON 응답을 읽지 못했습니다: ${method} ${path} (HTTP ${response.status()})`,
      );
    }

    const message = textValue(asRecord(payload)?.message);
    if (!response.ok() || asRecord(payload)?.success === false) {
      if (allowFailure) {
        return {
          ok: false,
          status: response.status(),
          message,
        };
      }
      throw new Error(
        `[Viola 환경설정] ${method} ${path} 요청 실패 (HTTP ${response.status()})${message ? `: ${message}` : ''}`,
      );
    }

    return {
      ok: true,
      payload,
    };
  }

  async #get(path, headers = {}, options = {}) {
    const result = await this.#exchange('GET', path, {
      headers,
      allowFailure: options.allowFailure,
    });
    return result.ok ? result.payload : undefined;
  }

  async #post(path, data, headers = {}, options = {}) {
    return this.#exchange('POST', path, {
      headers,
      data,
      allowFailure: options.allowFailure,
    });
  }

  providerHeaders(cluster) {
    return {
      'X-Provider-Id': cluster.id,
      'X-Provider-Name': headerValue(cluster.name),
    };
  }

  async listClusters() {
    const payload = await this.#get(
      '/v1/viola/admin/v2/k8s/management/clusters',
    );
    const clusters = uniqueById(
      asList(payload).map(item => {
        const record = asRecord(item);
        const name = field(record, ['clusterName', 'name']);
        const id = field(record, ['providerId', 'id', 'clusterId']);
        if (!record || !name || !id) return undefined;

        return {
          id,
          name,
          label: name,
          gpuUsed: record.isGpuUsed === true ? 'true' : 'false',
          status: clusterStatusText(record),
        };
      }).filter(Boolean),
    );

    if (clusters.length === 0) {
      throw new Error(
        '[Viola 환경설정] 조회된 클러스터가 없습니다.',
      );
    }

    return clusters;
  }

  async listNamespaces(cluster) {
    const payload = await this.#get(
      '/v1/viola/admin/v1/k8s/multi-cluster/namespaces',
      this.providerHeaders(cluster),
    );
    const namespaces = uniqueById(
      asList(payload)
        .map(item => {
          const record = asRecord(item);
          if (!record || !belongsToProvider(record, cluster.id)) return undefined;

          const name = field(record, ['name', 'namespace'])
            || field(asRecord(record.metadata), ['name']);
          if (!name) return undefined;

          return {
            id: name,
            name,
            label: name,
          };
        })
        .filter(Boolean),
    );

    return namespaces.sort((a, b) => a.name.localeCompare(b.name));
  }

  async createNamespace(cluster, name, userId) {
    const headers = this.providerHeaders(cluster);
    const created = await this.#post(
      NAMESPACE_PATH,
      {
        value: {
          apiVersion: 'v1',
          kind: 'Namespace',
          metadata: {
            name,
            labels: {
              userId,
              'istio-injection': 'disabled',
            },
          },
        },
      },
      headers,
      { allowFailure: true },
    );
    const confirmed = await this.#confirmNamespace(cluster, name);

    if (!confirmed) {
      throw new Error(
        `[Viola 환경설정] 네임스페이스 "${name}" 생성에 실패했습니다.${created.message ? `: ${created.message}` : ''}`,
      );
    }

    return {
      id: name,
      name,
    };
  }

  async #confirmNamespace(cluster, name) {
    const path = `${NAMESPACE_PATH}/${encodeURIComponent(name)}`;

    for (let attempt = 0; attempt < 5; attempt += 1) {
      const payload = await this.#get(
        path,
        this.providerHeaders(cluster),
        { allowFailure: true },
      );
      if (payload) return payload;
      if (attempt < 4) await sleep(400);
    }

    return undefined;
  }

  async listHarbors(cluster) {
    const result = await this.#exchange('GET', HARBOR_LIST_PATH, {
      headers: this.providerHeaders(cluster),
      allowFailure: true,
    });
    if (!result.ok) return null;

    const harbors = uniqueById(
      harborRecords(result.payload)
        .filter(record => {
          const clusterName = field(record, ['clusterName', 'cluster']);
          return (
            (clusterName === '' || clusterName === cluster.name)
            && belongsToProvider(record, cluster.id)
          );
        })
        .map(record => {
          const address = harborAddress(record);
          if (!address) return undefined;

          return {
            id: address,
            name: address,
            label: address,
          };
        })
        .filter(Boolean),
    );

    return harbors.sort((a, b) => a.name.localeCompare(b.name));
  }

  async listWorkerNodes(cluster) {
    const payload = await this.#get(
      '/v1/viola/admin/v1/k8s/multi-cluster/nodes',
      this.providerHeaders(cluster),
    );
    const nodes = asList(payload)
      .map(item => asRecord(item))
      .filter(record => (
        record
        && belongsToProvider(record, cluster.id)
        && isWorkerNode(record)
      ));
    const workers = uniqueById(
      nodes.map(record => {
        const name = field(record, ['name'])
          || field(asRecord(record.metadata), ['name']);
        if (!name) return undefined;

        const role = nodeRoleText(record);

        return {
          id: name,
          name,
          role,
          label: name,
        };
      }).filter(Boolean),
    );

    if (workers.length === 0) {
      throw new Error(
        `[Viola 환경설정] 클러스터 "${cluster.name}"에서 조회된 워커 노드가 없습니다.`,
      );
    }

    const sorted = workers.sort((a, b) => a.name.localeCompare(b.name));
    const nameWidth = sorted.reduce(
      (max, worker) => Math.max(max, worker.name.length),
      0,
    );

    return sorted.map(worker => ({
      ...worker,
      label: worker.role
        ? `${worker.name.padEnd(nameWidth)} |   ${worker.role}`
        : worker.name,
    }));
  }

  async listStorageClasses(cluster) {
    const payload = await this.#get(
      STORAGE_CLASS_PATH,
      this.providerHeaders(cluster),
    );
    const classes = asList(payload)
      .map(item => {
        const record = asRecord(item);
        if (!record) return undefined;

        const nested = asRecord(record.value)
          ?? asRecord(record.data)
          ?? record;
        const name = field(nested, ['name'])
          || field(asRecord(nested.metadata), ['name']);
        if (!name) return undefined;

        return {
          id: name,
          name,
          provisioner: field(nested, ['provisioner']) || '-',
          reclaimPolicy: field(nested, ['reclaimPolicy']) || '-',
          volumeBindingMode: field(nested, ['volumeBindingMode']) || '-',
        };
      })
      .filter(Boolean);

    const unique = uniqueById(classes);
    if (unique.length === 0) {
      return [];
    }

    return unique.sort((left, right) => {
      const score = item => {
        const provisioner = item.provisioner.toLowerCase();
        if (provisioner.includes('nfs.csi') || provisioner.includes('csi.nfs')) {
          return 300;
        }
        if (provisioner.includes('csi')) return 200;
        if (provisioner.includes('nfs')) return 100;
        return 0;
      };

      return score(right) - score(left) || left.name.localeCompare(right.name);
    });
  }
}

function storageClassTableRow(
  cells,
  widths,
) {
  return `     ${cells
    .map((cell, index) => String(cell).padEnd(widths[index]))
    .join('  ')}`;
}

function printStorageClassGetResult(
  storageClasses,
) {
  // # / Name / Provisioner / Reclaim / Binding
  const widths = [3, 31, 27, 7, 21];
  const headers = ['#', 'Name', 'Provisioner', 'Reclaim', 'Binding'];
  const separators = widths.map(width => '-'.repeat(width));

  stdout.write('\n');
  stdout.write(
    `     ${'total'.padEnd(20)} : ${storageClasses.length}\n`,
  );
  stdout.write('\n');
  stdout.write(`${storageClassTableRow(headers, widths)}\n`);
  stdout.write(`${storageClassTableRow(separators, widths)}\n`);

  storageClasses.forEach((item, index) => {
    stdout.write(`${storageClassTableRow([
      String(index + 1),
      item.name || '-',
      item.provisioner || '-',
      item.reclaimPolicy || '-',
      item.volumeBindingMode || '-',
    ], widths)}\n`);
  });

  stdout.write('\n');
}

async function selectStorageClass(
  input,
  storageClasses,
  {
    stepIndex,
    currentValue,
    displayEnvState,
    pending,
    changedKeys,
  },
) {
  const currentText = textValue(currentValue);
  const currentIndex = storageClasses.findIndex(item => (
    item.id === currentValue || item.name === currentValue
  ));
  const rangeLabel = storageClasses.length === 1
    ? '1'
    : `1-${storageClasses.length}`;

  const paint = () => {
    displayEnvState?.(pending, changedKeys);
    printEnvPromptGuide('VIOLA', {
      quitAction: '취소',
    });
    printEnvPromptItem({
      index: stepIndex,
      total: violaEnvTotal,
      key: 'STORAGE_CLASS_NAME',
      value: pending.STORAGE_CLASS_NAME
        ?? (currentIndex >= 0 ? storageClasses[currentIndex].name : currentValue)
        ?? '',
      showHint: false,
    });
    printStorageClassGetResult(storageClasses);
  };

  paint();

  while (true) {
    const answer = (
      await input.question(
        `  사용할 StorageClass 번호 선택 (${rangeLabel}) > `,
      )
    ).trim();
    const command = answer.toLowerCase();

    if (command === 'q') return QUIT;
    if (command === 'b') return BACK;

    if (answer === '') {
      if (currentIndex >= 0) {
        return storageClasses[currentIndex];
      }
      if (currentText) {
        return {
          id: currentText,
          name: currentText,
          kept: true,
        };
      }
    }

    const selected = Number(answer);
    if (
      answer !== ''
      && Number.isInteger(selected)
      && selected >= 1
      && selected <= storageClasses.length
    ) {
      return storageClasses[selected - 1];
    }

    stdout.write(
      `\n${color.red}❌ 목록 ${rangeLabel} 사이 번호를 입력해 주세요.${color.reset}\n`,
    );
    stdout.write(
      `${color.yellow}다시 입력해 주세요.${color.reset}\n`,
    );
    await sleep(3000);
    paint();
  }
}

async function findAccessToken(page) {
  const localStorageToken = await page.evaluate(() => (
    window.localStorage.getItem('BF_AT')
  )).catch(() => null);
  if (localStorageToken) return localStorageToken;

  const cookies = await page.context().cookies();
  return cookies.find(cookie => cookie.name === 'accessToken')?.value;
}

async function waitForAccessToken(page) {
  const deadline = Date.now() + LOGIN_TIMEOUT;

  while (Date.now() < deadline) {
    if (await findAccessToken(page)) return;
    await page.waitForTimeout(250);
  }

  throw new Error(
    '[Viola 환경설정] 로그인 후 BootFactory ACCESS_TOKEN을 찾지 못했습니다.',
  );
}

async function authenticate(page, {
  username,
  password,
  emailCode,
}) {
  const missing = [
    !username && 'USERNAME',
    !password && 'PASSWORD',
  ].filter(Boolean);

  if (missing.length > 0) {
    throw new Error(
      `.env 파일에 다음 값을 설정해 주세요: ${missing.join(', ')}`,
    );
  }

  try {
    await page.goto('/login', {
      waitUntil: 'domcontentloaded',
      timeout: LOGIN_TIMEOUT,
    });
  } catch (error) {
    if (new URL(page.url()).pathname.includes('/login')) throw error;
  }

  if (!new URL(page.url()).pathname.includes('/login')) return;

  const usernameInput = page.locator('input[name="username"]').first();
  const passwordInput = page.locator('input[name="password"]').first();
  await usernameInput.waitFor({
    state: 'visible',
    timeout: LOGIN_TIMEOUT,
  });
  await passwordInput.waitFor({
    state: 'visible',
    timeout: LOGIN_TIMEOUT,
  });
  await usernameInput.fill(username);
  await passwordInput.fill(password);
  await page
    .locator(
      'button[type="submit"], button:has-text("Login"), button:has-text("로그인")',
    )
    .first()
    .click();

  const otpInput = page
    .locator(
      'input[placeholder*="verification code"], input[placeholder*="인증"], input[placeholder*="otp"], input[placeholder*="OTP"]',
    )
    .first();

  await Promise.race([
    otpInput.waitFor({ state: 'visible', timeout: LOGIN_TIMEOUT }),
    waitForAccessToken(page),
    page.waitForURL(
      url => !url.pathname.includes('/login'),
      { timeout: LOGIN_TIMEOUT },
    ),
  ]).catch(() => {
    throw new Error(
      '[Viola 환경설정] BootFactory 로그인 결과를 확인하지 못했습니다.',
    );
  });

  if (await otpInput.isVisible().catch(() => false)) {
    if (!emailCode) {
      throw new Error(
        '이메일 인증이 필요합니다. .env 파일에 BF_EMAIL_CODE를 설정해 주세요.',
      );
    }
    await otpInput.fill(emailCode);
    await otpInput.press('Enter');
  }

  await waitForAccessToken(page);
}

async function selectResource(
  input,
  resources,
  {
    stepIndex,
    stepLabel,
    envKey,
    notice,
    currentValue,
    displayEnvState,
    pending,
    changedKeys,
    spacerAfterIndexes,
    indent,
  },
) {
  const labels = resources.map(resource => resource.label ?? resource.name);
  const currentText = textValue(currentValue);
  const currentIndex = resources.findIndex(resource => (
    !resource.manual
    && (
      resource.id === currentValue
      || resource.name === currentValue
      || (
        envKey === 'HARBOR_URL'
        && resource.id === harborHost(currentValue)
      )
    )
  ));
  const choice = await select(input, labels, {
    showDivider: false,
    allowBackCommand: true,
    allowQuit: true,
    spacerAfterIndexes,
    indent,
    defaultChoice: currentIndex >= 0
      ? labels[currentIndex]
      : currentText
        ? KEEP_CURRENT
        : undefined,
    redraw: () => {
      displayEnvState?.(pending, changedKeys);
      if (notice) {
        stdout.write(`\nℹ️ ${notice}\n`);
      }
      printEnvPromptGuide('VIOLA', {
        quitAction: '취소',
      });
      printEnvPromptItem({
        index: stepIndex,
        total: violaEnvTotal,
        key: stepLabel,
        value: pending[envKey]
          ?? (currentIndex >= 0 ? resources[currentIndex].name : currentValue)
          ?? '',
        showHint: false,
      });
    },
  });

  if (choice === BACK || choice === QUIT) return choice;
  if (choice === KEEP_CURRENT) {
    return {
      id: currentText,
      name: currentText,
      kept: true,
    };
  }
  return resources[labels.indexOf(choice)];
}

async function promptManualHarborUrl(
  input,
  {
    stepIndex,
    currentValue,
    displayEnvState,
    pending,
    changedKeys,
  },
) {
  while (true) {
    displayEnvState?.(pending, changedKeys);
    stdout.write(
      '\nℹ️ Harbor 주소를 직접 입력하면 뒤에 /library/nginx-golden:v1.2가 붙습니다.\n',
    );
    printEnvPromptGuide('VIOLA', {
      quitAction: '취소',
    });
    printEnvPromptItem({
      index: stepIndex,
      total: violaEnvTotal,
      key: 'HARBOR_URL',
      value: currentValue ?? '',
    });

    const answer = (await input.question(
      envPromptQuestion('HARBOR_URL', '306tst.harbor.bf.okestro.cloud'),
    )).trim();
    const command = answer.toLowerCase();

    if (command === 'q') return QUIT;
    if (command === 'b') return BACK;

    if (answer === '') {
      if (textValue(currentValue)) return currentValue;

      stdout.write(
        `\n${color.red}❌ HARBOR_URL에 Harbor 주소를 입력해주세요.${color.reset}\n`,
      );
      stdout.write(
        '   예: 306tst.harbor.bf.okestro.cloud\n\n',
      );
      await input.question('[Enter] 계속 진행');
      continue;
    }

    return manualHarborImage(answer);
  }
}

async function selectCluster(
  input,
  clusters,
  {
    currentValue,
    displayEnvState,
    pending,
    changedKeys,
  },
) {
  const currentIndex = clusters.findIndex(cluster => (
    cluster.name === currentValue || cluster.id === currentValue
  ));
  const paint = () => {
    displayEnvState?.(pending, changedKeys);
    printEnvPromptGuide('VIOLA', {
      quitAction: '취소',
    });
    printEnvPromptItem({
      index: 1,
      total: violaEnvTotal,
      key: 'CLUSTER_NAME',
      value: pending.CLUSTER_NAME
        ?? (currentIndex >= 0 ? clusters[currentIndex].name : currentValue)
        ?? '',
      showHint: false,
    });
    printClusterTable(clusters);
  };

  paint();

  while (true) {
    const answer = (await input.question('Select> ')).trim();
    const command = answer.toLowerCase();

    if (command === 'q') return QUIT;
    if (command === 'b') return BACK;
    if (answer === '' && currentIndex >= 0) return clusters[currentIndex];

    const index = Number(answer) - 1;
    if (answer !== '' && Number.isInteger(index) && clusters[index]) {
      return clusters[index];
    }

    stdout.write(
      `\n${color.red}❌ 1~${clusters.length} 번호를 입력하세요.${color.reset}\n`,
    );
    stdout.write(
      `${color.yellow}다시 입력해 주세요.${color.reset}\n`,
    );
    await sleep(3000);
    paint();
  }
}

async function selectNamespaceAction(
  input,
  {
    currentValue,
    displayEnvState,
    pending,
    changedKeys,
  },
) {
  const choice = await select(input, [
    CREATE_NAMESPACE_LABEL,
    SELECT_NAMESPACE_LABEL,
  ], {
    showDivider: false,
    allowBackCommand: true,
    allowQuit: true,
    indent: '   ',
    defaultChoice: textValue(currentValue) ? KEEP_NAMESPACE : undefined,
    redraw: () => {
      displayEnvState?.(pending, changedKeys);
      printEnvPromptGuide('VIOLA', {
        quitAction: '취소',
      });
      printEnvPromptItem({
        index: 2,
        total: violaEnvTotal,
        key: 'NAMESPACE',
        value: currentValue ?? '',
        showHint: false,
      });
    },
  });

  if (choice === KEEP_NAMESPACE) {
    return {
      action: 'keep',
      name: currentValue,
    };
  }
  if (choice === BACK || choice === QUIT) return choice;
  if (choice === CREATE_NAMESPACE_LABEL) return { action: 'create' };
  return { action: 'select' };
}

async function promptNewNamespace(
  input,
  {
    currentValue,
    displayEnvState,
    pending,
    changedKeys,
  },
) {
  while (true) {
    displayEnvState?.(pending, changedKeys);
    printEnvPromptGuide('VIOLA', {
      quitAction: '취소',
    });
    printEnvPromptItem({
      index: 2,
      total: violaEnvTotal,
      key: 'NAMESPACE',
      value: currentValue ?? '',
    });
    stdout.write(
      `\n   ℹ️ ${color.dim}소문자, 숫자, 하이픈(-)만 사용할 수 있습니다. 예: bhl-namespace${color.reset}\n`,
    );

    const answer = (await input.question(
      '\n   ✏️ 생성할 NAMESPACE 입력 > ',
    )).trim();
    const command = answer.toLowerCase();

    if (command === 'q') return QUIT;
    if (command === 'b') return BACK;

    if (answer === '') {
      if (textValue(currentValue)) {
        return {
          kept: true,
          name: currentValue,
        };
      }

      stdout.write(
        `\n${color.red}❌ 생성할 NAMESPACE를 입력해주세요.${color.reset}\n\n`,
      );
      await input.question('[Enter] 계속 진행');
      continue;
    }

    if (!isNamespaceName(answer)) {
      stdout.write(
        `\n${color.red}❌ 네임스페이스 이름은 소문자, 숫자, 하이픈(-)만 사용할 수 있고 63자 이하여야 합니다.${color.reset}\n`,
      );
      stdout.write(
        '   예: bhl-namespace\n\n',
      );
      await input.question('[Enter] 계속 진행');
      continue;
    }

    return {
      kept: false,
      name: answer,
    };
  }
}

function writeLoading(message) {
  stdout.write(`\n${color.dim}⏳ ${message}${color.reset}\n`);
}

function showStepLoading({
  displayEnvState,
  pending,
  changedKeys,
  stepIndex,
  stepLabel,
  envKey,
  message,
  notice,
}) {
  displayEnvState?.(pending, changedKeys);

  if (notice) {
    stdout.write(`\nℹ️ ${notice}\n`);
  }

  printEnvPromptGuide('VIOLA', {
    quitAction: '취소',
  });
  printEnvPromptItem({
    index: stepIndex,
    total: violaEnvTotal,
    key: stepLabel,
    value: pending[envKey] ?? '',
    showHint: false,
  });
  writeLoading(message);
}

export async function configureViolaFromApi(
  input,
  env,
  displayEnvState,
  {
    total = VIOLA_API_ENV_TOTAL,
    onComplete,
  } = {},
) {
  violaEnvTotal = total;
  const browser = await chromium.launch({ headless: true });

  try {
    displayEnvState?.();
    stdout.write(`\n${line.thin}\n`);
    stdout.write('\n 🔑 BootFactory 로그인 및 API 세션을 준비합니다...\n');

    const context = await browser.newContext({
      baseURL: env.values.BASE_URL,
      ignoreHTTPSErrors: true,
      locale: 'ko-KR',
    });
    const page = await context.newPage();
    await authenticate(page, {
      username: env.values.USERNAME,
      password: env.values.PASSWORD,
      emailCode: env.values.BF_EMAIL_CODE,
    });
    const token = await findAccessToken(page);
    if (!token) {
      throw new Error(
        '[Viola 환경설정] 로그인 후 BootFactory ACCESS_TOKEN을 찾지 못했습니다.',
      );
    }

    const client = new ViolaResourceClient(context.request, token);
    const current = env.values;
    let selectedClusterName = current.CLUSTER_NAME;

    clusterLoop: while (true) {
      showStepLoading({
        displayEnvState,
        pending: {},
        changedKeys: new Set(),
        stepIndex: 1,
        stepLabel: 'CLUSTER_NAME',
        envKey: 'CLUSTER_NAME',
        message: '클러스터 목록 조회 중...',
      });
      const clusters = await client.listClusters();
      const cluster = await selectCluster(input, clusters, {
        currentValue: selectedClusterName,
        displayEnvState,
        pending: {},
        changedKeys: new Set(),
      });
      if (cluster === QUIT) return QUIT;
      if (cluster === BACK) return BACK;

      selectedClusterName = cluster.name;
      const clusterPending = {
        CLUSTER_NAME: cluster.name,
      };
      const clusterChanged = new Set(['CLUSTER_NAME']);
      let selectedNamespace = current.NAMESPACE;

      namespaceLoop: while (true) {
        const namespaceAction = await selectNamespaceAction(input, {
          currentValue: selectedNamespace,
          displayEnvState,
          pending: clusterPending,
          changedKeys: clusterChanged,
        });
        if (namespaceAction === QUIT) return QUIT;
        if (namespaceAction === BACK) continue clusterLoop;

        let namespaceName;
        if (namespaceAction.action === 'keep') {
          namespaceName = namespaceAction.name;
        } else if (namespaceAction.action === 'create') {
          const named = await promptNewNamespace(input, {
            currentValue: selectedNamespace,
            displayEnvState,
            pending: clusterPending,
            changedKeys: clusterChanged,
          });
          if (named === QUIT) return QUIT;
          if (named === BACK) continue namespaceLoop;

          if (!named.kept) {
            const userId = textValue(env.values.USERNAME);
            if (!userId) {
              stdout.write(
                `\n${color.red}❌ NAMESPACE를 만들려면 USERNAME이 필요합니다.${color.reset}\n\n`,
              );
              await input.question('[Enter] 계속 진행');
              continue namespaceLoop;
            }

            showStepLoading({
              displayEnvState,
              pending: {
                ...clusterPending,
                NAMESPACE: named.name,
              },
              changedKeys: new Set([
                ...clusterChanged,
                'NAMESPACE',
              ]),
              stepIndex: 2,
              stepLabel: 'NAMESPACE',
              envKey: 'NAMESPACE',
              message: `네임스페이스 "${named.name}" 생성 중...`,
            });

            try {
              await client.createNamespace(cluster, named.name, userId);
            } catch (error) {
              stdout.write(
                `\n${color.red}❌ ${error instanceof Error ? error.message : String(error)}${color.reset}\n\n`,
              );
              await input.question('[Enter] 계속 진행');
              continue namespaceLoop;
            }
          }

          namespaceName = named.name;
        } else {
          showStepLoading({
            displayEnvState,
            pending: clusterPending,
            changedKeys: clusterChanged,
            stepIndex: 2,
            stepLabel: 'NAMESPACE',
            envKey: 'NAMESPACE',
            message: '네임스페이스 목록 조회 중...',
          });
          const namespaces = await client.listNamespaces(cluster);
          if (namespaces.length === 0) {
            stdout.write(
              `\n${color.yellow}⚠️ 조회된 NAMESPACE가 없습니다. [1] 새로 생성을 선택하세요.${color.reset}\n\n`,
            );
            await input.question('[Enter] 계속 진행');
            continue namespaceLoop;
          }

          const namespace = await selectResource(input, namespaces, {
            stepIndex: 2,
            stepLabel: 'NAMESPACE',
            envKey: 'NAMESPACE',
            currentValue: selectedNamespace,
            displayEnvState,
            pending: clusterPending,
            changedKeys: clusterChanged,
            indent: '   ',
          });
          if (namespace === QUIT) return QUIT;
          if (namespace === BACK) continue namespaceLoop;
          namespaceName = namespace.name;
        }

        selectedNamespace = namespaceName;
        const namespacePending = {
          ...clusterPending,
          NAMESPACE: namespaceName,
        };
        const namespaceChanged = new Set([
          ...clusterChanged,
          'NAMESPACE',
        ]);

        harborLoop: while (true) {
          showStepLoading({
            displayEnvState,
            pending: namespacePending,
            changedKeys: namespaceChanged,
            stepIndex: 3,
            stepLabel: 'HARBOR_URL',
            envKey: 'HARBOR_URL',
            //notice: '선택하면 주소 뒤에 /library/nginx-golden:v1.2가 붙습니다.',
            message: 'Harbor 주소 목록 조회 중...',
          });
          const listedHarbors = await client.listHarbors(cluster);
          const harborListUnavailable = listedHarbors === null;
          let harborUrl;

          if (!harborListUnavailable) {
            const harbors = [
              ...listedHarbors,
              {
                manual: true,
                id: MANUAL_HARBOR_LABEL,
                name: MANUAL_HARBOR_LABEL,
                label: MANUAL_HARBOR_LABEL,
              },
            ];
            const harbor = await selectResource(input, harbors, {
              stepIndex: 3,
              stepLabel: 'HARBOR_URL',
              envKey: 'HARBOR_URL',
              notice: '선택하면 주소 뒤에 /library/nginx-golden:v1.2가 붙습니다.',
              currentValue: current.HARBOR_URL,
              displayEnvState,
              pending: namespacePending,
              changedKeys: namespaceChanged,
              spacerAfterIndexes: listedHarbors.length > 0
                ? [listedHarbors.length - 1]
                : [],
              indent: '   ',
            });
            if (harbor === QUIT) return QUIT;
            if (harbor === BACK) continue namespaceLoop;

            if (harbor.kept) {
              harborUrl = harbor.id;
            } else if (!harbor.manual) {
              harborUrl = harborImage(harbor.id);
            }
          }

          if (harborUrl === undefined) {
            const manualUrl = await promptManualHarborUrl(input, {
              stepIndex: 3,
              currentValue: current.HARBOR_URL,
              displayEnvState,
              pending: namespacePending,
              changedKeys: namespaceChanged,
            });
            if (manualUrl === QUIT) return QUIT;
            if (manualUrl === BACK) {
              if (harborListUnavailable) continue namespaceLoop;
              continue harborLoop;
            }
            harborUrl = manualUrl;
          }

          const harborPending = {
            ...namespacePending,
            HARBOR_URL: harborUrl,
          };
          const harborChanged = new Set([
            ...namespaceChanged,
            'HARBOR_URL',
          ]);

          let selectedNode = current.WORKER_NODE_NAME;

          nodeLoop: while (true) {
            showStepLoading({
              displayEnvState,
              pending: harborPending,
              changedKeys: harborChanged,
              stepIndex: 4,
              stepLabel: 'WORKER_NODE_NAME',
              envKey: 'WORKER_NODE_NAME',
              message: '노드 목록 조회 중...',
            });
            const nodes = await client.listWorkerNodes(cluster);
            const node = await selectResource(input, nodes, {
              stepIndex: 4,
              stepLabel: 'WORKER_NODE_NAME',
              envKey: 'WORKER_NODE_NAME',
              currentValue: selectedNode,
              displayEnvState,
              pending: harborPending,
              changedKeys: harborChanged,
              indent: '   ',
            });
            if (node === QUIT) return QUIT;
            if (node === BACK) continue harborLoop;

            selectedNode = node.name;
            const nodePending = {
              ...harborPending,
              WORKER_NODE_NAME: node.name,
            };
            const nodeChanged = new Set([
              ...harborChanged,
              'WORKER_NODE_NAME',
            ]);
            let selectedStorageClass = current.STORAGE_CLASS_NAME;

            while (true) {
              showStepLoading({
                displayEnvState,
                pending: nodePending,
                changedKeys: nodeChanged,
                stepIndex: 5,
                stepLabel: 'STORAGE_CLASS_NAME',
                envKey: 'STORAGE_CLASS_NAME',
                message: 'StorageClass 목록 조회 중...',
              });
              const storageClasses = await client.listStorageClasses(cluster);

              let storageClassName = '';
              if (storageClasses.length === 0) {
                displayEnvState?.(nodePending, nodeChanged);
                printEnvPromptGuide('VIOLA', {
                  quitAction: '취소',
                });
                printEnvPromptItem({
                  index: 5,
                  total: violaEnvTotal,
                  key: 'STORAGE_CLASS_NAME',
                  value: '',
                  showHint: false,
                });
                stdout.write('\n');
                stdout.write(
                  `     ${'total'.padEnd(20)} : 0\n`,
                );
                stdout.write('\n');
                stdout.write(
                  `\n${color.yellow}⚠️ 확인 가능한 StorageClass list가 없습니다.${color.reset}\n`,
                );
                stdout.write(
                  `${color.dim}   STORAGE_CLASS_NAME은 비운 채 다음 단계로 진행합니다.${color.reset}\n\n`,
                );
                await input.question('[Enter] 계속 진행');
              } else {
                const storageClass = await selectStorageClass(input, storageClasses, {
                  stepIndex: 5,
                  currentValue: selectedStorageClass,
                  displayEnvState,
                  pending: nodePending,
                  changedKeys: nodeChanged,
                });
                if (storageClass === QUIT) return QUIT;
                if (storageClass === BACK) continue nodeLoop;
                storageClassName = storageClass.name;
                selectedStorageClass = storageClassName;
              }

              const apiValues = {
                CLUSTER_NAME: cluster.name,
                NAMESPACE: namespaceName,
                HARBOR_URL: harborUrl,
                WORKER_NODE_NAME: node.name,
                STORAGE_CLASS_NAME: storageClassName,
              };

              if (!onComplete) return apiValues;

              const result = await onComplete(apiValues);
              if (result === BACK) continue;
              return result;
            }
          }
        }
      }
    }
  } finally {
    await browser.close();
  }
}
