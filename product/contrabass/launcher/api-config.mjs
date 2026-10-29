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
  CONTRABASS_API_ENV_TOTAL,
  color,
  line,
  printEnvPromptGuide,
  printEnvPromptItem,
} from '../../../common/utils/ui.mjs';
import {
  ContrabassResourceClient,
  readBootFactoryAccessToken,
  waitForBootFactoryAccessToken,
} from '../support/api-response.mts';
import {
  askBlockMigration,
  askMigrationTargetHost,
} from './migration-config.mjs';
import {
  LOGIN_UI_TIMEOUT,
  prepareLoginScreen,
} from '../../../common/login/login-page.mjs';

const BOOTFACTORY_LOGIN_TIMEOUT = LOGIN_UI_TIMEOUT;
const LOGIN_PREPARE_ATTEMPTS = 3;

function bootFactoryLaunchOptions(env) {
  const proxyServer = process.env.PW_PROXY_SERVER
    || env.values.PW_PROXY_SERVER
    || '';
  const args = [];

  if (process.env.PW_HEADLESS === '1') {
    args.push('--disable-dev-shm-usage', '--disable-gpu');
    if (process.env.PW_NO_SANDBOX === '1') {
      args.push('--no-sandbox', '--disable-setuid-sandbox');
    }
  }

  if (proxyServer) {
    // Playwright 가 넣는 규칙은 따옴표 때문에 Chromium 이 해석하지 못합니다.
    // 뒤에 둔 이 값이 그 규칙을 덮어씁니다.
    args.push('--host-resolver-rules=MAP * ~NOTFOUND , EXCLUDE 127.0.0.1');
  }

  return {
    headless: true,
    args,
    ...(proxyServer
      ? { proxy: { server: proxyServer, bypass: '127.0.0.1,localhost' } }
      : {}),
  };
}

const PRECONDITION_VOLUME_TYPE = {
  id: '__PRECONDITION__',
  name: '사전조건에서 생성한 볼륨 타입 사용',
};

function isDefaultVolumeType(resource) {
  return resource.name.replaceAll('*', '').replaceAll('_', '').trim().toLowerCase() === 'default';
}

function resourceChoiceLabels(resources, showIds = false) {
  const nameCounts = resources.reduce((counts, resource) => {
    counts.set(resource.name, (counts.get(resource.name) ?? 0) + 1);
    return counts;
  }, new Map());

  const maxNameWidth = Math.max(...resources.map(resource => resource.name.length));
  return resources.map(resource => {
    if (resource.id === PRECONDITION_VOLUME_TYPE.id) return resource.name;
    if (showIds) return `${resource.name.padEnd(maxNameWidth)}  (${resource.id})`;
    return nameCounts.get(resource.name) > 1
      ? `${resource.name} (${resource.id})`
      : resource.name;
  });
}

function buildPendingEnvValues(selections) {
  const pending = {};
  const changedKeys = new Set();

  const apply = (key, value) => {
    pending[key] = value;
    changedKeys.add(key);
  };

  if (selections.provider) {
    apply('TEST_PROVIDER_NAME', selections.provider.name);
  }

  if (selections.project) {
    apply('TEST_PROJECT_NAME', selections.project.name);
  }

  if (selections.image) {
    apply('TEST_IMAGE_NAME', selections.image.name);
  }

  if (selections.volumeType) {
    apply(
      'TEST_VOLUME_TYPE_NAME',
      selections.volumeType.id === PRECONDITION_VOLUME_TYPE.id
        ? ''
        : selections.volumeType.name,
    );
  }

  if (selections.storageProtocol) {
    apply(
      'TEST_STORAGE_BACKEND_NAME',
      selections.storageProtocol.id,
    );
  }

  return {
    pending,
    changedKeys,
  };
}

function buildMigrationPendingEnvValues(selections) {
  const pending = {};
  const changedKeys = new Set();

  if (selections.migrationTargetHost !== undefined) {
    pending.PW_MIGRATION_TARGET_HOST = selections.migrationTargetHost;
    changedKeys.add('PW_MIGRATION_TARGET_HOST');
  }

  if (selections.migrationBlock !== undefined) {
    pending.PW_MIGRATION_BLOCK = selections.migrationBlock;
    changedKeys.add('PW_MIGRATION_BLOCK');
  }

  return {
    pending,
    changedKeys,
  };
}

