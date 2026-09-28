package main

import (
	"archive/zip"
	"bytes"
	"encoding/xml"
	"fmt"
	"io"
	"os"
	"regexp"
	"strings"

	"github.com/xuri/excelize/v2"
)

type productSource struct {
	product string
	path    string
}

func mergeProductSheet(dst, src *excelize.File, product, srcPath string) (string, error) {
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
	envFallback := envSlugFromProductXlsx(product, srcPath)

	if srcLayout.envCount > dstLayout.envCount {
		envNames := resolvedEnvHeaders(src, srcSheet, srcLayout, envFallback)
		if err := expandResultColumns(dst, dstSheet, envNames); err != nil {
			return "", err
		}
		dstLayout = detectSheetLayout(dst, dstSheet)
	} else {
		envNames := resolvedEnvHeaders(src, srcSheet, srcLayout, envFallback)
		for i := 0; i < srcLayout.envCount; i++ {
			if envNames[i] != "" {
				_ = setCell(dst, dstSheet, colResult+i, headerRow, envNames[i])
			}
		}
	}

	srcNote := srcLayout.noteCol
	dstNote := dstLayout.noteCol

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

		_, err = mergeProductSheet(dst, src, ps.product, ps.path)
		if err != nil {
			_ = src.Close()
			return fmt.Errorf("%s 시트 병합 실패: %w", ps.product, err)
		}

		_ = src.Close()
	}

	mergeAllSummaries(dst, sources)

	if err := removeUnselectedProductSheets(dst, sources); err != nil {
		return err
	}
	if err := prepareWorkbookForExcelRecalc(dst); err != nil {
		return err
	}
	remainingSheets := dst.GetSheetList()
	if err := dst.SaveAs(outputPath); err != nil {
		return fmt.Errorf("저장 실패 (Excel에서 열려 있으면 닫고 재시도): %s (%w)", outputPath, err)
	}
	if err := syncAppSheetTitles(outputPath, remainingSheets); err != nil {
		return err
	}
	return nil
}

func removeUnselectedProductSheets(dst *excelize.File, sources []productSource) error {
	selected := make(map[string]struct{}, len(sources))
	for _, ps := range sources {
		selected[ps.product] = struct{}{}
	}

	for _, product := range []string{"contrabass", "viola", "ceph"} {
		if _, ok := selected[product]; ok {
			continue
		}
		sheets := append([]string(nil), dst.GetSheetList()...)
		for _, sheet := range sheets {
			if !isProductSheet(sheet, product) {
				continue
			}
			if err := dst.DeleteSheet(sheet); err != nil {
				return fmt.Errorf("미취합 제품 시트 삭제 실패 (%s, %s): %w", product, sheet, err)
			}
		}
	}
	for _, sheet := range dst.GetSheetList() {
		for _, product := range []string{"contrabass", "viola", "ceph"} {
			if _, selected := selected[product]; selected || !isProductSheet(sheet, product) {
				continue
			}
			return fmt.Errorf("미취합 제품 시트가 남아 있음: %s", sheet)
		}
	}
	return nil
}

var (
	reAppSheetCount = regexp.MustCompile(`(<vt:lpstr>워크시트</vt:lpstr></vt:variant><vt:variant><vt:i4>)\d+(</vt:i4>)`)
	reAppSheetNames = regexp.MustCompile(`(?s)(<TitlesOfParts><vt:vector size=")\d+(" baseType="lpstr">).*?(</vt:vector></TitlesOfParts>)`)
)

