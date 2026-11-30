import {
  existsSync,
  readFileSync,
  writeFileSync,
} from 'node:fs';
import {
  resolve,
} from 'node:path';
import {
  stdout,
} from 'node:process';
import {
  setTimeout as sleep,
} from 'node:timers/promises';

import {
  BACK,
} from '../../../common/utils/menu.mjs';
import {
  color,
} from '../../../common/utils/ui.mjs';

/*
 * 잔여 리소스 삭제. ids.env가 아니라 API 목록에서 이름이 prefix로 시작하는 자원을 찾아 의존성 순서로 지운다.
 * 범위는 .env의 공급자·프로젝트 하나뿐이다. 다른 프로젝트 자원은 조회하지 않는다.
 * 대상은 CLEANUP_STEPS 전체이고, 이미지와 Swift 컨테이너·프로젝트는 포함하지 않는다.
 */

const PAGE_SIZE = 2000;
const POLL_MS = 5_000;
const WAIT_AFTER_REQUEST_MS = 5 * 60_000;
const WAIT_AFTER_ERROR_MS = 20_000;
const RETRY_DELAY_MS = 15_000;
const MAX_ATTEMPTS = 3;
const DIRECT_EXCLUSION = '직접 제외';
const VOLUME_DEPENDENT_LABELS = ['볼륨 백업 스케줄', '볼륨 백업', '볼륨 스냅샷'];

/** payload 키만 다른 일반 일괄 삭제. */
const idsPayload = key => ids => ({ [key]: ids });

/*
 * 삭제 순서. 로드밸런서를 인스턴스보다 먼저 지워 오토스케일 VM이 다시 만들어지지 않게 한다.
 * 뒤 자원이 앞 자원을 쓰는 경우를 먼저 풀어야 하므로 순서를 바꿀 때 의존 관계를 확인할 것.
 */
const CLEANUP_STEPS = [
  // 알람 정책 ID는 policyId이고, 삭제 요청에는 숫자로 보낸다.
  { label: '임계치 알람', path: '/threshold', idField: 'policyId', payload: ids => ({ ids: ids.map(Number) }) },
  { label: '로드밸런서', path: '/load-balancer/loadbalancers', scope: 'projectId', payload: idsPayload('loadbalancerIds') },
  {
    label: '인스턴스',
    path: '/compute/servers',
    scope: 'projectId',
    payload: (ids, project) => ({ serverIds: ids, migGpuServerIds: [], projectId: project.id }),
  },
  {
    label: '인스턴스 스냅샷',
    path: '/compute/servers/snapshots',
    deletePath: () => '/compute/images',
    scope: 'projectId',
    payload: idsPayload('imageIds'),
  },
  { label: '볼륨 백업 스케줄', path: '/block-storage/volumes/backups-schedule', scope: 'projectId', payload: idsPayload('scheduleIds') },
  // 증분 백업은 부모 백업을 쓰므로 자식부터 지운다.
  { label: '볼륨 백업', path: '/block-storage/volumes/backups', scope: 'projectId', childrenFirst: true, payload: idsPayload('backupIds') },
  {
    label: '볼륨 스냅샷',
    path: '/block-storage/volumes/snapshots',
    scope: 'projectId',
    // 인스턴스 스냅샷이 만드는 볼륨 스냅샷은 이름이 "snapshot for {이름}"이다.
    extraPrefix: 'snapshot for ',
    payload: (ids, project) => ({ snapshotIds: ids, projectId: project.id }),
  },
  { label: '볼륨', path: '/block-storage/volumes', scope: 'projectId', payload: idsPayload('volumeIds') },
  { label: '배치 그룹', path: '/compute/server-groups', scope: 'projectId', payload: idsPayload('serverGroupIds') },
  { label: 'SSL 인증서', path: '/key-manager/secret', payload: idsPayload('secretIds') },
  { label: '라우터', path: '/network/routers', scope: 'ownerProjectId', payload: idsPayload('routerIds') },
  { label: '포트', path: '/network/ports', scope: 'ownerProjectId', payload: idsPayload('portIds') },
  { label: '서브넷', path: '/network/subnets', scope: 'ownerProjectId', payload: idsPayload('subnetIds') },
  { label: '네트워크', path: '/network/networks', scope: 'ownerProjectId', payload: idsPayload('networkIds') },
  { label: '볼륨 그룹', path: '/block-storage/volume-groups', scope: 'projectId', payload: idsPayload('volumeGroupIds') },
  { label: '볼륨 그룹 타입', path: '/block-storage/volume-group-types', scope: 'projectId', payload: idsPayload('volumeGroupTypeIds') },
  { label: '볼륨 타입', path: '/block-storage/volumes/volume-type', scope: 'projectId', payload: idsPayload('volumeTypeIds') },
  { label: '볼륨 QoS', path: '/block-storage/volumes/volume-type-qos', scope: 'projectId', payload: idsPayload('qosIds') },
  {
    label: '보안 그룹',
    path: '/network/security-groups',
    deletePath: project => `/network/security-groups?ownerProjectId=${encodeURIComponent(project.id)}`,
    scope: 'ownerProjectId',
    payload: idsPayload('securityGroupIds'),
  },
  { label: '키페어', path: '/compute/keypairs', identity: 'name', payload: idsPayload('keypairNames') },
  { label: '인스턴스 유형', path: '/compute/flavors', payload: idsPayload('flavorIds') },
];