async function resolveContrabassProject(resourceClient, envValues) {
  const providers = await resourceClient.listProviders();
  const providerName = envValues.TEST_PROVIDER_NAME?.trim();
  const provider = providerName
    ? providers.find(candidate => candidate.name === providerName)
    : providers.length === 1 ? providers[0] : undefined;
  if (!provider) {
    throw new Error(
      `[Contrabass 환경설정] 다중 마이그레이션 설정에 필요한 공급자(TEST_PROVIDER_NAME)가 없습니다. 검증 환경 설정을 먼저 진행해 주세요.`,
    );
  }

  const projects = await resourceClient.listProjects(provider);
  const projectName = envValues.TEST_PROJECT_NAME?.trim();
  const project = projects.find(candidate => candidate.name === projectName);
  if (!project) {
    throw new Error(
      `[Contrabass 환경설정] TEST_PROJECT_NAME=${projectName ?? ''} 프로젝트를 찾지 못했습니다. 검증 환경 설정을 먼저 진행해 주세요.`,
    );
  }

  return {
    provider,
    project,
  };
}

async function selectResource(
  input,
  resources,
  {
    stepIndex,
    stepLabel,
    envKey,
    displayEnvState,
    selections,
    envValues,
    currentValue,
    showIds = false,
    notice,
  },
) {
  if (resources.length === 0) {
    throw new Error(
      `[Contrabass 환경설정] 조회된 ${stepLabel} 항목이 없습니다. 대상 환경의 권한과 리소스를 확인해 주세요.`,
    );
  }

  const labels = resourceChoiceLabels(resources, showIds);
  const { pending } = buildPendingEnvValues(selections);
  const resolvedCurrentValue = currentValue ?? pending[envKey] ?? envValues[envKey] ?? '';
  const currentResourceIndex = resources.findIndex(resource => (
    resource.id === resolvedCurrentValue || resource.name === resolvedCurrentValue
  ));
  const defaultChoice = currentResourceIndex >= 0
    ? labels[currentResourceIndex]
    : undefined;
  const choice = await select(input, labels, {
    showDivider: false,
    allowBackCommand: true,
    allowQuit: true,
    defaultChoice,
    redraw: () => {
      const { pending: nextPending, changedKeys } = buildPendingEnvValues(
        selections,
      );
      displayEnvState?.(nextPending, changedKeys);
      if (notice) stdout.write(`\nℹ️ ${notice}\n`);
      printEnvPromptGuide('CONTRABASS', {
        quitAction: '취소',
      });
      printEnvPromptItem({
        index: stepIndex,
        total: CONTRABASS_API_ENV_TOTAL,
        key: stepLabel,
        value: nextPending[envKey]
          ?? (currentResourceIndex >= 0 ? resources[currentResourceIndex].name : envValues[envKey])
          ?? '',
      });
    },
  });

  if (choice === BACK || choice === QUIT) return choice;
  return resources[labels.indexOf(choice)];
}

async function authenticateBootFactory(
  page,
  {
    username,
    password,
    emailCode,
  },
) {
  const missingVariables = [
    !username && 'USERNAME',
    !password && 'PASSWORD',
  ].filter(Boolean);

  if (missingVariables.length > 0) {
    throw new Error(
      `.env 파일에 다음 값을 설정해 주세요: ${missingVariables.join(', ')}`,
    );
  }

  let usernameInput;
  let passwordInput;
  let lastPrepareError;
  for (let attempt = 1; attempt <= LOGIN_PREPARE_ATTEMPTS; attempt += 1) {
    try {
      await prepareLoginScreen(page, '한국어');
      if (!new URL(page.url()).pathname.includes('/login')) return;

      usernameInput = page.locator('input[name="username"]').first();
      passwordInput = page.locator('input[name="password"]').first();
      await usernameInput.waitFor({
        state: 'visible',
        timeout: BOOTFACTORY_LOGIN_TIMEOUT,
      });
      await passwordInput.waitFor({
        state: 'visible',
        timeout: BOOTFACTORY_LOGIN_TIMEOUT,
      });
      lastPrepareError = undefined;
      break;
    } catch (error) {
      lastPrepareError = error;
      if (attempt >= LOGIN_PREPARE_ATTEMPTS) break;
      stdout.write(
        `${color.yellow}[Contrabass 환경설정] 로그인 화면 준비 재시도 (${attempt + 1}/${LOGIN_PREPARE_ATTEMPTS})${color.reset}\n`,
      );
      await page.reload({
        waitUntil: 'load',
        timeout: BOOTFACTORY_LOGIN_TIMEOUT,
      }).catch(() => undefined);
    }
  }
  if (lastPrepareError) {
    throw lastPrepareError;
  }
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
  const passwordChangeText = page
    .getByText('비밀번호 변경', { exact: true })
    .first();

  await Promise.race([
    otpInput.waitFor({ state: 'visible', timeout: BOOTFACTORY_LOGIN_TIMEOUT }),
    passwordChangeText.waitFor({
      state: 'visible',
      timeout: BOOTFACTORY_LOGIN_TIMEOUT,
    }),
    waitForBootFactoryAccessToken(page, BOOTFACTORY_LOGIN_TIMEOUT),
    page.waitForURL(
      url => !url.pathname.includes('/login'),
      { timeout: BOOTFACTORY_LOGIN_TIMEOUT },
    ),
  ]).catch(() => {
    throw new Error(
      '[Contrabass 환경설정] BootFactory 로그인 결과를 확인하지 못했습니다.',
    );
  });

  if (await passwordChangeText.isVisible().catch(() => false)) {
    await page.getByRole('button', { name: '취소' }).first().click();
    await otpInput.waitFor({
      state: 'visible',
      timeout: BOOTFACTORY_LOGIN_TIMEOUT,
    });
  }

  if (await otpInput.isVisible().catch(() => false)) {
    if (!emailCode) {
      throw new Error(
        '이메일 인증이 필요합니다. .env 파일에 BF_EMAIL_CODE를 설정해 주세요.',
      );
    }
    await otpInput.fill(emailCode);
    await otpInput.press('Enter');
  }

  await waitForBootFactoryAccessToken(page, BOOTFACTORY_LOGIN_TIMEOUT);
}

