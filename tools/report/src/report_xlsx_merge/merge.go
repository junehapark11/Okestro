package main

import (
	"fmt"
	"strings"

	"github.com/xuri/excelize/v2"
)

type productSource struct {
	product string
	path    string
}

func mergeProductSheet(dst, src *excelize.File, product string) (string, error) {
	srcSheet, err := findProductSheet(src, product)
	if err != nil {
		return "", err
	}
	dstSheet, err := findProductSheet(dst, product)
	if err != nil {
		return "", err
	}

	srcLayout := detectSheetLayout(src, srcSheet)
	dstLayout := detectSheetLayout(dst, dstSheet)

	if srcLayout.envCount > dstLayout.envCount {
		envNames := readEnvHeadersFromLayout(src, srcSheet, srcLayout)
		if err := expandResultColumns(dst, dstSheet, envNames); err != nil {
			return "", err
		}
		dstLayout = detectSheetLayout(dst, dstSheet)
	} else if srcLayout.envCount > 1 && dstLayout.envCount >= srcLayout.envCount {
		for i := 0; i < srcLayout.envCount; i++ {
			name := getCellContent(src, srcSheet, colResult+i, headerRow)
			if name != "" {
				_ = setCell(dst, dstSheet, colResult+i, headerRow, name)
			}
		}
	}

	srcNote := srcLayout.noteCol
	dstNote := dstLayout.noteCol
	if srcLayout.envCount > dstLayout.envCount {
		dstNote = noteColumn(srcLayout.envCount)
	}

	tcIndex, err := buildTCRowIndex(dst, dstSheet)
	if err != nil {
		return "", err
	}

	for tc, dstRow := range tcIndex {
		srcRow, ok := lookupTCRow(src, srcSheet, tc)
		if !ok {
			continue
		}

		dateVal := getCellContent(src, srcSheet, colDate, srcRow)
		if err := setCell(dst, dstSheet, colDate, dstRow, dateVal); err != nil {
			return "", err
		}

		for i := 0; i < srcLayout.envCount; i++ {
			res := getCellContent(src, srcSheet, colResult+i, srcRow)
			if err := setCell(dst, dstSheet, colResult+i, dstRow, res); err != nil {
				return "", err
			}
		}

		note := getCellContent(src, srcSheet, srcNote, srcRow)
		if err := setCell(dst, dstSheet, dstNote, dstRow, note); err != nil {
			return "", err
		}
	}

	if err := syncProductSheetPresentation(src, dst, srcSheet, dstSheet, srcLayout); err != nil {
		return "", fmt.Errorf("시트 서식 동기화 실패: %w", err)
	}

	return dstSheet, nil
}

func lookupTCRow(f *excelize.File, sheet, tc string) (int, bool) {
	idx, err := buildTCRowIndex(f, sheet)
	if err != nil {
		return 0, false
	}
	row, ok := idx[tc]
	return row, ok
}

func mergeWorkbooks(templatePath, outputPath string, sources []productSource) error {
	dst, err := excelize.OpenFile(templatePath)
	if err != nil {
		return fmt.Errorf("템플릿 열기 실패: %w", err)
	}
	defer func() { _ = dst.Close() }()

	for _, ps := range sources {
		src, err := excelize.OpenFile(ps.path)
		if err != nil {
			return fmt.Errorf("소스 xlsx 열기 실패 (%s): %w", ps.path, err)
		}

		_, err = mergeProductSheet(dst, src, ps.product)
		if err != nil {
			_ = src.Close()
			return fmt.Errorf("%s 시트 병합 실패: %w", ps.product, err)
		}

		_ = src.Close()
	}

	mergeAllSummaries(dst, sources)

	if err := prepareWorkbookForExcelRecalc(dst); err != nil {
		return err
	}
	if err := dst.SaveAs(outputPath); err != nil {
		return fmt.Errorf("저장 실패 (Excel에서 열려 있으면 닫고 재시도): %s (%w)", outputPath, err)
	}
	return nil
}

func validateProduct(product string) error {
	if _, ok := productSheetHints[product]; !ok {
		return fmt.Errorf("알 수 없는 product: %s (contrabass|viola|ceph)", product)
	}
	return nil
}

func parseProductXlsxArg(raw string) (productSource, error) {
	parts := strings.SplitN(raw, "=", 2)
	if len(parts) != 2 {
		return productSource{}, fmt.Errorf("잘못된 --xlsx 형식 (product=path): %s", raw)
	}
	product := strings.TrimSpace(strings.ToLower(parts[0]))
	path := strings.TrimSpace(parts[1])
	if err := validateProduct(product); err != nil {
		return productSource{}, err
	}
	if path == "" {
		return productSource{}, fmt.Errorf("xlsx 경로가 비어 있음: %s", raw)
	}
	return productSource{product: product, path: path}, nil
}
