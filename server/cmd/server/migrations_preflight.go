package main

import (
	"context"
	"errors"
	"fmt"
	"sort"
	"strings"

	"github.com/jackc/pgx/v5/pgconn"
	"github.com/jackc/pgx/v5/pgxpool"

	"github.com/multica-ai/multica/server/internal/migrations"
)

// maxReportedMissing keeps the startup error to a single readable line; the
// remaining versions are summarised by count.
const maxReportedMissing = 3

// checkSchemaCurrent refuses to start when the database, or the migrations
// directory next to the binary, is not the one this build expects.
//
// Without this the first query touching a column a pending migration would
// have added fails with a bare "relation ... does not exist" — which reads like
// a corrupt database rather than an unfinished upgrade, and sends operators
// looking in the wrong place.
//
// It is deliberately a check and not an automatic migration: running DDL from
// every replica at boot races, and a self-hosted operator upgrading binaries
// should see the migration happen.
func checkSchemaCurrent(ctx context.Context, pool *pgxpool.Pool) error {
	expected := migrations.Expected()

	// The manifest is compiled in, so it can be compared with the directory on
	// disk. A directory from an older release is the silent case: migrate up
	// would apply what it finds, report success, and leave the schema behind
	// the code.
	if len(expected) > 0 {
		disk, err := migrations.AllVersions()
		if err != nil {
			return fmt.Errorf("read migrations directory: %w", err)
		}
		if missing := migrations.CompareExpected(disk); len(missing) > 0 {
			return fmt.Errorf(
				"migrations directory is from an older release: it has %d migration(s), this build expects %d (first missing: %s); "+
					"replace migrations/ with the directory shipped with this release before running migrate up",
				len(disk), len(expected), previewVersions(missing))
		}
	}

	applied, err := appliedVersions(ctx, pool)
	if err != nil {
		return err
	}

	if len(expected) > 0 {
		missing := make([]string, 0, len(expected))
		for _, v := range expected {
			if _, ok := applied[v]; !ok {
				missing = append(missing, v)
			}
		}
		if len(missing) > 0 {
			return fmt.Errorf(
				"database schema is %d migration(s) behind this build (%d of %d applied, first missing: %s): "+
					"run `migrate up` from a directory containing this release's migrations/, then start again",
				len(missing), len(expected)-len(missing), len(expected), previewVersions(missing))
		}
		if extra := appliedBeyond(applied, expected); len(extra) > 0 {
			return fmt.Errorf(
				"database schema is ahead of this build by %d migration(s) (%s): "+
					"the database was migrated by a newer release; run the newer binary or restore a backup",
				len(extra), previewVersions(extra))
		}
		return nil
	}

	// Backwards compatible path for builds compiled without a manifest: compare
	// against whatever the migrations directory holds.
	disk, err := migrations.AllVersions()
	if err != nil {
		return fmt.Errorf("read migrations directory: %w", err)
	}
	missing := make([]string, 0, len(disk))
	for _, v := range disk {
		if _, ok := applied[v]; !ok {
			missing = append(missing, v)
		}
	}
	if len(missing) > 0 {
		sort.Strings(missing)
		return fmt.Errorf(
			"database schema is %d migration(s) behind this build (%d of %d applied, first missing: %s): "+
				"run `migrate up` from a directory containing this release's migrations/, then start again",
			len(missing), len(applied), len(disk), previewVersions(missing))
	}
	return nil
}

func appliedBeyond(applied map[string]struct{}, expected []string) []string {
	expectedSet := make(map[string]struct{}, len(expected))
	for _, v := range expected {
		expectedSet[v] = struct{}{}
	}
	extra := make([]string, 0)
	for v := range applied {
		if _, ok := expectedSet[v]; !ok {
			extra = append(extra, v)
		}
	}
	sort.Strings(extra)
	return extra
}

// appliedVersions reads schema_migrations, treating a missing table as "this
// database has never been initialised" rather than as an opaque driver error.
func appliedVersions(ctx context.Context, pool *pgxpool.Pool) (map[string]struct{}, error) {
	rows, err := pool.Query(ctx, `SELECT version FROM schema_migrations`)
	if err != nil {
		var pgErr *pgconn.PgError
		if errors.As(err, &pgErr) && pgErr.Code == "42P01" {
			return nil, errors.New(
				"database is not initialised: schema_migrations does not exist; " +
					"run `migrate up` (first run needs the migrations/ directory of this release)")
		}
		return nil, fmt.Errorf("read schema_migrations: %w", err)
	}
	defer rows.Close()

	applied := make(map[string]struct{}, 1024)
	for rows.Next() {
		var v string
		if err := rows.Scan(&v); err != nil {
			return nil, fmt.Errorf("scan schema_migrations: %w", err)
		}
		applied[v] = struct{}{}
	}
	if err := rows.Err(); err != nil {
		return nil, fmt.Errorf("read schema_migrations: %w", err)
	}
	return applied, nil
}

func previewVersions(versions []string) string {
	if len(versions) <= maxReportedMissing {
		return strings.Join(versions, ", ")
	}
	return strings.Join(versions[:maxReportedMissing], ", ") +
		fmt.Sprintf(", … (+%d)", len(versions)-maxReportedMissing)
}
