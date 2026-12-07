package migrations

import (
	"os"
	"reflect"
	"sort"
	"strings"
	"testing"
)

// TestManifestMatchesDisk fails when a migration is added or removed without
// regenerating manifest_gen.go. The manifest is the binary's only knowledge of
// the schema it needs, so a stale one reintroduces exactly the failure it is
// meant to prevent: a release that starts against a schema it does not match.
func TestManifestMatchesDisk(t *testing.T) {
	const dir = "../../migrations"
	entries, err := os.ReadDir(dir)
	if err != nil {
		t.Skipf("migrations directory not available in this checkout: %v", err)
	}

	var onDisk []string
	for _, e := range entries {
		name := e.Name()
		if e.IsDir() || !strings.HasSuffix(name, ".up.sql") {
			continue
		}
		onDisk = append(onDisk, strings.TrimSuffix(name, ".up.sql"))
	}
	if len(onDisk) == 0 {
		t.Skip("no up migrations found on disk")
	}
	sort.Strings(onDisk)

	if !reflect.DeepEqual(expectedVersions, onDisk) {
		t.Fatalf("manifest_gen.go is out of date: %d versions compiled in, %d on disk "+
			"(newest compiled %q, newest on disk %q); run `go generate ./...` in server/internal/migrations",
			len(expectedVersions), len(onDisk), ExpectedNewest(), onDisk[len(onDisk)-1])
	}
}

func TestCompareExpected(t *testing.T) {
	if len(expectedVersions) == 0 {
		t.Skip("build compiled without a manifest")
	}
	newest := expectedVersions[len(expectedVersions)-1]

	if missing := CompareExpected(Expected()); len(missing) != 0 {
		t.Fatalf("CompareExpected(full set) = %v, want none", missing)
	}

	older := Expected()[:len(expectedVersions)-1]
	missing := CompareExpected(older)
	if len(missing) != 1 || missing[0] != newest {
		t.Fatalf("CompareExpected(set without newest) = %v, want [%s]", missing, newest)
	}
}
