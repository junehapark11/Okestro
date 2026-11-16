// TC 증적 이미지 → 슬라이드 페이지·좌표 배치 (순수 함수, EMU 단위)

export const CAPTION_H = 190500;
const GAP = 114300;
const PAD = 57150;

/** 박스 안에 비율 유지로 맞추고 가운데 정렬 */
export function fitInBox(box, imgW, imgH) {
  const w = imgW > 0 ? imgW : 16;
  const h = imgH > 0 ? imgH : 9;
  const scale = Math.min(box.w / w, box.h / h);
  const cx = w * scale;
  const cy = h * scale;

  return {
    x: box.x + (box.w - cx) / 2,
    y: box.y + (box.h - cy) / 2,
    cx,
    cy,
  };
}

function inset(box, pad) {
  return {
    x: box.x + pad,
    y: box.y + pad,
    w: Math.max(0, box.w - pad * 2),
    h: Math.max(0, box.h - pad * 2),
  };
}

function chunk(list, size) {
  const out = [];

  for (let i = 0; i < list.length; i += size) {
    out.push(list.slice(i, i + size));
  }

  return out;
}

/** 이미지 + 아래 캡션 한 칸 */
function placeWithCaption(box, image, { alignTop = false } = {}) {
  const imageBox = {
    x: box.x,
    y: box.y,
    w: box.w,
    h: Math.max(0, box.h - CAPTION_H),
  };
  const pos = fitInBox(imageBox, image.width, image.height);

  if (alignTop) {
    pos.y = box.y;
  }

  return {
    image,
    ...pos,
    caption: {
      x: pos.x,
      y: pos.y + pos.cy,
      cx: pos.cx,
      cy: CAPTION_H,
    },
  };
}

/** 가로로 n칸 (증적 전용 페이지 — 제목 바로 아래부터 위쪽 정렬) */
function rowHorizontal(box, images, slots = images.length) {
  const w = (box.w - GAP * (slots - 1)) / slots;

  return images.map((image, i) => placeWithCaption({
    x: box.x + i * (w + GAP),
    y: box.y + GAP,
    w,
    h: box.h - GAP,
  }, image, { alignTop: true }));
}

/**
 * 첫 페이지: 템플릿 증적 칸에 촬영 순서 1번째 1장
 * 이후 페이지: 나머지를 촬영 순서대로 2장씩
 * @param {object[]} images  { name, width, height, ... } (촬영 순서대로)
 * @param {{ cell: Box, body: Box }} geometry  cell=템플릿 증적 칸, body=증적 전용 페이지 영역
 * @returns {{ kind: 'template'|'evidence', items: object[] }[]}
 */
export function layoutEvidencePages(images, geometry) {
  const cell = inset(geometry.cell, PAD);

  if (images.length === 0) {
    return [{
      kind: 'template',
      items: [],
    }];
  }

  const pages = [{
    kind: 'template',
    items: [placeWithCaption(cell, images[0])],
  }];

  for (const group of chunk(images.slice(1), 2)) {
    pages.push({
      kind: 'evidence',
      items: rowHorizontal(geometry.body, group, group.length),
    });
  }

  return pages;
}