const NAME_FIELDS = ['name', 'displayName', 'imageName', 'volumeName', 'snapshotName', 'backupName', 'secretName'];
const NESTED_FIELDS = [
  'keypair', 'securityGroup', 'volumeType', 'group', 'qosSpec', 'server', 'image', 'volume', 'snapshot', 'backup',
  'loadbalancer', 'network', 'subnet', 'router', 'port', 'flavor',
];

function errorText(error) {
  return (error instanceof Error ? error.message : String(error)).split('\n')[0];
}

/** 목록 응답의 배열을 꺼낸다. data 자체가 배열이거나 data 안의 첫 배열이다. */
function listItems(payload) {
  const data = payload?.data;
  if (Array.isArray(data)) return data;
  if (data && typeof data === 'object') {
    return Object.values(data).find(Array.isArray) ?? [];
  }
  return [];
}

function firstNestedValue(item, field) {
  for (const key of NESTED_FIELDS) {
    const value = item?.[key]?.[field];
    if (typeof value === 'string' && value) return value;
  }
  return undefined;
}

function normalizeItem(item, step) {
  const name = NAME_FIELDS.map(field => item?.[field]).find(value => typeof value === 'string' && value)
    ?? firstNestedValue(item, 'name');
  const id = step.identity === 'name'
    ? name
    : item?.[step.idField] ?? item?.id ?? item?.uuid ?? firstNestedValue(item, 'id');
  if (typeof id !== 'string' && typeof id !== 'number') return undefined;
  return {
    id: String(id),
    name: name ?? '',
    status: String(item.status ?? item.provisioningStatus ?? item.volumeStatus ?? '-'),
    parentId: item.parentId ?? item.parent_id ?? item.backup?.parentId ?? item.backup?.parent_id,
    networkId: item.networkId,
    cidr: item.cidr,
    volumeId: item.volumeId ?? item.volume_id ?? item.backup?.volumeId ?? item.backup?.volume_id ?? item.volume?.id,
  };
}

/** 화면에 보일 이름. 자동 생성 스냅샷·백업은 이름이 없을 수 있다. */
function displayName(item) {
  return item.name || `(이름 없음 ${item.id.slice(0, 8)})`;
}

/** prefix로 시작하는 이름만 대상으로 한다. 이름 중간에 들어간 경우는 다른 사람 자원일 수 있어 제외한다. */
function matchesPrefix(step, name, prefix) {
  return name.startsWith(prefix)
    || Boolean(step.extraPrefix && name.startsWith(`${step.extraPrefix}${prefix}`));
}

async function listStepItems(client, provider, project, step) {
  const scope = step.scope ? `&${step.scope}=${encodeURIComponent(project.id)}` : '';
  const path = `${step.path}?size=${PAGE_SIZE}&page=0${scope}`;
  const payload = await client.projectRequest('GET', path, provider, project);
  return listItems(payload).map(item => normalizeItem(item, step)).filter(Boolean);
}

async function listMatching(client, provider, project, step, prefix) {
  return (await listStepItems(client, provider, project, step))
    .filter(item => matchesPrefix(step, item.name, prefix));
}

async function waitUntilGone(client, provider, project, step, ids, timeout) {
  const deadline = Date.now() + timeout;
  while (Date.now() < deadline) {
    const remaining = (await listStepItems(client, provider, project, step))
      .filter(item => ids.includes(item.id));
    if (remaining.length === 0) return;
    await sleep(POLL_MS);
  }
}

/** 삭제 요청 응답이 아니라 다시 조회한 목록으로 결과를 정한다. 이미 사라진 자원은 건너뛴다. */
async function deleteStep(client, provider, project, step, targetIds) {
  let lastError = '';
  for (let attempt = 1; attempt <= MAX_ATTEMPTS; attempt += 1) {
    const current = await listStepItems(client, provider, project, step);
    const ids = current.filter(item => targetIds.includes(item.id)).map(item => item.id);
    if (ids.length === 0) return { remaining: [], lastError: '' };
    if (attempt > 1) await sleep(RETRY_DELAY_MS);

    let requestFailed = false;
    try {
      const deletePath = step.deletePath ? step.deletePath(project) : step.path;
      await client.projectRequest('DELETE', deletePath, provider, project, step.payload(ids, project));
    } catch (error) {
      requestFailed = true;
      lastError = errorText(error);
    }
    await waitUntilGone(
      client,
      provider,
      project,
      step,
      ids,
      requestFailed ? WAIT_AFTER_ERROR_MS : WAIT_AFTER_REQUEST_MS,
    );
  }
  const remaining = (await listStepItems(client, provider, project, step))
    .filter(item => targetIds.includes(item.id));
  return { remaining, lastError };
}

