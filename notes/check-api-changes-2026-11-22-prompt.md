# Prompt: check the package against the API changes of 2026-11-22

Run this in Claude Code (or Codex) from the `georgia-data-rpackage` repo root,
on `main`. Paste everything below the line.

---

The Georgia Civic Data API changed on 2026-11-22. The changes are on the
`crim_justice` branch of `~/projects/georgia-data`; some are already live and
some will be once that branch is deployed. Check this package against them,
fix what needs fixing, and report.

Read the repo's `CLAUDE.md` first and follow it. Two of its rules matter here:

- **Never edit anything in `~/projects/georgia-data`.** Read it only.
- **Keep parity with the Python package.** If
  `~/projects/georgia-data-pypackage` exists on this machine, check it the
  same way. Never edit it from here; list exactly what it needs.

## What changed in the API

Read these for the exact behavior:

- `~/projects/georgia-data/src/mcp/CLAUDE.md`: the `aggregate` row of the
  tools table.
- `~/projects/georgia-data/src/api/CLAUDE.md`: the `/aggregate` route row.
- `~/projects/georgia-data/docs/mcp-queries.md`: the section "Sums and
  totals".
- The code: `total_mix_candidates` and `total_mix_error_details` in
  `~/projects/georgia-data/src/mcp/additivity.py`, and the refusal inside
  `aggregate` in `~/projects/georgia-data/src/mcp/tools.py`.

In summary:

1. **`/aggregate` refuses a sum that adds a total row to its parts.** A
   `sum` or `weighted_rate` that would add a column's total row (`all`) to
   the rows for that column's other values now returns HTTP 400 with error
   code `TOTAL_MIXED_WITH_PARTS`. Its `details` hold:
   - `columns`: each column, its `total_value` and, when the contract
     declares the column `non_additive`, a `note` quoting that reason;
   - `fixes`: the filter that pins each column to its total, and the
     `group_by` that splits by it.

   It applies to every column with a total (`demographic`, `month`,
   `quarter`, breakdown columns), with nothing declared in a contract.
   `avg`, `min`, `max` and `count` are not refused. It is decided from the
   matched rows, so a level that publishes only totals is still answered.

2. **Yearly rows in sub-annual datasets.** Every dataset with a `month`
   column now has a yearly row with `month = 'all'` in the same rows
   response. The quarterly datasets (`daca_recipients`,
   `quarterly_detainer_reports`) are getting the same treatment with
   `quarter = 'all'`; check their contracts for the state of that work.
   - Live now: `deportation_detainers` (contract 1.1.0) gained a 2025
     `month = 'all'` row. Each figure there is a count on one day, so the
     yearly row repeats the December report; it is not a sum.
   - For the other monthly datasets, the yearly row is the twelve-month sum
     for counts of events, the December figure for one-day counts, and the
     average for shares.

   A `gcd_rows()` call that does not filter `month` (or `quarter`) now
   returns the yearly row beside the months. Adding up every row
   double-counts.

3. **Statewide rows.** Many criminal justice datasets gained a Georgia row
   (detail level `states`). Some are the publisher's figure, some our sum,
   and one, `public_defender_cases`, is a program total that is not all of
   Georgia. The Excel About tab and the schema's example requests now say
   "statewide", not "Georgia as a whole". The criminal justice datasets
   are not served yet.

## What to check

1. **`/aggregate` calls.** `notes/function-design.md` says version 1 has no
   `gcd_aggregate()`, and on 2026-11-22 `grep -rn aggregate R/` found none.
   Confirm that for every place a call could hide:
   - `R/`;
   - examples in roxygen comments;
   - `tests/` (including recorded fixtures under `tests/testthat/m/`);
   - `vignettes/` (the `.Rmd.orig` sources and `precompile.R`);
   - `README.Rmd`;
   - `pkgdown/`;
   - any URL the package builds from a schema's `recommended_query`,
     `example_requests` or `endpoints`.

   Report every hit, whether it is a call or only text.

2. **The new error code.** API errors become `gcd_error_<code>` conditions
   (`R/api.R`).
   - Check that a 400 `TOTAL_MIXED_WITH_PARTS` becomes
     `gcd_error_total_mixed_with_parts`, with `details` reachable.
   - Check the message reads well, and add a test with a recorded fixture.
   - If the package documents its error classes anywhere, add this one.

3. **Code and docs that add rows up.** Look for anything in the package,
   README or vignettes that sums or averages `gcd_rows()` output across a
   column that has a total: `dplyr::summarise(sum(...))`, `aggregate()`,
   `tapply()`, `rowsum()`, base `sum()` over a filtered tibble.
   - Each one must filter that column to one value or group by it.
   - Pay attention to `month` and `quarter`, which had no `all` value
     before.
   - The README already uses
     `aggregate(graduation_rate ~ locale, ..., FUN = median)`. That is a
     median of a rate, not a sum, so check it is still right and leave it
     alone if so.

4. **How the package presents totals.**
   - `gcd_describe()`'s "Pick one value of" line, and its listing of
     columns with a total, must now show `month` (and `quarter`) as having
     a total (`has_total`, `total_value`) for the datasets that gained one.
   - Check the print method and its snapshot tests.
   - Check the advisory printing still covers the case:
     `demographic_non_additive` is a rows advisory; the new refusal is an
     error, not an advisory.

5. **The "Totals and subgroups arrive together" guidance.** It is in
   `notes/function-design.md` section 5, the README and the vignettes. Say
   that `month = 'all'` (and `quarter = 'all'`) rows now arrive beside the
   months, and give the one-line filter that avoids double counting.

6. **Recorded fixtures.** Find recorded responses under `tests/testthat/m/`
   whose dataset changed shape:
   - `deportation_detainers` (contract 1.1.0, `month` now has `all`);
   - any criminal justice dataset;
   - any monthly or quarterly dataset.

   Re-record only the ones a test depends on, using the repo's own
   recording method. Never point a test at production in the normal suite;
   follow `CLAUDE.md` on live tests.

7. **Run the checks** in `CLAUDE.md`:
   - `devtools::document()`, `devtools::test()`,
     `spelling::spell_check_package()`;
   - `GCD_LIVE_TESTS=true` for the live tests (they read production, which
     has the refusal only after the `crim_justice` branch is deployed:
     check the live API's behavior before deciding a live test is wrong);
   - `devtools::check()`.

## Report

End with a short summary:

- every `/aggregate` reference found (expected: none in code), and what you
  changed;
- whether the package and its docs ever add a total row to its parts, and
  the fix for each case;
- the tests and fixtures added or re-recorded;
- the check results;
- exactly what the Python package needs, if it exists here;
- anything that must wait for the `crim_justice` deployment.

Do not commit. Show the diff and recommend a commit message.
