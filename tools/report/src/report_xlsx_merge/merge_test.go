package main

import (
	"archive/zip"
	"io"
	"reflect"
	"strings"
	"testing"

	"github.com/xuri/excelize/v2"
)

func TestIsProductSheetSeparatesContrabassAndCeph(t *testing.T) {
	tests := []struct {
		sheet   string
		product string
		want    bool
	}{
		{"2-1_테스트시나리오_CONTRABASS", "contrabass", true},
		{"2-1. 테스트시나리오_CONTRABASS", "contrabass", true},
		{"2-3_테스트시나리오_CONTRABASS SDS+", "contrabass", false},
		{"2-3. 테스트시나리오_SDS+", "contrabass", false},
		{"2-2_테스트시나리오_VIOLA", "viola", true},
		{"2-2. 테스트시나리오_VIOLA", "viola", true},
		{"2-3_테스트시나리오_CONTRABASS SDS+", "ceph", true},
		{"2-3. 테스트시나리오_SDS+", "ceph", true},
	}

	for _, tt := range tests {
		if got := isProductSheet(tt.sheet, tt.product); got != tt.want {
			t.Errorf("isProductSheet(%q, %q) = %v, want %v", tt.sheet, tt.product, got, tt.want)
		}
	}
}

func TestRemoveUnselectedProductSheets(t *testing.T) {
	f := excelize.NewFile()
	defaultSheet := f.GetSheetName(0)
	_ = f.SetSheetName(defaultSheet, "1. 요약")
	for _, sheet := range []string{
		"2-1_테스트시나리오_CONTRABASS",
		"2-2_테스트시나리오_VIOLA",
		"2-3_테스트시나리오_CONTRABASS SDS+",
	} {
		if _, err := f.NewSheet(sheet); err != nil {
			t.Fatal(err)
		}
	}

	sources := []productSource{{product: "contrabass", path: "contrabass.xlsx"}}
	if err := removeUnselectedProductSheets(f, sources); err != nil {
		t.Fatal(err)
	}

	want := []string{"1. 요약", "2-1_테스트시나리오_CONTRABASS"}
	if got := f.GetSheetList(); !reflect.DeepEqual(got, want) {
		t.Fatalf("remaining sheets = %v, want %v", got, want)
	}
}

func readZipEntry(t *testing.T, path, name string) string {
	t.Helper()
	reader, err := zip.OpenReader(path)
	if err != nil {
		t.Fatal(err)
	}
	defer func() { _ = reader.Close() }()
	for _, file := range reader.File {
		if file.Name != name {
			continue
		}
		rc, err := file.Open()
		if err != nil {
			t.Fatal(err)
		}
		body, err := io.ReadAll(rc)
		_ = rc.Close()
		if err != nil {
			t.Fatal(err)
		}
		return string(body)
	}
	t.Fatalf("zip entry not found: %s", name)
	return ""
}

func TestRemoveUnselectedSheetsFromRealTemplate(t *testing.T) {
	const template = "../../../../report/templates/Integration_Test_Result_Template.xlsx"
	f, err := excelize.OpenFile(template)
	if err != nil {
		t.Fatal(err)
	}
	defer func() { _ = f.Close() }()

	sources := []productSource{{product: "contrabass", path: "CONTRABASS_통합테스트결과서_통합.xlsx"}}
	if err := removeUnselectedProductSheets(f, sources); err != nil {
		t.Fatal(err)
	}
	for _, sheet := range f.GetSheetList() {
		if isProductSheet(sheet, "viola") || isProductSheet(sheet, "ceph") {
			t.Fatalf("unselected sheet remained in memory: %s; sheets=%v", sheet, f.GetSheetList())
		}
	}

	out := t.TempDir() + "/out.xlsx"
	if err := f.SaveAs(out); err != nil {
		t.Fatal(err)
	}
	if err := syncAppSheetTitles(out, f.GetSheetList()); err != nil {
		t.Fatal(err)
	}
	appXML := readZipEntry(t, out, "docProps/app.xml")
	for _, gone := range []string{"테스트시나리오_VIOLA", "테스트시나리오_SDS+"} {
		if strings.Contains(appXML, gone) {
			t.Fatalf("app.xml still lists removed sheet %s", gone)
		}
	}
	if !strings.Contains(appXML, "테스트시나리오_CONTRABASS") {
		t.Fatal("app.xml lost the selected CONTRABASS sheet")
	}
	saved, err := excelize.OpenFile(out)
	if err != nil {
		t.Fatal(err)
	}
	defer func() { _ = saved.Close() }()
	for _, sheet := range saved.GetSheetList() {
		if isProductSheet(sheet, "viola") || isProductSheet(sheet, "ceph") {
			t.Fatalf("unselected sheet remained after save: %s; sheets=%v", sheet, saved.GetSheetList())
		}
	}
}