/** 토큰이 만료되면 다시 로그인하고 같은 요청을 한 번 더 보낸다. 동시에 실패해도 로그인은 한 번만 한다. */
function createSessionClient(initialClient, relogin) {
  let current = initialClient;
  let refreshing;
  return {
    async projectRequest(...args) {
      const used = current;
      try {
        return await used.projectRequest(...args);
      } catch (error) {
        if (!/HTTP (401|403)/.test(errorText(error))) throw error;
        if (current === used) {
          stdout.write(`\n${color.yellow}인증이 만료되어 다시 로그인합니다...${color.reset}\n`);
          refreshing ??= relogin()
            .then(client => { current = client; })
            .finally(() => { refreshing = undefined; });
        }
        await refreshing;
        return current.projectRequest(...args);
      }
    },
  };
}

/**
 * 삭제할 인스턴스에 연결된 볼륨은 이름이 달라도 후보에 넣는다.
 * 부트 볼륨은 이름이 없어 prefix로 찾을 수 없고, 남으면 볼륨 타입도 지울 수 없기 때문이다.
 */
async function addAttachedVolumes(client, provider, project, groups) {
  const volumeGroup = groups.find(group => group.step.label === '볼륨');
  const serverGroup = groups.find(group => group.step.label === '인스턴스');
  if (volumeGroup.listError || serverGroup.listError) return;

  const servers = new Map(serverGroup.items.map(item => [item.id, item]));
  const known = new Set(volumeGroup.items.map(item => item.id));
  for (const volume of await listAll(client, provider, project, volumeGroup.step.path, volumeGroup.step.scope)) {
    const item = normalizeItem(volume, volumeGroup.step);
    const attachedServers = (volume.attachments ?? []).filter(attachment => servers.has(attachment.serverId));
    if (!item || known.has(item.id) || attachedServers.length === 0) continue;
    volumeGroup.items.push({
      ...item,
      attachedTo: attachedServers.map(attachment => displayName(servers.get(attachment.serverId))).join(', '),
    });
  }
}

/**
 * 삭제할 볼륨의 스냅샷·백업·백업 스케줄은 이름이 달라도 후보에 넣는다.
 * 스냅샷이 남으면 볼륨이 지워지지 않고, 자동 생성분은 prefix로 시작하지 않기 때문이다.
 */
async function addVolumeDependents(client, provider, project, groups) {
  const volumes = new Map(groups.find(group => group.step.label === '볼륨').items.map(item => [item.id, item]));
  for (const group of groups) {
    if (!VOLUME_DEPENDENT_LABELS.includes(group.step.label) || group.listError) continue;
    const known = new Set(group.items.map(item => item.id));
    const dependents = (await listStepItems(client, provider, project, group.step))
      .filter(item => volumes.has(item.volumeId) && !known.has(item.id));
    for (const item of dependents) {
      group.items.push({ ...item, ownerName: displayName(volumes.get(item.volumeId)) });
    }
  }
}

function ipv4ToNumber(ip) {
  const parts = String(ip).split('.').map(Number);
  if (parts.length !== 4 || parts.some(part => !Number.isInteger(part) || part < 0 || part > 255)) return undefined;
  return parts.reduce((value, part) => value * 256 + part, 0);
}

function isIpInCidr(ip, cidr) {
  const [network, bits] = String(cidr).split('/');
  const ipValue = ipv4ToNumber(ip);
  const networkValue = ipv4ToNumber(network);
  const prefixLength = Number(bits);
  if (ipValue === undefined || networkValue === undefined || !Number.isInteger(prefixLength)) return false;
  const size = 2 ** (32 - prefixLength);
  return Math.floor(ipValue / size) === Math.floor(networkValue / size);
}

/**
 * 라우터에서 정적 경로와 서브넷 연결을 뗀다. 이미 없으면 실패해도 넘어가고, 결과는 뒤의 삭제에서 드러난다.
 * keepOtherRoutes면 남는 라우터이므로 지울 서브넷을 거치는 정적 경로만 뗀다.
 */