/**
 * .env의 공급자(TEST_PROVIDER_NAME, 없으면 유일한 공급자)·프로젝트(TEST_PROJECT_NAME) 기준으로
 * 사용 가능한 컴퓨트 호스트 이름을 조회한다.
 * INT-CON-047 다중 마이그레이션 이동 호스트 선택에 쓴다.
 */
export async function listContrabassComputeHosts(envValues) {
  return withContrabassProject(envValues, async (client, provider, project) => (
    (await client.listComputeHosts(provider, project)).map(host => host.name)
  ));
}

/** 같은 기준으로 컴퓨트 호스트 이름과 실행 중 VM 수를 조회한다. INT-CON-048 유지보수 모드에서 쓴다. */
export async function listContrabassComputeHostDetails(envValues) {
  return withContrabassProject(envValues, async (client, provider, project) => (
    (await client.listComputeHosts(provider, project)).map(host => ({
      name: host.name,
      runningVms: host.runningVms,
    }))
  ));
}

/**
 * 지정한 호스트에 있는 인스턴스를 전체 프로젝트 기준으로 조회한다. INT-CON-048 VM별 블록 마이그레이션 선택에 쓴다.
 * 인스턴스 목록 API는 프로젝트 헤더 기준으로만 응답하고(빈 값이면 0개), 프로젝트 없이 부르면 400이 난다.
 * 그래서 공급자의 조회 가능한 프로젝트마다 불러 ID로 중복을 빼고 합친다.
 * 반환: { servers: [{ name, status, tenantName }], failedProjects: [프로젝트 이름] }
 */
export async function listContrabassServersOnHost(envValues, hostName) {
  return withContrabassProject(envValues, async (client, provider) => {
    const byId = new Map();
    const failedProjects = [];
    for (const project of await client.listProjects(provider)) {
      try {
        for (const server of await client.listServersOnHost(provider, hostName, project)) {
          if (!byId.has(server.id)) byId.set(server.id, server);
        }
      } catch {
        failedProjects.push(project.name);
      }
    }
    return {
      failedProjects,
      servers: [...byId.values()]
        .sort((left, right) => left.name.localeCompare(right.name))
        .map(server => ({ name: server.name, status: server.status, tenantName: server.tenantName })),
    };
  });
}

/** 같은 기준으로 호스트 그룹 이름과 소속 호스트를 조회한다. INT-CON-049 최적배치에서 쓴다. */
export async function listContrabassHostGroups(envValues) {
  return withContrabassProject(envValues, async (client, provider, project) => (
    (await client.listHostGroups(provider, project)).map(group => ({ name: group.name, hosts: group.hosts }))
  ));
}

/** 같은 기준으로 HA 설정(Masakari 세그먼트) 이름을 조회한다. INT-CON-054에서 쓴다. */
export async function listContrabassMasakariSegments(envValues) {
  return withContrabassProject(envValues, async (client, provider, project) => (
    (await client.listMasakariSegments(provider, project)).map(segment => segment.name)
  ));
}