// Excel은 docProps/app.xml의 시트 목록을 워크시트 탭과 별도로 보관한다.
// 시트 삭제 후 이 목록이 남으면 열 때 삭제된 시트가 다시 보일 수 있다.
func syncAppSheetTitles(path string, sheets []string) error {
	raw, err := os.ReadFile(path)
	if err != nil {
		return fmt.Errorf("결과서 시트 목록 정리 실패: %w", err)
	}
	reader, err := zip.NewReader(bytes.NewReader(raw), int64(len(raw)))
	if err != nil {
		return fmt.Errorf("결과서 시트 목록 정리 실패: %w", err)
	}

	var appXML []byte
	for _, file := range reader.File {
		if file.Name != "docProps/app.xml" {
			continue
		}
		rc, err := file.Open()
		if err != nil {
			return fmt.Errorf("결과서 시트 목록 정리 실패: %w", err)
		}
		appXML, err = io.ReadAll(rc)
		_ = rc.Close()
		if err != nil {
			return fmt.Errorf("결과서 시트 목록 정리 실패: %w", err)
		}
		break
	}
	if len(appXML) == 0 {
		return nil
	}

	if !bytes.Contains(appXML, []byte("<TitlesOfParts>")) {
		return nil
	}
	names := make([]string, len(sheets))
	for i, sheet := range sheets {
		var escaped bytes.Buffer
		_ = xml.EscapeText(&escaped, []byte(sheet))
		names[i] = "<vt:lpstr>" + escaped.String() + "</vt:lpstr>"
	}
	titleBlock := fmt.Sprintf("<TitlesOfParts><vt:vector size=\"%d\" baseType=\"lpstr\">%s</vt:vector></TitlesOfParts>", len(sheets), strings.Join(names, ""))
	updated := reAppSheetCount.ReplaceAll(appXML, []byte(fmt.Sprintf("${1}%d${2}", len(sheets))))
	updated = reAppSheetNames.ReplaceAll(updated, []byte("${1}"+fmt.Sprint(len(sheets))+"${2}"+strings.Join(names, "")+"${3}"))
	if !bytes.Contains(updated, []byte(titleBlock)) {
		return fmt.Errorf("결과서 시트 목록을 정리하지 못했습니다")
	}
	if bytes.Equal(updated, appXML) {
		return nil
	}

	tmp := path + ".tmp"
	out, err := os.Create(tmp)
	if err != nil {
		return fmt.Errorf("결과서 시트 목록 정리 실패: %w", err)
	}
	zw := zip.NewWriter(out)
	for _, file := range reader.File {
		w, err := zw.Create(file.Name)
		if err != nil {
			_ = zw.Close()
			_ = out.Close()
			_ = os.Remove(tmp)
			return fmt.Errorf("결과서 시트 목록 정리 실패: %w", err)
		}
		if file.Name == "docProps/app.xml" {
			if _, err := w.Write(updated); err != nil {
				_ = zw.Close()
				_ = out.Close()
				_ = os.Remove(tmp)
				return fmt.Errorf("결과서 시트 목록 정리 실패: %w", err)
			}
			continue
		}
		rc, err := file.Open()
		if err != nil {
			_ = zw.Close()
			_ = out.Close()
			_ = os.Remove(tmp)
			return fmt.Errorf("결과서 시트 목록 정리 실패: %w", err)
		}
		_, copyErr := io.Copy(w, rc)
		_ = rc.Close()
		if copyErr != nil {
			_ = zw.Close()
			_ = out.Close()
			_ = os.Remove(tmp)
			return fmt.Errorf("결과서 시트 목록 정리 실패: %w", copyErr)
		}
	}
	if err := zw.Close(); err != nil {
		_ = out.Close()
		_ = os.Remove(tmp)
		return fmt.Errorf("결과서 시트 목록 정리 실패: %w", err)
	}
	if err := out.Close(); err != nil {
		_ = os.Remove(tmp)
		return fmt.Errorf("결과서 시트 목록 정리 실패: %w", err)
	}
	if err := os.Remove(path); err != nil {
		_ = os.Remove(tmp)
		return fmt.Errorf("결과서 시트 목록 정리 실패 (Excel에서 열려 있으면 닫고 재시도): %w", err)
	}
	if err := os.Rename(tmp, path); err != nil {
		return fmt.Errorf("결과서 시트 목록 정리 실패 (Excel에서 열려 있으면 닫고 재시도): %w", err)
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