async function detachRouters(client, provider, project, routers, subnets, { keepOtherRoutes = false } = {}) {
  for (const router of routers) {
    const basePath = `/network/routers/${encodeURIComponent(router.id)}`;
    const detail = await client.projectRequest('GET', basePath, provider, project).catch(() => undefined);
    const allRoutes = detail?.data?.routes ?? detail?.data?.router?.routes ?? [];
    const routes = keepOtherRoutes
      ? allRoutes.filter(route => subnets.some(subnet => isIpInCidr(route.nexthop, subnet.cidr)))
      : allRoutes;
    if (routes.length > 0) {
      await client.projectRequest('PUT', `${basePath}/remove-extraroutes`, provider, project, {
        router: { routes },
      }).catch(error => stdout.write(`   ${color.yellow}⚠ ${router.name} 정적 경로 제거 실패: ${errorText(error)}${color.reset}\n`));
    }
    for (const subnet of subnets) {
      await client.projectRequest('PUT', `${basePath}/remove-router-interface`, provider, project, {
        subnetId: subnet.id,
      }).catch(() => undefined);
    }
  }
}

function idsFilePath(rootDir) {
  return resolve(rootDir, 'product', 'contrabass', 'ids.env');
}

/** 삭제한 이름을 ids.env에서 뺀다. 쉼표로 묶인 값은 지운 이름만 빼고, 남는 값이 없으면 줄을 지운다. */
function removeDeletedNames(rootDir, names) {
  const path = idsFilePath(rootDir);
  // 지운 이름이 없어도 이름 없는 회차 찌꺼기는 정리한다.
  if (!existsSync(path)) return 0;

  const deleted = new Set(names);
  let removed = 0;
  const lines = readFileSync(path, 'utf8').split(/\r?\n/).flatMap(line => {
    const match = line.match(/^export ([A-Za-z0-9_]+)=(.*)$/);
    if (!match) return [line];
    const [, key, rawValue] = match;
    const values = rawValue.replace(/^'|'$/g, '').split(',');
    const kept = values.filter(value => !deleted.has(value));
    if (kept.length === values.length) return [line];
    removed += 1;
    if (kept.length === 0) return [];
    const value = kept.join(',');
    return [`export ${key}=${/[\s,]/.test(value) ? `'${value}'` : value}`];
  });
  const cleaned = dropNamelessSections(lines);
  writeFileSync(path, cleaned.lines.join('\n'));
  return removed + cleaned.removed;
}

/** 자원 이름이 아닌 부가 값(서브넷 CIDR, IP, VIP, 생성 여부 표시). 이것만 남은 회차는 정리한다. */
const VALUE_ONLY_KEY = /_(CIDR|IP|VIP|CREATED)$/;
const SECTION_SEPARATOR = /^#\s*-{20,}\s*$/;

/**
 * 회차 구역(구분선으로 시작) 중 자원 이름 키가 하나도 없는 구역을 통째로 지운다.
 * 이름만 지우면 SUBNET_CIDR 같은 부가 값과 회차 제목이 찌꺼기로 남아 삭제 회차 목록에 계속 보였다(2026-11-11).
 * 파일 맨 위 공통 값(회차 표시 없음)은 건드리지 않는다.
 */
function dropNamelessSections(lines) {
  const kept = [];
  let removed = 0;
  let index = 0;
  while (index < lines.length) {
    if (!SECTION_SEPARATOR.test(lines[index])) {
      kept.push(lines[index]);
      index += 1;
      continue;
    }
    let end = index + 1;
    while (end < lines.length && !SECTION_SEPARATOR.test(lines[end])) end += 1;
    const section = lines.slice(index, end);
    const keys = section
      .map(line => line.match(/^export ([A-Za-z0-9_]+)=/)?.[1])
      .filter(Boolean);
    if (keys.every(key => VALUE_ONLY_KEY.test(key))) {
      removed += keys.length;
    } else {
      kept.push(...section);
    }
    index = end;
  }
  // 구역을 지우며 생긴 연속 빈 줄을 하나로 줄인다.
  const compact = kept.filter((line, position) => !(line === '' && kept[position - 1] === ''));
  return { lines: compact, removed };
}

async function listAll(client, provider, project, path, scope) {
  const query = scope ? `&${scope}=${encodeURIComponent(project.id)}` : '';
  const payload = await client.projectRequest('GET', `${path}?size=${PAGE_SIZE}&page=0${query}`, provider, project);
  return listItems(payload);
}

function volumeTypeNameOf(volume) {
  const type = volume.volumeTypeName ?? volume.volume_type_name ?? volume.volumeType;
  return typeof type === 'string' ? type : type?.name;
}

/**
 * 삭제 대상이 아닌 자원이 쓰고 있는 후보를 찾아 group.blocked로 옮긴다.
 * - 네트워크·서브넷·포트·보안 그룹: 삭제 대상이 아닌 인스턴스의 포트가 연결된 경우
 * - 라우터: 남겨야 하는 서브넷에 연결된 경우(연결을 끊으면 그 인스턴스 통신이 끊긴다)
 * - 볼륨: 삭제 대상이 아닌 인스턴스에 연결된 경우 / 볼륨 타입: 남는 볼륨이 쓰는 경우
 * 확인 API가 실패하면 예외를 그대로 던져 아무것도 지우지 않는다.
 */
