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
  printEnvPromptGuide,
} from '../../../common/utils/ui.mjs';
import {
  ContrabassResourceClient,
  readBootFactoryAccessToken,
  waitForBootFactoryAccessToken,
} from '../support/api-response.mts';

const BOOTFACTORY_LOGIN_TIMEOUT = 30_000;

function resourceChoiceLabels(resources) {
  const nameCounts = resources.reduce((counts, resource) => {
    counts.set(resource.name, (counts.get(resource.name) ?? 0) + 1);
    return counts;
  }, new Map());

  return resources.map(resource => (
    nameCounts.get(resource.name) > 1
      ? `${resource.name} (${resource.id})`
      : resource.name
  ));
}

function displaySelections(selections) {
  const entries = [
    ['공급자', selections.provider],
    ['프로젝트', selections.project],
    ['이미지', selections.image],
    ['스토리지 프로토콜', selections.storageProtocol],
  ].filter(([, resource]) => resource);

  if (entries.length === 0) return;

  stdout.write('\n📌 현재 선택\n\n');
  for (const [label, resource] of entries) {
    stdout.write(
      `  • ${label.padEnd(12)} : ${color.magenta}${resource.name}${color.reset}\n`,
    );
  }
}

async function selectResource(
  input,
  resources,
  {
    title,
    backLabel,
    redraw,
    selections,
    currentValue,
  },
) {
  if (resources.length === 0) {
    throw new Error(
      `[Contrabass 환경설정] 조회된 ${title} 항목이 없습니다. 대상 환경의 권한과 리소스를 확인해 주세요.`,
    );
  }

  const labels = resourceChoiceLabels(resources);
  const currentResourceIndex = resources.findIndex(resource => (
    resource.id === currentValue || resource.name === currentValue
  ));
  const defaultChoice = currentResourceIndex >= 0
    ? labels[currentResourceIndex]
    : undefined;
  const choice = await select(input, labels, {
    backLabel,
    allowBackCommand: true,
    allowQuit: true,
    defaultChoice,
    redraw: () => {
      redraw?.();
      stdout.write(`\n▶ ${title} 선택\n`);
      displaySelections(selections);
      printEnvPromptGuide(`CONTRABASS ${title}`);
      stdout.write(
        defaultChoice
          ? `현재 ${title}: ${color.magenta}${resources[currentResourceIndex].name}${color.reset}\n`
          : `현재 ${title}: ${color.dim}(API 목록에 현재값 없음)${color.reset}\n`,
      );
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

  try {
    await page.goto('/login', {
      waitUntil: 'domcontentloaded',
      timeout: BOOTFACTORY_LOGIN_TIMEOUT,
    });
  } catch (error) {
    if (new URL(page.url()).pathname.includes('/login')) throw error;
  }

  if (!new URL(page.url()).pathname.includes('/login')) return;

  const usernameInput = page.locator('input[name="username"]').first();
  const passwordInput = page.locator('input[name="password"]').first();
  await usernameInput.waitFor({
    state: 'visible',
    timeout: BOOTFACTORY_LOGIN_TIMEOUT,
  });
  await passwordInput.waitFor({
    state: 'visible',
    timeout: BOOTFACTORY_LOGIN_TIMEOUT,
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

export async function configureContrabassFromApi(
  input,
  env,
  redraw,
) {
  const browser = await chromium.launch({ headless: true });

  try {
    redraw?.();
    stdout.write('\n▶ CONTRABASS API 환경설정\n\n');
    stdout.write('🔑 BootFactory 로그인 및 API 세션을 준비합니다...\n');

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
        title: '공급자',
        backLabel: 'CONTRABASS 환경설정으로 돌아가기',
        redraw,
        selections,
        currentValue: env.values.TEST_PROVIDER_NAME,
      });
      if (provider === QUIT) return QUIT;
      if (provider === BACK) return BACK;
      selections.provider = provider;

      const projects = await resourceClient.listProjects(provider);

      projectLoop: while (true) {
        const project = await selectResource(input, projects, {
          title: '프로젝트',
          backLabel: '공급자 선택으로 돌아가기',
          redraw,
          selections,
          currentValue: env.values.TEST_PROJECT_NAME,
        });
        if (project === QUIT) return QUIT;
        if (project === BACK) continue providerLoop;
        selections.project = project;
        delete selections.image;
        delete selections.storageProtocol;

        const images = await resourceClient.listImages(provider, project);

        imageLoop: while (true) {
          const image = await selectResource(input, images, {
            title: '이미지',
            backLabel: '프로젝트 선택으로 돌아가기',
            redraw,
            selections,
            currentValue: env.values.TEST_IMAGE_NAME,
          });
          if (image === QUIT) return QUIT;
          if (image === BACK) {
            delete selections.project;
            delete selections.image;
            delete selections.storageProtocol;
            continue projectLoop;
          }
          selections.image = image;
          delete selections.storageProtocol;

          const storageBackendOptions = await resourceClient
            .listStorageBackends(project);

          storageProtocolLoop: while (true) {
            const selectedStorageProtocol = await selectResource(
              input,
              storageBackendOptions,
              {
                title: '스토리지 백엔드 프로토콜',
                backLabel: '이미지 선택으로 돌아가기',
                redraw,
                selections,
                currentValue: env.values.TEST_STORAGE_BACKEND_NAME,
              },
            );
            if (selectedStorageProtocol === QUIT) return QUIT;
            if (selectedStorageProtocol === BACK) {
              delete selections.image;
              delete selections.storageProtocol;
              continue imageLoop;
            }
            selections.storageProtocol = selectedStorageProtocol;

            const saveAction = await select(
              input,
              ['선택한 설정 저장'],
              {
                backLabel: '스토리지 백엔드 선택으로 돌아가기',
                allowBackCommand: true,
                allowQuit: true,
                redraw: () => {
                  redraw?.();
                  stdout.write('\n▶ CONTRABASS API 환경설정 확인\n');
                  displaySelections(selections);
                },
              },
            );
            if (saveAction === QUIT) return QUIT;
            if (saveAction === BACK) continue storageProtocolLoop;

            return {
              TEST_PROVIDER_NAME: provider.name,
              TEST_PROJECT_NAME: project.name,
              TEST_IMAGE_NAME: image.name,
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