/** BootFactory 로그인 후 .env의 공급자·프로젝트를 찾아 API 조회 함수를 실행한다. */
async function withContrabassProject(envValues, run) {
  const browser = await chromium.launch({ headless: true });
  try {
    const context = await browser.newContext({
      baseURL: envValues.BASE_URL,
      ignoreHTTPSErrors: true,
      locale: 'ko-KR',
    });
    const page = await context.newPage();
    await authenticateBootFactory(page, {
      username: envValues.USERNAME,
      password: envValues.PASSWORD,
      emailCode: envValues.BF_EMAIL_CODE,
    });
    const client = new ContrabassResourceClient(
      context.request,
      await readBootFactoryAccessToken(page),
    );
    const providers = await client.listProviders();
    const providerName = envValues.TEST_PROVIDER_NAME?.trim();
    const provider = providerName
      ? providers.find(candidate => candidate.name === providerName)
      : providers.length === 1 ? providers[0] : undefined;
    if (!provider) {
      throw new Error(
        `[Contrabass API] 조회할 공급자를 정하지 못했습니다. TEST_PROVIDER_NAME=${providerName ?? ''} / 공급자: ${providers.map(candidate => candidate.name).join(', ')}`,
      );
    }
    const projects = await client.listProjects(provider);
    const projectName = envValues.TEST_PROJECT_NAME?.trim();
    const project = projects.find(candidate => candidate.name === projectName);
    if (!project) {
      throw new Error(
        `[Contrabass API] TEST_PROJECT_NAME=${projectName ?? ''} 프로젝트를 ${provider.name} 공급자에서 찾지 못했습니다.`,
      );
    }
    return await run(client, provider, project);
  } finally {
    await browser.close();
  }
}

export async function configureContrabassFromApi(
  input,
  env,
  displayEnvState,
) {
  const browser = await chromium.launch(bootFactoryLaunchOptions(env));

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
    await authenticateBootFactory(page, {
      username: env.values.USERNAME,
      password: env.values.PASSWORD,
      emailCode: env.values.BF_EMAIL_CODE,
    });
    const accessToken = await readBootFactoryAccessToken(page);
    const resourceClient = new ContrabassResourceClient(
      context.request,
      accessToken,
    );
    const providers = await resourceClient.listProviders();

    providerLoop: while (true) {
      const selections = {};
      const provider = await selectResource(input, providers, {
        stepIndex: 1,
        stepLabel: '공급자',
        envKey: 'TEST_PROVIDER_NAME',
        displayEnvState,
        selections,
        envValues: env.values,
      });
      if (provider === QUIT) return QUIT;
      if (provider === BACK) return BACK;
      selections.provider = provider;

      const projects = await resourceClient.listProjects(provider);

      projectLoop: while (true) {
        const project = await selectResource(input, projects, {
          stepIndex: 2,
          stepLabel: '프로젝트',
          envKey: 'TEST_PROJECT_NAME',
          displayEnvState,
          selections,
          envValues: env.values,
        });
        if (project === QUIT) return QUIT;
        if (project === BACK) continue providerLoop;
        selections.project = project;
        delete selections.image;
        delete selections.volumeType;
        delete selections.storageProtocol;

        await resourceClient.setFirstPage(provider, project);
        const startScreenNotice = `시작 화면이 ${provider.name} - ${project.name} 으로 변경되었습니다.`;

        const images = await resourceClient.listImages(provider, project);

        imageLoop: while (true) {
          const image = await selectResource(input, images, {
            stepIndex: 3,
            stepLabel: '이미지',
            envKey: 'TEST_IMAGE_NAME',
            displayEnvState,
            selections,
            envValues: env.values,
            notice: startScreenNotice,
          });
          if (image === QUIT) return QUIT;
          if (image === BACK) {
            delete selections.project;
            delete selections.image;
            delete selections.volumeType;
            delete selections.storageProtocol;
            continue projectLoop;
          }
          selections.image = image;
          delete selections.volumeType;
          delete selections.storageProtocol;

          const volumeTypes = [
            ...await resourceClient.listVolumeTypes(provider, project),
            PRECONDITION_VOLUME_TYPE,
          ];

          volumeTypeLoop: while (true) {
            const configuredVolumeTypeName = env.values.TEST_VOLUME_TYPE_NAME?.trim();
            const configuredVolumeType = !configuredVolumeTypeName
              ? PRECONDITION_VOLUME_TYPE.id
              : isDefaultVolumeType({ name: configuredVolumeTypeName })
                ? volumeTypes.find(isDefaultVolumeType)?.id
                : configuredVolumeTypeName;
            const volumeType = await selectResource(input, volumeTypes, {
              stepIndex: 4,
              stepLabel: '볼륨 타입',
              envKey: 'TEST_VOLUME_TYPE_NAME',
              displayEnvState,
              selections,
              envValues: env.values,
              currentValue: configuredVolumeType,
              showIds: true,
            });
            if (volumeType === QUIT) return QUIT;
            if (volumeType === BACK) {
              delete selections.image;
              delete selections.volumeType;
              delete selections.storageProtocol;
              continue imageLoop;
            }
            selections.volumeType = volumeType;
            delete selections.storageProtocol;

            const storageBackendOptions = await resourceClient
              .listStorageBackends(project);
            const selectedStorageProtocol = await selectResource(
              input,
              storageBackendOptions,
              {
                stepIndex: 5,
                stepLabel: '스토리지',
                envKey: 'TEST_STORAGE_BACKEND_NAME',
                displayEnvState,
                selections,
                envValues: env.values,
                notice: '선택한 스토리지 백엔드는 새로 생성하는 볼륨 타입에만 적용됩니다.',
              },
            );
            if (selectedStorageProtocol === QUIT) return QUIT;
            if (selectedStorageProtocol === BACK) {
              delete selections.volumeType;
              delete selections.storageProtocol;
              continue volumeTypeLoop;
            }

            return {
              TEST_PROVIDER_NAME: provider.name,
              TEST_PROJECT_NAME: project.name,
              TEST_IMAGE_NAME: image.name,
              TEST_VOLUME_TYPE_NAME: volumeType.id === PRECONDITION_VOLUME_TYPE.id
                ? ''
                : volumeType.name,
              TEST_STORAGE_BACKEND_NAME: selectedStorageProtocol.id,
            };
          }
        }
      }
    }
  } finally {
    await browser.close();
  }
}