async function moveBlockedCandidates(client, provider, project, groups) {
  const group = label => groups.find(entry => entry.step.label === label);
  const idsOf = label => new Set(group(label).items.map(item => item.id));
  const targetServers = idsOf('인스턴스');
  const targetLoadBalancers = idsOf('로드밸런서');
  const [ports, servers, volumes, loadBalancers] = await Promise.all([
    listAll(client, provider, project, '/network/ports', 'ownerProjectId'),
    listAll(client, provider, project, '/compute/servers', 'projectId'),
    listAll(client, provider, project, '/block-storage/volumes', 'projectId'),
    listAll(client, provider, project, '/load-balancer/loadbalancers', 'projectId'),
  ]);
  const serverNames = new Map(servers.map(server => [server.id, server.name]));
  const blockers = new Map();
  const block = (label, id, user) => {
    const key = `${label}:${id}`;
    blockers.set(key, [...new Set([...(blockers.get(key) ?? []), user])]);
  };
  const isBlocked = (label, id) => blockers.has(`${label}:${id}`);

  // 이미 제외된 자원(사용자가 고른 것 포함)도 "남는 자원"으로 보고 연결된 후보를 함께 남긴다.
  for (const entry of groups) {
    for (const { item, users } of entry.blocked ?? []) {
      users.forEach(user => block(entry.step.label, item.id, user));
      if (entry.step.label === '포트' && item.networkId) {
        users.forEach(user => block('네트워크', item.networkId, user));
      }
      // 스냅샷이 남으면 볼륨을 지울 수 없다.
      if (entry.step.label === '볼륨 스냅샷' && item.volumeId) {
        block('볼륨', item.volumeId, `스냅샷 ${displayName(item)}`);
      }
    }
  }

  const networks = idsOf('네트워크');
  const subnets = idsOf('서브넷');
  const candidatePorts = idsOf('포트');
  const securityGroups = idsOf('보안 그룹');
  for (const port of ports) {
    const isOtherServer = String(port.deviceOwner ?? '').startsWith('compute:') && !targetServers.has(port.deviceId);
    if (!isOtherServer) continue;
    // 프로젝트 목록에 없는 VM이 로드밸런서 네트워크에 있으면 로드밸런서 내부 VM(amphora)으로 본다.
    // 삭제 대상 로드밸런서의 것이면 함께 사라지고, 남는 로드밸런서가 있으면 그 이름을 표시한다.
    const isAmphora = !serverNames.has(port.deviceId)
      && loadBalancers.some(loadBalancer => loadBalancer.vipNetworkId === port.networkId);
    const keptLoadBalancers = loadBalancers
      .filter(loadBalancer => loadBalancer.vipNetworkId === port.networkId && !targetLoadBalancers.has(loadBalancer.id))
      .map(loadBalancer => `로드밸런서 ${loadBalancer.name}`);
    if (isAmphora && keptLoadBalancers.length === 0) continue;
    const user = isAmphora
      ? keptLoadBalancers.join(', ')
      : `인스턴스 ${serverNames.get(port.deviceId) ?? `다른 프로젝트 ${String(port.deviceId).slice(0, 8)}`}`;
    if (networks.has(port.networkId)) block('네트워크', port.networkId, user);
    if (candidatePorts.has(port.id)) block('포트', port.id, user);
    for (const fixedIp of port.fixedIps ?? []) {
      if (subnets.has(fixedIp.subnetId)) block('서브넷', fixedIp.subnetId, user);
    }
    for (const securityGroup of port.securityGroups ?? []) {
      const id = typeof securityGroup === 'string' ? securityGroup : securityGroup?.id;
      if (securityGroups.has(id)) block('보안 그룹', id, user);
    }
  }

  // 사용자가 직접 제외한 라우터는 건드리지 않으므로 연결된 서브넷도 남긴다.
  // 사용 중이라 남는 라우터는 삭제할 서브넷의 연결만 떼므로(unusedRouterLinks) 여기서 막지 않는다.
  const keptRouters = new Map(
    (group('라우터').blocked ?? [])
      .filter(({ users }) => users.includes(DIRECT_EXCLUSION))
      .map(({ item }) => [item.id, item.name]),
  );
  for (const port of ports) {
    if (!keptRouters.has(port.deviceId)) continue;
    for (const fixedIp of port.fixedIps ?? []) {
      if (subnets.has(fixedIp.subnetId)) {
        block('서브넷', fixedIp.subnetId, `라우터 ${keptRouters.get(port.deviceId)}`);
      }
    }
  }

  // 남는 네트워크의 서브넷과, 남는 서브넷에 연결된 네트워크·라우터도 함께 남긴다.
  for (const subnet of group('서브넷').items) {
    const users = blockers.get(`네트워크:${subnet.networkId}`);
    if (users) users.forEach(user => block('서브넷', subnet.id, user));
    const subnetUsers = blockers.get(`서브넷:${subnet.id}`);
    if (subnetUsers && networks.has(subnet.networkId)) {
      subnetUsers.forEach(user => block('네트워크', subnet.networkId, user));
    }
  }
  const routers = idsOf('라우터');
  for (const port of ports) {
    if (!routers.has(port.deviceId)) continue;
    for (const fixedIp of port.fixedIps ?? []) {
      const users = blockers.get(`서브넷:${fixedIp.subnetId}`);
      if (users) users.forEach(user => block('라우터', port.deviceId, user));
    }
  }

  const candidateVolumes = idsOf('볼륨');
  for (const volume of volumes) {
    if (!candidateVolumes.has(volume.id)) continue;
    for (const attachment of volume.attachments ?? []) {
      if (!targetServers.has(attachment.serverId)) {
        block('볼륨', volume.id, `인스턴스 ${attachment.serverName || attachment.serverId}`);
      }
    }
  }
  // 남는 볼륨의 스냅샷·백업·스케줄은 지우지 않는다.
  const keptVolumes = new Map(
    [...group('볼륨').items, ...(group('볼륨').blocked ?? []).map(({ item }) => item)]
      .filter(item => isBlocked('볼륨', item.id))
      .map(item => [item.id, displayName(item)]),
  );
  for (const label of VOLUME_DEPENDENT_LABELS) {
    for (const item of group(label).items) {
      if (keptVolumes.has(item.volumeId)) block(label, item.id, `볼륨 ${keptVolumes.get(item.volumeId)}`);
    }
  }

  const volumeTypes = new Map(group('볼륨 타입').items.map(item => [item.name, item.id]));
  for (const volume of volumes) {
    const typeId = volumeTypes.get(volumeTypeNameOf(volume));
    const willBeDeleted = candidateVolumes.has(volume.id) && !isBlocked('볼륨', volume.id);
    if (typeId && !willBeDeleted) {
      const attachedTo = (volume.attachments ?? [])
        .map(attachment => attachment.serverName || serverNames.get(attachment.serverId) || attachment.serverId);
      const usage = attachedTo.length > 0 ? `인스턴스 ${attachedTo.join(', ')} 연결` : '연결 없음';
      block('볼륨 타입', typeId, `볼륨 ${volume.name || volume.id.slice(0, 8)} (${usage})`);
    }
  }

  for (const entry of groups) {
    const { label } = entry.step;
    entry.blocked = [
      ...(entry.blocked ?? []),
      ...entry.items
        .filter(item => isBlocked(label, item.id))
        .map(item => ({ item, users: blockers.get(`${label}:${item.id}`) })),
    ];
    entry.items = entry.items.filter(item => !isBlocked(label, item.id));
  }
}

