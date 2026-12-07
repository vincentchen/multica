package migrations

// Expected returns the migration versions this build was compiled against, in
// apply order, newest last.
func Expected() []string {
	out := make([]string, len(expectedVersions))
	copy(out, expectedVersions)
	return out
}

// ExpectedNewest returns the newest version this build expects, or "" for a
// build compiled without a manifest.
func ExpectedNewest() string {
	if len(expectedVersions) == 0 {
		return ""
	}
	return expectedVersions[len(expectedVersions)-1]
}

// CompareExpected reports which expected versions are missing from on-disk
// versions. A non-empty result means the migrations directory belongs to an
// older release than the binary: applying it would leave the schema behind the
// code, so callers should stop instead of migrating.
func CompareExpected(onDisk []string) (missing []string) {
	if len(expectedVersions) == 0 {
		return nil
	}
	have := make(map[string]struct{}, len(onDisk))
	for _, v := range onDisk {
		have[v] = struct{}{}
	}
	for _, v := range expectedVersions {
		if _, ok := have[v]; !ok {
			missing = append(missing, v)
		}
	}
	return missing
}