/** 테스트 환경 — INT-CON-047 다중 마이그레이션(호스트·블록) API 설정 (2단계). */
export async function configureContrabassMigrationFromApi(
  input,
  env,
  displayEnvState,
  {
    stepTotal,
  } = {},
) {
  const browser = await chromium.launch(bootFactoryLaunchOptions(env));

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
    await authenticateBootFactory(page, {
      username: env.values.USERNAME,
      password: env.values.PASSWORD,
      emailCode: env.values.BF_EMAIL_CODE,
    });
    const accessToken = await readBootFactoryAccessToken(page);
    const resourceClient = new ContrabassResourceClient(
      context.request,
      accessToken,
    );
    const { provider, project } = await resolveContrabassProject(
      resourceClient,
      env.values,
    );
    await resourceClient.setFirstPage(provider, project);

    const selections = {};

    migrationLoop: while (true) {
      let hosts = [];
      try {
        hosts = (await resourceClient.listComputeHosts(provider, project))
          .map(host => host.name);
      } catch (error) {
        stdout.write(
          `\n${color.yellow}ℹ️ 호스트 목록을 조회하지 못해 자동 선택만 가능합니다: ${error instanceof Error ? error.message : String(error)}${color.reset}\n`,
        );
        await input.question('[Enter] 계속 진행');
      }

      const hostAnswer = await askMigrationTargetHost(input, {
        displayEnvState,
        selections,
        envValues: env.values,
        hosts,
        buildPendingEnvValues: buildMigrationPendingEnvValues,
        stepIndex: 1,
        total: stepTotal,
      });
      if (hostAnswer === QUIT) return QUIT;
      if (hostAnswer === BACK) return BACK;
      selections.migrationTargetHost = hostAnswer.PW_MIGRATION_TARGET_HOST;

      const blockAnswer = await askBlockMigration(input, {
        displayEnvState,
        selections,
        envValues: env.values,
        buildPendingEnvValues: buildMigrationPendingEnvValues,
        stepIndex: 2,
        total: stepTotal,
      });
      if (blockAnswer === QUIT) return QUIT;
      if (blockAnswer === BACK) {
        delete selections.migrationTargetHost;
        continue migrationLoop;
      }
      selections.migrationBlock = blockAnswer.PW_MIGRATION_BLOCK;

      return {
        PW_MIGRATION_TARGET_HOST: selections.migrationTargetHost,
        PW_MIGRATION_BLOCK: selections.migrationBlock,
      };
    }
  } finally {
    await browser.close();
  }
}