/** 다른 인스턴스가 써서 남는 라우터와, 거기서 연결을 뗄 삭제 대상 서브넷. 직접 제외한 라우터는 건드리지 않는다. */
function unusedRouterLinks(groups) {
  const find = label => groups.find(group => group.step.label === label);
  return {
    routers: (find('라우터').blocked ?? [])
      .filter(({ users }) => !users.includes(DIRECT_EXCLUSION))
      .map(({ item }) => item),
    subnets: find('서브넷').items,
  };
}

/** 삭제 후보에 번호를 붙여 출력하고, 번호 순서대로 후보 목록을 돌려준다. */
function printCandidates(groups, provider, project, prefix) {
  const numbered = [];
  stdout.write(`\n공급자: ${provider.name} / 프로젝트: ${project.name} / 이름 시작: ${color.magenta}${prefix}${color.reset}\n`);
  for (const group of groups) {
    const { step, items, listError } = group;
    if (listError) {
      stdout.write(`\n${color.yellow}${step.label} 조회 실패(삭제 안 함): ${listError}${color.reset}\n`);
      continue;
    }
    if (items.length === 0) continue;
    stdout.write(`\n${step.label} ${items.length}개\n`);
    for (const item of items) {
      numbered.push({ group, item });
      const relation = item.ownerName ? `볼륨 ${item.ownerName} 소속` : item.attachedTo && `인스턴스 ${item.attachedTo} 연결`;
      const owner = relation ? ` ${color.dim}← ${relation}${color.reset}` : '';
      stdout.write(`  [${numbered.length}] ${displayName(item)} (${item.status})${owner}\n`);
    }
  }
  const blocked = groups.flatMap(({ step, blocked: entries = [] }) => entries.map(entry => ({ step, ...entry })));
  if (blocked.length > 0) {
    stdout.write(`\n${color.yellow}삭제 제외 ${blocked.length}개${color.reset}\n`);
    for (const { step, item, users } of blocked) {
      stdout.write(`\n  ${color.yellow}${step.label} ${displayName(item)}${color.reset}\n`);
      for (const user of users) {
        stdout.write(`    └ ${user}\n`);
      }
    }
  }
  return numbered;
}

