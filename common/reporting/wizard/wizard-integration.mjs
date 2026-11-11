import {
  stdout,
} from 'node:process';

import {
  BACK,
} from '../../utils/menu.mjs';
import {
  color,
} from '../../utils/ui.mjs';

import {
  generateIntegrationReport,
  resolveUniqueOutputPath,
} from '../integration/build-report.mjs';
import {
  MAIN_MENU,
  evidenceProgressPrinter,
  printEvidenceSummary,
  readChoice,
} from './wizard-cli.mjs';
import {
  screenCombinedProductPick,
  screenConfirm,
  screenEvidenceChoice,
  screenNetworks,
  screenProduct,
} from './wizard-pick.mjs';

export async function runIntegrationReportWizard({
  input,
  rootDir,
  redraw,
}) {
  const productMode = await screenProduct(input, redraw);

  if (productMode === BACK || productMode === MAIN_MENU) {
    return productMode;
  }

  let networks;
  let selectedMeta;

  while (true) {
    networks = await screenNetworks(input, redraw);

    if (networks === BACK || networks === MAIN_MENU) {
      return networks;
    }

    selectedMeta = await screenCombinedProductPick(
      input,
      redraw,
      rootDir,
      productMode,
      networks,
    );

    if (selectedMeta === MAIN_MENU) {
      return selectedMeta;
    }

    if (selectedMeta === BACK) {
      continue;
    }

    break;
  }

  const includeEvidenceImages = await screenEvidenceChoice(input, redraw);

  if (includeEvidenceImages === BACK || includeEvidenceImages === MAIN_MENU) {
    return includeEvidenceImages;
  }

  const outputPath = await resolveUniqueOutputPath(
    rootDir,
    productMode,
  );

  const confirmed = await screenConfirm(
    input,
    redraw,
    {
      productMode,
      networks,
      selectedMeta,
      outputPath,
      includeEvidenceImages,
    },
  );

  if (confirmed === BACK || confirmed === MAIN_MENU) {
    return confirmed;
  }

  stdout.write(
    `\n${color.dim}통합 결과서 생성 중…${color.reset}\n`,
  );

  const progress = evidenceProgressPrinter();
  const result = await generateIntegrationReport({
    rootDir,
    outputPath,
    productMode,
    networkOrder: networks,
    selectedMeta,
    includeEvidenceImages,
    onEvidenceImage: progress.onImage,
  });

  progress.done();

  if (includeEvidenceImages) {
    printEvidenceSummary(result.evidence);
  }

  stdout.write(
    `\n${color.green}✅ 저장: ${result.outputPath}${color.reset}\n\n`,
  );

  await input.question('[Enter] 계속');

  return null;
}