/** "1, 3 5" 형식을 번호 목록으로 바꾼다. 범위를 벗어나거나 숫자가 아니면 undefined. */
function parseExcludeNumbers(text, count) {
  const numbers = text.split(/[\s,]+/).filter(Boolean).map(Number);
  const isValid = numbers.every(number => Number.isInteger(number) && number >= 1 && number <= count);
  return isValid ? [...new Set(numbers)] : undefined;
}

/**
 * 후보를 보여 주고 제외할 번호를 받는다. Enter면 끝낸다.
 * 제외할 때마다 연결 확인을 다시 해서, 제외한 자원이 쓰는 다른 후보도 함께 남긴다.
 * 반환: 삭제할 후보 수. b를 입력하면 BACK.
 */
async function selectExclusions(input, showTitle, title, client, provider, project, prefix, groups) {
  let message = '';
  while (true) {
    showTitle();
    stdout.write(`\n▶ ${title}\n`);
    const numbered = printCandidates(groups, provider, project, prefix);
    if (numbered.length === 0) return 0;
    if (message) stdout.write(`\n${color.red}${message}${color.reset}\n`);
    message = '';

    const answer = (await input.question('\n제외할 번호 (여러 개는 쉼표나 공백, 없으면 Enter, b: 뒤로): ')).trim();
    if (!answer) return numbered.length;
    if (answer.toLowerCase() === 'b') return BACK;
    const numbers = parseExcludeNumbers(answer, numbered.length);
    if (!numbers) {
      message = `1~${numbered.length} 사이의 번호를 입력해 주세요.`;
      continue;
    }
    for (const number of numbers) {
      const { group, item } = numbered[number - 1];
      group.blocked = [...(group.blocked ?? []), { item, users: [DIRECT_EXCLUSION] }];
      group.items = group.items.filter(candidate => candidate.id !== item.id);
    }
    await moveBlockedCandidates(client, provider, project, groups);
  }
}

/** 부모 백업을 따라가 깊이를 구하고, 깊은 자식부터 묶어 돌려준다. 백업이 아니면 한 묶음이다. */
function deleteWaves(step, items) {
  if (!step.childrenFirst) return [items];
  const byId = new Map(items.map(item => [item.id, item]));
  const depthOf = (item, seen = new Set()) => {
    const parent = byId.get(item.parentId);
    if (!parent || seen.has(item.id)) return 0;
    seen.add(item.id);
    return depthOf(parent, seen) + 1;
  };
  const waves = new Map();
  for (const item of items) {
    const depth = depthOf(item);
    waves.set(depth, [...(waves.get(depth) ?? []), item]);
  }
  return [...waves.keys()].sort((left, right) => right - left).map(depth => waves.get(depth));
}

async function runCleanup(rootDir, client, provider, project, groups) {
  const deletedNames = [];
  const deletedIdsNames = [];
  const failures = [];
  const subnets = groups.find(group => group.step.label === '서브넷').items;

  for (const { step, items } of groups) {
    if (step.label === '라우터') {
      const links = unusedRouterLinks(groups);
      if (links.routers.length > 0 && links.subnets.length > 0) {
        await detachRouters(client, provider, project, links.routers, links.subnets, { keepOtherRoutes: true });
      }
    }
    if (items.length === 0) continue;
    stdout.write(`\n▶ ${step.label} ${items.length}개 삭제 중...\n`);
    for (const item of items) {
      stdout.write(`  - ${displayName(item)}\n`);
    }
    if (step.label === '라우터') {
      await detachRouters(client, provider, project, items, subnets);
    }
    try {
      const remaining = [];
      let lastError = '';
      for (const wave of deleteWaves(step, items)) {
        const result = await deleteStep(client, provider, project, step, wave.map(item => item.id));
        remaining.push(...result.remaining);
        lastError = result.lastError || lastError;
      }
      const remainingIds = new Set(remaining.map(item => item.id));
      deletedNames.push(...items.filter(item => !remainingIds.has(item.id)).map(displayName));
      deletedIdsNames.push(...items.filter(item => !remainingIds.has(item.id) && item.name).map(item => item.name));
      if (remaining.length > 0) {
        failures.push({ step, remaining, lastError });
        stdout.write(`${color.red}❌ ${step.label} ${remaining.length}개가 남았습니다.${lastError ? ` ${lastError}` : ''}${color.reset}\n`);
      } else {
        stdout.write(`${color.green}✅ ${step.label} 삭제 완료${color.reset}\n`);
      }
    } catch (error) {
      failures.push({ step, remaining: items, lastError: errorText(error) });
      stdout.write(`${color.red}❌ ${step.label} 삭제 확인 실패: ${errorText(error)}${color.reset}\n`);
    }
  }

  const removedIds = removeDeletedNames(rootDir, deletedIdsNames);
  stdout.write(`\n삭제 ${deletedNames.length}개 / 남음 ${failures.reduce((sum, failure) => sum + failure.remaining.length, 0)}개 / ids.env 정리 ${removedIds}줄\n`);
  for (const { step, remaining } of failures) {
    stdout.write(`  ${color.red}${step.label}: ${remaining.map(displayName).join(', ')}${color.reset}\n`);
  }
}

/** 후보 조회부터 삭제까지. 후보 화면에서 b를 누르면 BACK을 돌려줘 이름 입력으로 돌아간다. */
async function cleanupByPrefix(input, showTitle, title, env, rootDir, prefix) {
  const { withContrabassProject } = await import('./api-config.mjs');
  return withContrabassProject(env.values, async (firstClient, provider, project, relogin) => {
    const client = createSessionClient(firstClient, relogin);
    // 한 종류 조회가 실패해도 나머지는 진행한다. 인스턴스 스냅샷 목록에 테스트 이미지가 섞여도 지우지 않는다.
    const testImageName = env.values.IMAGE_NAME?.trim();
    const groups = [];
    for (const step of CLEANUP_STEPS) {
      try {
        const found = await listMatching(client, provider, project, step, prefix);
        const items = found.filter(item => !(step.label === '인스턴스 스냅샷' && item.name === testImageName));
        groups.push({ step, items });
      } catch (error) {
        groups.push({ step, items: [], listError: errorText(error) });
      }
    }
    await addAttachedVolumes(client, provider, project, groups);
    await addVolumeDependents(client, provider, project, groups);
    await moveBlockedCandidates(client, provider, project, groups);

    while (true) {
      const total = await selectExclusions(input, showTitle, title, client, provider, project, prefix, groups);
      if (total === BACK) return BACK;
      if (total === 0) {
        stdout.write(`\n삭제할 대상이 없습니다.\n`);
        return undefined;
      }
      stdout.write(`\n${color.red}위 ${total}개를 삭제합니다. 되돌릴 수 없습니다.${color.reset}\n`);
      // Enter로 바로 삭제한다(사용자 요청). b는 뒤로, 그 밖의 입력은 취소.
      const confirm = (await input.question('Enter: 삭제 진행 / b: 뒤로 / 그 밖의 입력: 취소 ')).trim();
      if (confirm.toLowerCase() === 'b') continue;
      if (confirm) {
        stdout.write('\n취소했습니다. 아무것도 지우지 않았습니다.\n');
        return undefined;
      }
      await runCleanup(rootDir, client, provider, project, groups);
      return undefined;
    }
  });
}

/** 런처 메뉴 [c]. 후보를 보여 주고 사용자가 Enter를 누르면 삭제한다. */
export async function promptContrabassResourceCleanup(input, showTitle, env, rootDir, title) {
  let defaultPrefix = env.values.RESOURCE_PREFIX?.trim() ?? '';
  let message = '';
  while (true) {
    showTitle();
    stdout.write(`\n▶ ${title}\n\n`);
    stdout.write(`${color.yellow}※ 이름이 입력한 값으로 시작하는 자원을 ${env.values.PROJECT_NAME || '현재'} 프로젝트에서 지웁니다.\n`);
    stdout.write('  삭제 안 하는 자원: 이미지, Swift 컨테이너, 프로젝트\n');
    stdout.write(`  다른 사용자가 만든 자원이라도 이름이 입력한 값으로 시작하면 전부 삭제 후보로 표시됩니다. 목록을 꼭 확인하세요.${color.reset}\n\n`);
    if (message) stdout.write(`${color.red}${message}${color.reset}\n\n`);
    message = '';

    // "[bqajh]"가 입력값처럼 보여 헷갈린다는 의견(2026-11-30) → 선택지를 표처럼 한눈에 보이게 안내.
    const keys = defaultPrefix ? 'Enter: 셋팅값 사용 · b: 뒤로' : 'b: 뒤로';
    stdout.write(defaultPrefix
      ? `현재 셋팅되어 있는 값: ${color.magenta}${defaultPrefix}${color.reset}  ${color.dim}(${keys})${color.reset}\n`
      : `${color.dim}(${keys})${color.reset}\n`);
    const answer = (await input.question(`${color.cyan}수동 입력 ›${color.reset} `)).trim();
    if (answer.toLowerCase() === 'b') return;
    const prefix = answer || defaultPrefix;
    // 글자 수 제한은 없다. 빈 값은 프로젝트의 모든 자원이 후보가 되므로 막는다.
    if (!prefix) {
      message = '❌ 이름 시작 값을 입력해 주세요.';
      continue;
    }

    stdout.write('\n 🔑 삭제 후보를 조회합니다...\n');
    try {
      const result = await cleanupByPrefix(input, showTitle, title, env, rootDir, prefix);
      if (result === BACK) {
        defaultPrefix = prefix;
        continue;
      }
    } catch (error) {
      stdout.write(`\n${color.red}❌ 잔여 리소스 삭제 실패: ${errorText(error)}${color.reset}\n`);
    }
    await input.question('\n[Enter] 돌아가기');
    return;
  }
}
